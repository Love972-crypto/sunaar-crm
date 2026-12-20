import 'dart:math';

import 'package:dio/dio.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/phone_format.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/custom_field_def.dart';
import '../../models/customer.dart';
import '../../services/customer_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/anv_form.dart';
import '../../widgets/anv_form_card.dart';
import '../../widgets/anv_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/dynamic_custom_field.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/lead_assign_sheet.dart';
import 'app_shell.dart';

// ── small date helpers (no `intl` dependency — match the hand-rolled pattern in
// customer_detail_page.dart so both screens read dates identically) ───────────
// dob/doa are parsed as timezone-stable LOCAL dates (Customer._dateOnly), so the
// day shown here == the stored day on any offset — and equals the detail page's.
String _fmtDate(DateTime d) => formatDate(d);

// Dropdown option sets.
const List<String> _kGenders = ['male', 'female', 'other', 'prefer_not_to_say'];
const List<String> _kMarital = [
  'single',
  'married',
  'divorced',
  'widowed',
  'unknown',
];

/// The lead create / edit form (apptask Day-14, redesigned). One page, two modes:
///   • CREATE — `LeadFormPage()` → `POST /v1/customers` (with Idempotency-Key).
///   • EDIT   — `LeadFormPage(initial: customer)` or `LeadFormPage(customerId: id)`
///             → `PATCH /v1/customers/:id`.
/// On success it pops back with `true` so the caller refreshes.
///
/// Layout = four titled section cards (Basic info · Personal · CRM · Notes) inside
/// a centered, max-width column. The Anniversary field reveals only when marital
/// status is "married".
class LeadFormPage extends StatefulWidget {
  const LeadFormPage({
    super.key,
    this.initial,
    this.customerId,
    this.inSheet = false,
    this.seedPhone,
    this.seedName,
  });

  /// CREATE-mode prefill (e.g. "Add as lead" from a call log): the dialed number and
  /// the device contact name. Ignored in edit mode ([initial]/[customerId] set).
  final String? seedPhone;
  final String? seedName;

  /// Pre-loaded customer to edit (fast path from the detail page via `extra`).
  final Customer? initial;

  /// Customer id to edit when [initial] isn't supplied (e.g. a deep link /
  /// page refresh) — the form fetches it before showing.
  final String? customerId;

  /// When true the page is hosted inside a side-sheet (not a route): it shows a
  /// close-X instead of a back arrow. Navigation still uses `Navigator.pop`.
  final bool inSheet;

  bool get isEdit => initial != null || customerId != null;

  @override
  State<LeadFormPage> createState() => _LeadFormPageState();
}

class _LeadFormPageState extends State<LeadFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _city = TextEditingController();
  final _notes = TextEditingController();

  String _stage = 'lead';
  String? _temperature;
  String _source = 'manual';
  String? _phonePreview;

  // "Assign to" (20-Dec-2026, owner request): an admin-tier user adding a lead by hand can give it
  // straight to a CRM user. Empty list = the picker is not shown (not admin tier, or the team
  // could not be loaded) and the lead is created exactly as before.
  List<LeadAssignmentAgent> _assignees = const [];
  String? _assignTo;

  // Personal fields.
  String? _gender;
  DateTime? _dob;
  DateTime? _doa; // anniversary
  String _marital = 'unknown';

  bool _submitting = false;
  bool _loadingExisting = false;
  bool _loadFailed = false;
  bool _prefilled = false;
  bool _didInit = false;
  String? _editId;
  Customer? _original; // snapshot we edit against (for change-diffing)

  // Industry custom fields (§7.23): the tenant's field schema + the live values.
  List<CustomFieldDef> _fieldDefs = const [];
  final Map<String, dynamic> _customFields = {};

  // Matches the backend's customer-id guard (customers.js).
  static final RegExp _uuidRe = RegExp(
    r'^[0-9a-f-]{36}$',
    caseSensitive: false,
  );

  // Stable per form-open, so a retry of the same lead can't create a duplicate.
  // 🔴 WEB GOTCHA: `Random().nextInt(1 << 32)` throws on dart2js — JS bitwise
  // semantics turn `1 << 32` into 0, so `nextInt(0)` RangeErrors on the web (fine
  // on the VM/mobile, so `flutter test` passed). As a `late final`, it threw on
  // FIRST access while building the create args → the form's catch showed a FALSE
  // "Could not save the lead" and the POST never fired. `0x7fffffff` (2^31-1) is a
  // plain literal that's positive and in range on every platform — matches the
  // proven AttendanceApi.freshIdempotencyKey convention.
  late final String _idemKey =
      'lead-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(0x7fffffff)}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _loadFieldDefs();
    if (widget.initial != null) {
      _editId = widget.initial!.id;
      _prefill(widget.initial!);
    } else if (widget.customerId != null) {
      _editId = widget.customerId;
      if (_uuidRe.hasMatch(widget.customerId!)) {
        _fetchExisting(widget.customerId!);
      } else {
        // Malformed deep-link id — don't fire a doomed fetch.
        _loadFailed = true;
      }
    } else {
      // CREATE mode: seed the dialed number / contact name (e.g. "Add as lead" from a
      // call log). Stage stays the default 'lead'; the user fills in the rest.
      final seedPhone = widget.seedPhone?.trim() ?? '';
      final seedName = widget.seedName?.trim() ?? '';
      if (seedPhone.isNotEmpty) {
        _phone.text = seedPhone;
        _phonePreview = phonePreview(seedPhone);
      }
      if (seedName.isNotEmpty) _name.text = seedName;
      _loadAssignees();
    }
  }

  Future<void> _loadAssignees() async {
    final role = context.read<AppState>().currentUser?.role ?? '';
    if (!const {'super_admin', 'admin'}.contains(role)) return;
    try {
      final summary = await context.read<CustomerApi>().assignmentSummary();
      if (!mounted) return;
      final people = [...summary.agents]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      setState(() => _assignees = people);
    } catch (_) {
      // Optional extra: without the team list the form simply has no picker.
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    _city.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _fetchExisting(String id) async {
    setState(() {
      _loadingExisting = true;
      _loadFailed = false;
    });
    try {
      final detail = await context.read<CustomerApi>().getDetail(id);
      if (!mounted) return;
      _prefill(detail.customer);
      setState(() => _loadingExisting = false);
    } catch (_) {
      if (!mounted) return;
      // Never fall through to a blank-but-editable form bound to a real id —
      // saving it would null-out the record. Show an error + Retry instead.
      setState(() {
        _loadingExisting = false;
        _loadFailed = true;
      });
    }
  }

  /// Fetch the tenant's industry custom-field schema (non-fatal — if it fails or
  /// the tenant has no template, the "Industry details" section just stays hidden).
  Future<void> _loadFieldDefs() async {
    try {
      final defs = await context.read<CustomerApi>().fetchFieldDefs();
      if (mounted) setState(() => _fieldDefs = defs);
    } catch (_) {
      /* a hidden section is the safe default */
    }
  }

  /// The non-empty custom-field values to send (drops cleared / empty entries).
  Map<String, dynamic> _collectCustomFields() {
    final out = <String, dynamic>{};
    _customFields.forEach((k, v) {
      if (v == null) return;
      if (v is String && v.trim().isEmpty) return;
      if (v is List && v.isEmpty) return;
      out[k] = v;
    });
    return out;
  }

  void _prefill(Customer c) {
    _original = c;
    _name.text = c.name;
    _phone.text = c.phone ?? '';
    _email.text = c.email ?? '';
    _city.text = c.city ?? '';
    _notes.text = c.notes ?? '';
    _stage = c.lifecycleStage;
    _temperature = c.temperature;
    _gender = c.gender;
    _dob = c.dob;
    _doa = c.doa;
    _marital = c.maritalStatus ?? 'unknown';
    _customFields
      ..clear()
      ..addAll(c.customFields);
    _phonePreview = phonePreview(_phone.text);
    _prefilled = true;
    if (mounted) setState(() {});
  }

  Future<void> _submit() async {
    if (_submitting) return;
    // Guard: never PATCH an edit form whose real values never loaded — it would
    // null-out the record. (Belt-and-suspenders; the error view already blocks
    // this path, but this protects against any future regression.)
    if (widget.isEdit && widget.initial == null && !_prefilled) {
      AppSnack.error(context, 'This lead hasn\'t loaded yet. Please retry.');
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;

    // A hidden anniversary must never be submitted (marital != married).
    final doaToSend = _marital == 'married' ? _doa : null;

    final api = context.read<CustomerApi>();
    setState(() => _submitting = true);

    String? successTitle;
    String? successMsg;
    try {
      if (widget.isEdit && _editId != null) {
        final updated = await context.runLoading(
          () => api.update(
            _editId!,
            original: _original!,
            name: _name.text,
            phone: _phone.text,
            email: _email.text,
            city: _city.text,
            stage: _stage,
            temperature: _temperature,
            notes: _notes.text,
            gender: _gender,
            dob: _dob,
            doa: doaToSend,
            maritalStatus: _marital,
            customFields: _collectCustomFields(),
          ),
        );
        successTitle = 'Updated';
        successMsg = 'Saved changes to “${updated.name}”.';
      } else {
        final result = await context.runLoading(
          () => api.create(
            name: _name.text,
            phone: _phone.text,
            email: _email.text,
            city: _city.text,
            stage: _stage,
            temperature: _temperature,
            source: _source,
            notes: _notes.text,
            gender: _gender,
            dob: _dob,
            doa: doaToSend,
            maritalStatus: _marital,
            customFields: _collectCustomFields(),
            idempotencyKey: _idemKey,
            assignedAgentId: _assignTo,
          ),
        );
        successTitle = result.deduped ? 'Merged' : 'Lead added';
        successMsg = result.deduped
            ? 'That lead already existed — we updated it instead.'
            : result.dedupWarning
            ? 'Lead “${result.customer.name}” added — but a lead with a similar '
                  'email may already exist. Please double-check.'
            : 'Lead “${result.customer.name}” has been added.';
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, _formError(e));
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, 'Could not save the lead. Please try again.');
      return;
    }

    // Success — navigate OUTSIDE the try so a pop() that throws (e.g. opened via
    // a deep link with no back-stack) can never trigger the error snackbar.
    if (!mounted) return;
    AppSnack.success(context, successMsg, title: successTitle);
    // Navigator.pop works for BOTH a side-sheet (showGeneralDialog route) and a
    // go_router route. Only fall back to context.go when there's no back-stack
    // (a deep link opened as the very first route).
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go(
        widget.isEdit && _editId != null ? '/app/leads/$_editId' : '/app',
      );
    }
  }

  String _formError(DioException e) {
    if (e.response?.statusCode == 429) {
      return 'Too many requests right now. Please wait a moment and try again.';
    }
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'plan_limit_reached':
        final lim = data is Map ? (data['limit'] as num?)?.toInt() : null;
        return 'You\'ve reached your plan\'s limit${lim != null ? ' of $lim leads' : ''}. '
            'Upgrade your plan in Billing to add more.';
      case 'invalid_phone':
        return 'That phone number doesn\'t look valid. Please check it.';
      case 'invalid_email':
        return 'That email doesn\'t look valid. Please check it.';
      case 'duplicate':
        return 'A lead with this phone number already exists.';
      case 'not_found':
        return 'This lead no longer exists.';
      case 'idempotency_key_reused_with_different_body':
      case 'request_in_progress':
        return 'This lead may already be saved. Close this screen and check '
            'your leads list.';
      case 'stage_change_reason_required':
        // E3: moving a lead to an EARLIER stage needs a reason — which this form has no field for.
        // Point the user at the Pipeline board (drag to move back), where the reason prompt lives.
        return 'Moving a lead to an earlier stage needs a reason. Use the Pipeline '
            'board to move it back (it will ask why).';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save the lead. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.isEdit;
    final body = _loadingExisting
        ? const BrandLoadingView()
        : _loadFailed
        ? _loadErrorView()
        : Column(
            children: <Widget>[
              Expanded(
                child: SingleChildScrollView(
                  // 529:2856 pads the Form body 24/28.
                  padding: const EdgeInsets.symmetric(
                    horizontal: AnvComponentGeometry.formBodyPadX,
                    vertical: AnvComponentGeometry.formBodyPadY,
                  ),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _formHeader(context, isEdit),
                        const SizedBox(
                          height: AnvComponentGeometry.formBodyGap,
                        ),
                        // The frame's order is Basic info, CRM, Personal — not the
                        // order the sections were written in.
                        _basicInfoSection(),
                        const SizedBox(
                          height: AnvComponentGeometry.formBodyGap,
                        ),
                        _crmSection(isEdit),
                        const SizedBox(
                          height: AnvComponentGeometry.formBodyGap,
                        ),
                        _personalSection(),
                        if (_fieldDefs.isNotEmpty) ...<Widget>[
                          const SizedBox(
                            height: AnvComponentGeometry.formBodyGap,
                          ),
                          _industrySection(),
                        ],
                        const SizedBox(
                          height: AnvComponentGeometry.formBodyGap,
                        ),
                        _notesSection(),
                      ],
                    ),
                  ),
                ),
              ),
              // 529:2880 — Ghost Cancel, Primary Save, a hidden validation line.
              AnvFormActionBar(
                actions: <Widget>[
                  TextButton(
                    onPressed: _submitting
                        ? null
                        : () => Navigator.of(context).maybePop(),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: _submitting ? null : _submit,
                    child: Text(
                      _submitting
                          ? 'Saving…'
                          : (isEdit ? 'Save changes' : 'Save lead'),
                    ),
                  ),
                ],
              ),
            ],
          );

    // In a side-sheet the form keeps its own compact chrome with a close-X; as a
    // full route it adopts the shared app shell (sidebar + top bar + back arrow).
    if (widget.inSheet) {
      return AppSideSheetScaffold(
        title: isEdit ? 'Edit lead' : 'Add lead',
        onClose: () => Navigator.of(context).maybePop(),
        body: body,
      );
    }

    return AppShell(
      activeNav: 'leads',
      // 532:2993 / 600:21130 / 600:20861 put the 24px title in the BODY on
      // desktop and tablet, and 4070:9445 / 4072:9486 / 4076:10159 put a 16px
      // one in the Top bar on mobile, where the body title is hidden. Every
      // band draws it EXACTLY ONCE. AppShell always renders its own title, so
      // the shell's is passed only where the frame puts it there — and a side
      // sheet always has its own bar, so the body never repeats it (`D-386`).
      title: anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile'
          ? (isEdit ? 'Edit lead' : 'New lead')
          : null,
      showBack: true,
      child: body,
    );
  }

  /// `600:20860`. Below 600 the frame hides the 24/Bold title because the Top bar
  /// already carries it, exactly as New branch and Branch detail do.
  Widget _formHeader(BuildContext context, bool isEdit) {
    final AnvColors c = context.anv.colors;
    // A side sheet always draws its own title bar, so the body never repeats it.
    final bool compact =
        widget.inSheet ||
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (!compact) ...<Widget>[
          Text(
            isEdit ? 'Edit lead' : 'New lead',
            style: AnvType.headingLg.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: AnvSpace.s50),
        ],
        Text(
          'Basic info is all that is required · the same form edits an existing lead',
          style: AnvType.bodySm.copyWith(color: c.textSecondary),
        ),
      ],
    );
  }

  // ── sections ───────────────────────────────────────────────────────────────
  /// `600:20863`. Full name / Phone on the left, Email / City on the right, with
  /// the frame's own two helper sentences.
  ///
  /// The live "Will be saved as …" line under Phone is **undrawn**. It is what
  /// tells someone that `9845012345` becomes `+91 98450 12345` before they save,
  /// and it has been there since the field was written.
  Widget _basicInfoSection() {
    return AnvFormCard(
      title: 'Basic info',
      columns: <List<Widget>>[
        <Widget>[
          AnvField(
            controller: _name,
            label: 'Full name *',
            hint: 'e.g. Rohan Sharma',
            helper: 'As it should appear on the record.',
            textCapitalization: TextCapitalization.words,
            // Block digits/symbols at the keystroke; the validator is the paste
            // gate. \p{L} (unicode) keeps accented + non-Latin letters (José,
            // Zoë) instead of silently dropping them.
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'’-]", unicode: true),
              ),
            ],
            validator: (v) {
              final s = (v ?? '').trim();
              if (s.isEmpty) return 'Name is required';
              // Letters separated by single runs of space / . ’ - ; every
              // punctuation run must be followed by ≥1 letter (rejects "A.....",
              // "X-", trailing/leading punctuation) — but real names pass.
              if (!RegExp(
                r"^\p{L}+(?:[ .'’-]+\p{L}+)*$",
                unicode: true,
              ).hasMatch(s)) {
                return 'Enter a valid name';
              }
              return null;
            },
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AnvField(
                controller: _phone,
                label: 'Phone *',
                hint: '9876543210',
                helper: 'Used for calls, WhatsApp and duplicate checks.',
                keyboardType: TextInputType.phone,
                // Digits + a leading + only. No length-limiter so the +91… form
                // still fits; length is enforced in the validator.
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9+]')),
                ],
                onChanged: (v) =>
                    setState(() => _phonePreview = phonePreview(v)),
                validator: (v) {
                  final s = (v ?? '').trim();
                  if (s.isEmpty) return 'Phone is required';
                  // On EDIT, an UNCHANGED stored phone is already
                  // server-accepted (the backend allows FIXED_LINE too, which
                  // our mobile-only check would wrongly reject) — and update()
                  // doesn't re-send an unchanged phone, so don't block Save on
                  // it. Only re-validate a phone the user typed.
                  if (widget.isEdit &&
                      _original != null &&
                      s == (_original!.phone ?? '').trim()) {
                    return null;
                  }
                  // phonePreview encodes exactly what the backend
                  // (libphonenumber) will accept — incl. valid international
                  // '+…' numbers. Fall back to the strict Indian rule for the
                  // bare / 0-prefixed forms preview can't normalise alone.
                  if (phonePreview(s) != null) return null;
                  final d = s.replaceAll(RegExp(r'[^0-9]'), '');
                  return RegExp(r'^(?:91)?[6-9]\d{9}$').hasMatch(d)
                      ? null
                      : 'Enter a valid phone number';
                },
              ),
              _phonePreviewLine(),
            ],
          ),
        ],
        <Widget>[
          AnvField(
            controller: _email,
            label: 'Email',
            hint: 'name@company.com',
            keyboardType: TextInputType.emailAddress,
            validator: (v) {
              if (v == null || v.trim().isEmpty) return null;
              final ok = RegExp(
                r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
              ).hasMatch(v.trim());
              return ok ? null : 'Enter a valid email';
            },
          ),
          AnvField(
            controller: _city,
            label: 'City *',
            hint: 'e.g. Bengaluru',
            textCapitalization: TextCapitalization.words,
            validator: (v) =>
                (v ?? '').trim().isEmpty ? 'City is required' : null,
          ),
        ],
      ],
    );
  }

  /// `600:20963`. Date of birth / Anniversary on the left, Gender / Marital
  /// status on the right — the frame's distribution, not the order the code
  /// happened to be written in.
  ///
  /// Anniversary stays **conditional on married**, which the frame cannot show:
  /// it draws one filled state with the placeholder "Optional". A date that only
  /// exists for married leads is a rule, not a layout.
  Widget _personalSection() {
    return AnvFormCard(
      title: 'Personal',
      columns: <List<Widget>>[
        <Widget>[
          _DateField(
            label: 'Date of birth',
            value: _dob,
            firstDate: DateTime(1900),
            lastDate: DateTime.now(),
            initialDate: DateTime(DateTime.now().year - 25),
            helpText: 'Select date of birth',
            onChanged: (d) => setState(() => _dob = d),
          ),
          // Reveals only for married, with a height-only animation (no jump).
          AnimatedSize(
            duration: AppDuration.fieldFocus,
            curve: AppCurve.standard,
            alignment: Alignment.topCenter,
            child: _marital == 'married'
                ? _DateField(
                    label: 'Anniversary',
                    value: _doa,
                    firstDate: DateTime(1950),
                    lastDate: DateTime.now(),
                    initialDate: DateTime(DateTime.now().year - 1),
                    helpText: 'Select anniversary date',
                    onChanged: (d) => setState(() => _doa = d),
                  )
                : const SizedBox(width: double.infinity, height: 0),
          ),
        ],
        <Widget>[_genderDropdown(), _maritalDropdown()],
      ],
    );
  }

  /// `600:20913`. Stage / Temperature on the left, Source on the right.
  ///
  /// **The frame draws a fourth field, "Assigned to", that this form cannot
  /// offer.** `Customer.assignedAgentName` is joined server-side and neither
  /// `create` nor `update` takes an assignment, so a control here would be a
  /// box that does nothing. Recorded in `D-386`, not invented.
  ///
  /// Source is create-time attribution and is hidden on edit, which leaves one
  /// column — what `AnvFormCard` does with a single list.
  Widget _crmSection(bool isEdit) {
    return AnvFormCard(
      title: 'CRM',
      columns: <List<Widget>>[
        <Widget>[_stageDropdown(), _temperatureDropdown()],
        if (!isEdit)
          <Widget>[
            _sourceDropdown(),
            if (_assignees.isNotEmpty) _assignDropdown(),
          ],
      ],
    );
  }

  Widget _assignDropdown() {
    return AnvSearchableSelect<String?>(
      key: const ValueKey('lead-form-assign-to'),
      value: _assignTo,
      label: 'Assign to',
      helper: 'They are notified as soon as the lead is saved.',
      items: [
        const AnvSearchableItem(null, 'Nobody yet (unassigned)'),
        for (final a in _assignees)
          AnvSearchableItem(a.id, leadAssigneeLabel(a)),
      ],
      onChanged: (v) => setState(() => _assignTo = v),
    );
  }

  /// Undrawn. These are per-tenant custom fields — the frame cannot draw a
  /// section whose fields are defined by the tenant's own configuration.
  Widget _industrySection() {
    return AnvFormCard(
      title: 'Industry details',
      columns: <List<Widget>>[
        <Widget>[
          for (final def in _fieldDefs)
            DynamicCustomField(
              key: ValueKey(def.key),
              def: def,
              initialValue: _customFields[def.key],
              onChanged: (v) => _customFields[def.key] = v,
            ),
        ],
      ],
    );
  }

  /// Undrawn, and **required**. No band draws a Notes field, but the validator
  /// refuses an empty one — dropping it would leave a form that can never be
  /// submitted. Kept, and recorded in `D-386`.
  Widget _notesSection() {
    return AnvFormCard(
      title: 'Notes',
      columns: <List<Widget>>[
        <Widget>[
          AnvField(
            controller: _notes,
            label: 'Notes *',
            hint: 'Anything useful about this lead…',
            maxLines: 3,
            validator: (v) =>
                (v ?? '').trim().isEmpty ? 'Notes are required' : null,
          ),
        ],
      ],
    );
  }

  Widget _phonePreviewLine() {
    if (_phonePreview == null) return const SizedBox(height: 6);
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Row(
        children: [
          const Icon(
            Icons.check_circle_outline,
            size: 14,
            color: AppColors.secondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Will be saved as  $_phonePreview',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Shown when an edit form was opened by id (deep link / refresh) and the
  /// lead couldn't be loaded — never fall through to a blank, savable form.
  /// Shared EmptyState with Retry, or Back for a malformed id.
  Widget _loadErrorView() {
    final canRetry =
        widget.customerId != null && _uuidRe.hasMatch(widget.customerId!);
    return Center(
      child: EmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Couldn\'t load this lead to edit.',
        actionLabel: canRetry ? 'Retry' : 'Back to leads',
        onAction: canRetry
            ? () => _fetchExisting(widget.customerId!)
            : () => Navigator.of(context).canPop()
                  ? Navigator.of(context).pop()
                  : context.go('/app'),
      ),
    );
  }

  Widget _genderDropdown() {
    // gender is free TEXT server-side, so a stored value (import / another
    // client / legacy 'Male') may be outside our 4 options. Surface it as a
    // transient item instead of rendering a blank trigger (which invites an
    // accidental wipe).
    final extra = (_gender != null && !_kGenders.contains(_gender))
        ? [
            AnvSearchableItem<String?>(
              _gender,
              _cap(_gender!.replaceAll('_', ' ')),
            ),
          ]
        : const <AnvSearchableItem<String?>>[];
    return AnvSearchableSelect<String?>(
      value: _gender,
      label: 'Gender',
      items: [
        const AnvSearchableItem(null, '—'),
        for (final g in _kGenders)
          AnvSearchableItem(g, _cap(g.replaceAll('_', ' '))),
        ...extra,
      ],
      onChanged: (v) => setState(() => _gender = v),
    );
  }

  Widget _maritalDropdown() {
    return AnvSearchableSelect<String>(
      value: _marital,
      label: 'Marital status',
      items: [for (final m in _kMarital) AnvSearchableItem(m, _cap(m))],
      onChanged: (v) => setState(() {
        _marital = v ?? 'unknown';
        // Don't keep (or submit) a hidden anniversary once we leave "married".
        if (_marital != 'married') _doa = null;
      }),
    );
  }

  Widget _stageDropdown() {
    const stages = ['lead', 'opportunity', 'customer', 'won', 'lost'];
    return AnvSearchableSelect<String>(
      value: _stage,
      label: 'Stage *',
      helper: 'Moving a stage is recorded in the audit log.',
      items: [for (final s in stages) AnvSearchableItem(s, _cap(s))],
      onChanged: (v) => setState(() => _stage = v ?? 'lead'),
    );
  }

  Widget _temperatureDropdown() {
    return AnvSearchableSelect<String?>(
      value: _temperature,
      label: 'Temperature',
      items: const [
        AnvSearchableItem(null, '—'),
        AnvSearchableItem('cold', 'Cold'),
        AnvSearchableItem('warm', 'Warm'),
        AnvSearchableItem('hot', 'Hot'),
      ],
      onChanged: (v) => setState(() => _temperature = v),
    );
  }

  Widget _sourceDropdown() {
    const sources = [
      'manual',
      'website',
      'whatsapp',
      'referral',
      'facebook',
      'google',
      'walk_in',
    ];
    return AnvSearchableSelect<String>(
      value: _source,
      label: 'Source',
      helper: 'Set automatically when the lead arrives from a form.',
      items: [
        for (final s in sources)
          AnvSearchableItem(s, _cap(s.replaceAll('_', ' '))),
      ],
      onChanged: (v) => setState(() => _source = v ?? 'manual'),
    );
  }

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}

/// A tap-only date field (no typing → un-typo-able) styled to pixel-match the
/// A date, as a closed field that opens the brand calendar.
///
/// `600:20968` draws Date of birth as a plain `Text field` — the file has no date
/// component — so this reuses [AnvFieldTrigger], the measured 40-tall control at
/// radius 8 inside a 44-tall wrapper that the Select already uses (`34:61`).
/// Building a third field shape by hand was the alternative (`D-386`).
///
/// The trailing slot is the only difference from a Select: a calendar when
/// empty, a clear button when set.
class _DateField extends StatelessWidget {
  const _DateField({
    required this.label,
    required this.value,
    required this.onChanged,
    required this.firstDate,
    required this.lastDate,
    required this.initialDate,
    this.helpText,
  });

  final String label;
  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;
  final DateTime firstDate;
  final DateTime lastDate;
  final DateTime initialDate;
  final String? helpText;

  Future<void> _pick(BuildContext context) async {
    // Clamp the seed into range before opening the shared picker.
    final seed = value ?? initialDate;
    final clamped = seed.isBefore(firstDate)
        ? firstDate
        : (seed.isAfter(lastDate) ? lastDate : seed);
    final picked = await showBrandDatePicker(
      context,
      initial: clamped,
      firstDate: firstDate,
      lastDate: lastDate,
      title: helpText ?? label,
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final bool hasValue = value != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // Tapping the label opens the picker too — and keeps it off the border.
        GestureDetector(
          onTap: () => _pick(context),
          behavior: HitTestBehavior.opaque,
          child: Text(
            label,
            style: AnvType.labelSm.copyWith(color: c.textSecondary),
          ),
        ),
        const SizedBox(height: AnvSpace.s50),
        AnvFieldTrigger(
          text: hasValue ? _fmtDate(value!) : 'Select date',
          muted: !hasValue,
          onTap: () => _pick(context),
          trailing: hasValue
              ? IconButton(
                  tooltip: 'Clear',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  icon: Icon(
                    Icons.close_rounded,
                    size: AnvComponentGeometry.menuIcon,
                    color: c.textTertiary,
                  ),
                  onPressed: () => onChanged(null),
                )
              : Icon(
                  Icons.calendar_today_outlined,
                  size: AnvComponentGeometry.menuIcon,
                  color: c.textTertiary,
                ),
        ),
      ],
    );
  }
}
