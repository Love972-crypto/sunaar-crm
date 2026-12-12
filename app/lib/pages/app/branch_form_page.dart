import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/managed_user.dart';
import '../../services/branch_api.dart';
import '../../services/geocoding_api.dart';
import '../../services/user_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/anv_form.dart';
import '../../widgets/app_button.dart';
import '../../widgets/anv_form_card.dart';
import '../../widgets/anv_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/branch_map.dart';
import '../../widgets/location_search_box.dart';
import 'app_shell.dart';

// Common timezones offered in the dropdown (India-first market + a few others).
const List<String> _kTimezones = [
  'Asia/Kolkata',
  'Asia/Dubai',
  'Asia/Karachi',
  'Asia/Dhaka',
  'Asia/Kathmandu',
  'Asia/Colombo',
  'Asia/Singapore',
  'Asia/Bangkok',
  'Asia/Jakarta',
  'UTC',
  'Europe/London',
  'America/New_York',
];

// Geofence slider bounds. The slider spans the FULL server-enforced range (UI starts at
// 50 m — 10 m is below GPS accuracy; 5 km is the server hard-cap) so a branch with a large
// radius (a campus, or one created via API/import) can be edited WITHOUT a stray slider
// tap silently shrinking it to ≤500 m. 10 m steps. (apptask Day-26 T4 · Day-47 reconcile.)
const double _kRadiusMin = 50;
const double _kRadiusMax = 5000;

/// Create / edit a branch (apptask Day-26 T3+T4). One page, two modes:
///   • CREATE — `BranchFormPage()`            → `POST /v1/branches`
///   • EDIT   — `BranchFormPage(initial:)` or `BranchFormPage(branchId:)` → PATCH.
/// Pops `true` on success so the list/detail refreshes (live auto-reflect).
class BranchFormPage extends StatefulWidget {
  const BranchFormPage({
    super.key,
    this.initial,
    this.branchId,
    this.inSheet = false,
  });

  final Branch? initial;
  final String? branchId;

  /// True when hosted in a side-sheet (shows a close-X instead of a back arrow).
  final bool inSheet;

  bool get isEdit => initial != null || branchId != null;

  @override
  State<BranchFormPage> createState() => _BranchFormPageState();
}

class _BranchFormPageState extends State<BranchFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _code = TextEditingController();
  final _address = TextEditingController();
  final _city = TextEditingController();
  final _state = TextEditingController();
  final _pincode = TextEditingController();
  final _lat = TextEditingController();
  final _lng = TextEditingController();

  double _radius = 100;
  String _timezone = 'Asia/Kolkata';
  String? _managerId;
  bool _isActive = true;
  double? _latVal;
  double? _lngVal;

  List<ManagedUser> _managers = const [];
  String? _editId;
  Branch? _original;

  bool _submitting = false;
  bool _isDirty = false;
  bool _verifying = false;
  AddressValidation? _validation;
  bool _loadingExisting = false;
  bool _loadFailed = false;
  bool _prefilled = false;
  bool _didInit = false;

  // F4: canonical RFC-4122 8-4-4-4-12 — a loose `[0-9a-f-]{36}` lets malformed junk (e.g. all
  // dashes / wrong group sizes) through to PG as a bad cast.
  static final RegExp _uuidRe = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    caseSensitive: false,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _loadManagers();
    if (widget.initial != null) {
      _editId = widget.initial!.id;
      _prefill(widget.initial!);
    } else if (widget.branchId != null) {
      _editId = widget.branchId;
      if (_uuidRe.hasMatch(widget.branchId!)) {
        _fetchExisting(widget.branchId!);
      } else {
        _loadFailed = true;
      }
    }
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _code,
      _address,
      _city,
      _state,
      _pincode,
      _lat,
      _lng,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadManagers() async {
    try {
      final res = await context.read<UserApi>().list(active: true, limit: 200);
      if (!mounted) return;
      setState(() => _managers = res.items);
    } catch (_) {
      // Manager is optional — a failed list just means the picker shows "No manager"
      // (+ the current manager on edit). Don't block the form.
    }
  }

  Future<void> _fetchExisting(String id) async {
    setState(() {
      _loadingExisting = true;
      _loadFailed = false;
    });
    try {
      final detail = await context.read<BranchApi>().get(id);
      if (!mounted) return;
      _prefill(detail.branch);
      setState(() => _loadingExisting = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingExisting = false;
        _loadFailed = true;
      });
    }
  }

  void _prefill(Branch b) {
    _original = b;
    _name.text = b.name;
    _code.text = b.code ?? '';
    _address.text = b.address ?? '';
    _city.text = b.city ?? '';
    _state.text = b.state ?? '';
    _pincode.text = b.pincode ?? '';
    // Keep the TRUE stored radius. The slider now spans the FULL server range [50, 5000]
    // (Day-47), so a stored value never displays clamped and a drag can no longer silently
    // shrink it; the value:clamp below is just a belt-and-suspenders guard for the assert.
    _radius = b.geofenceRadiusM.toDouble();
    _timezone = b.timezone;
    _managerId = b.managerUserId;
    _isActive = b.isActive;
    _latVal = b.latitude;
    _lngVal = b.longitude;
    _lat.text = b.latitude != null ? b.latitude!.toStringAsFixed(7) : '';
    _lng.text = b.longitude != null ? b.longitude!.toStringAsFixed(7) : '';
    _prefilled = true;
    if (mounted) setState(() {});
  }

  // ── location sync (map ↔ text fields; always a paired point) ───────────────
  void _onMapPick(double lat, double lng) {
    setState(() {
      _latVal = lat;
      _lngVal = lng;
      _lat.text = lat.toStringAsFixed(7);
      _lng.text = lng.toStringAsFixed(7);
    });
  }

  // A search result was chosen → drop the pin there (the map recenters on the new
  // point via BranchMap.didUpdateWidget) and confirm.
  void _onSearchPicked(double lat, double lon, String label) {
    _onMapPick(lat, lon);
    if (mounted) {
      AppSnack.success(
        context,
        'Pinned the searched location on the map.',
        title: 'Location set',
      );
    }
  }

  void _applyTypedLatLng() {
    final la = double.tryParse(_lat.text.trim());
    final ln = double.tryParse(_lng.text.trim());
    final validPair =
        la != null &&
        ln != null &&
        la >= -90 &&
        la <= 90 &&
        ln >= -180 &&
        ln <= 180;
    setState(() {
      if (validPair) {
        _latVal = la;
        _lngVal = ln;
      } else {
        // Partial / invalid / one-empty input → drop the live point so the map and the
        // 'Clear location' affordance track the fields. Submit stays blocked by the
        // lat/lng validators until BOTH are valid again.
        _latVal = null;
        _lngVal = null;
      }
    });
  }

  void _clearLocation() {
    setState(() {
      _latVal = null;
      _lngVal = null;
      _lat.clear();
      _lng.clear();
    });
  }

  // Address Validation — standardise the typed address + get its precise coordinates so the branch
  // ANCHOR (which every geofence depends on) sits on a real, verified address.
  Future<void> _verifyAddress() async {
    if (_verifying) return;
    if (_address.text.trim().isEmpty &&
        _city.text.trim().isEmpty &&
        _pincode.text.trim().isEmpty) {
      AppSnack.info(context, 'Enter an address, city or pincode to verify.');
      return;
    }
    setState(() => _verifying = true);
    final v = await context.read<GeocodingApi>().validate(
      address: _address.text,
      city: _city.text,
      state: _state.text,
      pincode: _pincode.text,
    );
    if (!mounted) return;
    setState(() {
      _verifying = false;
      _validation = v;
    });
    if (v == null) {
      AppSnack.info(
        context,
        'Could not verify the address right now. Try again.',
      );
    }
  }

  // Apply the verified result: standardise city/state/pincode + snap to the precise coordinates. The
  // typed street line is kept (Google's formatted line can be terser than the user's own detail).
  void _applyValidation() {
    final v = _validation;
    if (v == null) return;
    setState(() {
      if ((v.city ?? '').trim().isNotEmpty) _city.text = v.city!.trim();
      if ((v.state ?? '').trim().isNotEmpty) _state.text = v.state!.trim();
      if ((v.pincode ?? '').trim().isNotEmpty) {
        _pincode.text = v.pincode!.trim();
      }
      if (v.lat != null && v.lng != null) {
        _latVal = v.lat;
        _lngVal = v.lng;
        _lat.text = v.lat!.toStringAsFixed(7);
        _lng.text = v.lng!.toStringAsFixed(7);
      }
      _isDirty = true;
    });
    AppSnack.success(
      context,
      'Standardised the address and pinned the exact location.',
      title: 'Applied',
    );
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (widget.isEdit && widget.initial == null && !_prefilled) {
      AppSnack.error(context, 'This branch hasn\'t loaded yet. Please retry.');
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final api = context.read<BranchApi>();
    setState(() => _submitting = true);

    String? title;
    String? msg;
    try {
      if (widget.isEdit && _editId != null) {
        final b = await context.runLoading(
          () => api.update(
            _editId!,
            original: _original!,
            name: _name.text,
            code: _code.text,
            address: _address.text,
            city: _city.text,
            state: _state.text,
            pincode: _pincode.text,
            managerUserId: _managerId,
            latitude: _latVal,
            longitude: _lngVal,
            geofenceRadiusM: _radius.round(),
            timezone: _timezone,
            isActive: _isActive,
          ),
        );
        title = 'Updated';
        msg = 'Saved changes to “${b.name}”.';
      } else {
        final b = await context.runLoading(
          () => api.create(
            name: _name.text,
            code: _code.text,
            address: _address.text,
            city: _city.text,
            state: _state.text,
            pincode: _pincode.text,
            managerUserId: _managerId,
            latitude: _latVal,
            longitude: _lngVal,
            geofenceRadiusM: _radius.round(),
            timezone: _timezone,
          ),
        );
        title = 'Branch added';
        msg = 'Branch “${b.name}” has been created.';
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, _formError(e));
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, 'Could not save the branch. Please try again.');
      return;
    }

    if (!mounted) return;
    AppSnack.success(context, msg, title: title);
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go('/app/branches');
    }
  }

  String _formError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'duplicate_name':
        return 'A branch with this name already exists.';
      case 'duplicate_code':
        return 'A branch with this code already exists. Choose a different code.';
      case 'invalid_manager':
        return 'The selected manager is not a valid user. Please pick another.';
      case 'not_found':
        return 'This branch no longer exists.';
      case 'cannot_deactivate_default_branch':
        return 'Your default branch can’t be deactivated — it anchors your workspace.';
      case 'forbidden':
        return 'You don\'t have permission to manage branches.';
      case 'invalid_body':
        return 'Please check the form — some values look invalid.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save the branch. Please try again.';
  }

  Future<void> _attemptClose() async {
    if (_isDirty && !_submitting) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => HrmsClayAlertDialog(
          backgroundColor: context.colors.surface,
          title: const Text('Discard changes?'),
          content: const Text('Your unsaved changes will be lost.'),
          actions: [
            AppButton(
              label: 'Keep editing',
              variant: AppButtonVariant.tertiary,
              onPressed: () => Navigator.pop(ctx, false),
            ),
            AppButton(
              label: 'Discard',
              variant: AppButtonVariant.danger,
              keepLabelOnMobile: true,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (discard != true) return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      context.go('/app/branches');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.isEdit;
    Widget bodyBuilder(BuildContext bodyContext) => _loadingExisting
        ? const BrandLoadingView()
        : _loadFailed
        ? _loadErrorView()
        : Column(
            children: <Widget>[
              Expanded(
                child: SingleChildScrollView(
                  // 528:2553 pads the Form body 24/28 in EVERY band — the page
                  // body around it is what changes.
                  padding: const EdgeInsets.symmetric(
                    horizontal: AnvComponentGeometry.formBodyPadX,
                    vertical: AnvComponentGeometry.formBodyPadY,
                  ),
                  child: Form(
                    key: _formKey,
                    onChanged: () {
                      if (!_isDirty) setState(() => _isDirty = true);
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _formHeader(bodyContext, isEdit),
                        const SizedBox(height: AnvComponentGeometry.formBodyGap),
                        _detailsSection(bodyContext),
                        const SizedBox(height: AnvComponentGeometry.formBodyGap),
                        _locationSection(bodyContext),
                        const SizedBox(height: AnvComponentGeometry.formBodyGap),
                        _managerSection(isEdit),
                      ],
                    ),
                  ),
                ),
              ),
              // 528:2577 / 4072:11296 / 4072:9734 — the bar is drawn in all three
              // bands, and it carries a Cancel the shipped form never had.
              AnvFormActionBar(
                actions: <Widget>[
                  TextButton(
                    onPressed: _submitting ? null : _attemptClose,
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: _submitting ? null : _submit,
                    child: Text(
                      _submitting
                          ? 'Saving…'
                          : (isEdit ? 'Save changes' : 'Save branch'),
                    ),
                  ),
                ],
              ),
            ],
          );

    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _attemptClose();
      },
      // In a side-sheet the form renders inside the narrow drawer, so it keeps its
      // own compact Scaffold + close-X chrome. As a full route it gets the shared
      // AppShell (sidebar + topbar + standard backdrop).
      child: widget.inSheet
          ? AppSideSheetScaffold(
              title: isEdit ? 'Edit branch' : 'New branch',
              onClose: _attemptClose,
              body: bodyBuilder(context),
            )
          : AppShell(
              activeNav: 'branches',
              title:
                  anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile'
                  ? (isEdit ? 'Edit branch' : 'New branch')
                  : null,
              showBack: true,
              child: Builder(builder: bodyBuilder),
            ),
    );
  }

  /// `600:21129` — the title pair. Below 600 the frame HIDES the 24/Bold title
  /// (`4072:9702`) because the Top bar `4072:9485` already carries it, exactly as
  /// Branch detail does; the subtitle stays.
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
            isEdit ? 'Edit branch' : 'New branch',
            style: AnvType.headingLg.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: AnvSpace.s50),
        ],
        Text(
          'Details, geofence and manager · the same form edits an existing branch',
          style: AnvType.bodySm.copyWith(color: c.textSecondary),
        ),
      ],
    );
  }

  /// `600:21132`. The frame splits these six fields into two columns —
  /// name/code/address on the left, city/state/pincode on the right — and gives
  /// two of them a helper sentence.
  ///
  /// **Verify address and its result panel are undrawn.** They call
  /// `GeocodingApi` and have been on this form since Day 26; a form that can
  /// check an address against a geocoder and does not offer to is worse than the
  /// frame. They sit in the card's `trailing`, below the fields they check.
  Widget _detailsSection(BuildContext context) {
    return AnvFormCard(
      title: 'Branch details',
      columns: <List<Widget>>[
        <Widget>[
          AnvField(
            controller: _name,
            label: 'Branch name *',
            hint: 'e.g. Head Office',
            helper: 'Shown wherever this branch appears.',
            textCapitalization: TextCapitalization.words,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L}0-9 .,&'()-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
            validator: (v) {
              final s = (v ?? '').trim();
              if (s.isEmpty) return 'Branch name is required';
              if (!RegExp(r'\p{L}', unicode: true).hasMatch(s)) {
                return 'Branch name needs at least one letter';
              }
              return null;
            },
          ),
          AnvField(
            controller: _code,
            label: 'Branch code *',
            hint: 'A short unique code (A–Z, 0–9, -).',
            helper: 'Codes cannot contain spaces.',
            textCapitalization: TextCapitalization.characters,
            inputFormatters: <TextInputFormatter>[
              const _UpperCaseFormatter(),
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9-]')),
              LengthLimitingTextInputFormatter(32),
            ],
            validator: (v) {
              final s = (v ?? '').trim();
              if (s.isNotEmpty) {
                return RegExp(r'^[A-Z0-9-]+$').hasMatch(s)
                    ? null
                    : 'Use A–Z, 0–9 and - only';
              }
              // Don't trap an unrelated edit of a pre-migration branch that never
              // had a code — backend patchSchema lets an omitted code through.
              if (widget.isEdit &&
                  (_original?.code == null || _original!.code!.trim().isEmpty)) {
                return null;
              }
              return 'Branch code is required';
            },
          ),
          AnvField(
            controller: _address,
            label: 'Address',
            hint: 'Street, area',
            maxLines: 2,
            inputFormatters: <TextInputFormatter>[
              LengthLimitingTextInputFormatter(500),
            ],
            textCapitalization: TextCapitalization.words,
          ),
        ],
        <Widget>[
          AnvField(
            controller: _city,
            label: 'City',
            hint: 'e.g. Bengaluru',
            textCapitalization: TextCapitalization.words,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
          ),
          AnvField(
            controller: _state,
            label: 'State',
            hint: 'e.g. Karnataka',
            textCapitalization: TextCapitalization.words,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
          ),
          AnvField(
            controller: _pincode,
            label: 'Pincode',
            hint: '560001',
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(RegExp(r'[0-9]')),
              LengthLimitingTextInputFormatter(6),
            ],
            validator: (v) {
              final s = (v ?? '').trim();
              if (s.isEmpty) return null;
              return RegExp(r'^\d{6}$').hasMatch(s)
                  ? null
                  : 'Enter a 6-digit pincode';
            },
          ),
        ],
      ],
      trailing: <Widget>[
        OutlinedButton(
          onPressed: _verifying ? null : _verifyAddress,
          child: Text(_verifying ? 'Verifying…' : 'Verify address'),
        ),
        if (_validation != null) _validationPanel(context, _validation!),
      ],
    );
  }

  Widget _validationPanel(BuildContext context, AddressValidation v) {
    final colors = context.colors;
    final ok = v.complete;
    final accent = ok ? AppColors.success : AppColors.warning;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? BoxDecoration(
              color: context.hrmsClay.semanticSurface(accent),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: context.hrmsClay.semanticBorder(accent),
              ),
            )
          : BoxDecoration(
              color: accent.withValues(alpha: colors.isDark ? 0.14 : 0.08),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: accent.withValues(alpha: 0.35)),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ok ? Icons.verified_rounded : Icons.error_outline_rounded,
                size: 18,
                color: accent,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  ok ? 'Address verified' : 'Address needs a review',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          if ((v.formatted ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              v.formatted!.trim(),
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ],
          for (final issue in v.issues) ...[
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '•  ',
                  style: TextStyle(color: accent, fontWeight: FontWeight.w800),
                ),
                Expanded(
                  child: Text(
                    issue,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (v.hasLocation ||
              (v.city ?? '').trim().isNotEmpty ||
              (v.pincode ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Use verified address',
              icon: Icons.auto_fix_high_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: _applyValidation,
            ),
          ],
        ],
      ),
    );
  }

  /// `600:21204`. The frame's four fields are Latitude / Longitude on the left
  /// and Geofence radius / Timezone on the right.
  ///
  /// **The map, the place search and the sentence above them are undrawn.** The
  /// frame draws Latitude and Longitude as plain Text fields and nothing else —
  /// no map, no pin, no search box anywhere in any band. Typing coordinates is
  /// not a way to place a geofence, and `BranchMap` + `LocationSearchBox` have
  /// been here since Day 26. They span the card (`D-384`).
  ///
  /// **Two of the four are drawn as the wrong control.** Geofence radius is a
  /// range with a server-enforced 50..5000 bound, so it is a Slider; Timezone is
  /// a closed list of 12, so it is a Select. The frame draws both as Text fields
  /// because that is the only field component the file has. The repository is
  /// the authority on what a control does.
  Widget _locationSection(BuildContext context) {
    return AnvFormCard(
      title: 'Location & geofence',
      leading: <Widget>[
        Text(
          'Search a place, tap or drag the pin, or type coordinates. The circle '
          'is the geofence — staff can only punch in/out within this radius.',
          style: AnvType.caption.copyWith(color: context.anv.colors.textSecondary),
        ),
        LocationSearchBox(
          search: context.read<GeocodingApi>().search,
          onPicked: _onSearchPicked,
        ),
        BranchMap(
          latitude: _latVal,
          longitude: _lngVal,
          radiusM: _radius.round(),
          height: 220,
          onPick: _onMapPick,
        ),
      ],
      trailing: <Widget>[
        // Undrawn, like the map it belongs to. Without it a branch that has ever
        // had a pin can never go back to having none.
        if (_latVal != null || _lngVal != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _clearLocation,
              child: const Text('Clear location'),
            ),
          ),
      ],
      columns: <List<Widget>>[
        <Widget>[
          AnvField(
            controller: _lat,
            label: 'Latitude',
            hint: '12.9716',
            helper: 'Used to check a punch against the geofence.',
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]')),
            ],
            onChanged: (_) => _applyTypedLatLng(),
            validator: _latValidator,
          ),
          AnvField(
            controller: _lng,
            label: 'Longitude',
            hint: '77.5946',
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]')),
            ],
            onChanged: (_) => _applyTypedLatLng(),
            validator: _lngValidator,
          ),
        ],
        <Widget>[_radiusField(context), _timezoneDropdown()],
      ],
    );
  }

  /// The frame draws this as a Text field reading "150 m" (`600:21232`). It is a
  /// Slider, so the label and helper are spelt out with `AnvField`'s own three
  /// values rather than a second, invented scale.
  Widget _radiusField(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'Geofence radius',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AnvType.labelSm.copyWith(color: c.textSecondary),
              ),
            ),
            Text(
              '${_radius.round()} m',
              style: AnvType.labelSm.copyWith(
                color: c.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        Slider(
          value: _radius.clamp(_kRadiusMin, _kRadiusMax),
          min: _kRadiusMin,
          max: _kRadiusMax,
          divisions: 495, // 10 m steps across [50, 5000]
          label: '${_radius.round()} m',
          onChanged: (v) => setState(() => _radius = v),
        ),
        Text(
          'A punch outside this radius is flagged, not rejected.',
          style: AnvType.caption.copyWith(color: c.textTertiary),
        ),
      ],
    );
  }

  String? _latValidator(String? v) {
    final s = (v ?? '').trim();
    final other = _lng.text.trim();
    if (s.isEmpty) {
      return other.isEmpty ? null : 'Enter latitude too (or clear both)';
    }
    final d = double.tryParse(s);
    if (d == null || d < -90 || d > 90) {
      return 'Latitude must be between -90 and 90';
    }
    return null;
  }

  String? _lngValidator(String? v) {
    final s = (v ?? '').trim();
    final other = _lat.text.trim();
    if (s.isEmpty) {
      return other.isEmpty ? null : 'Enter longitude too (or clear both)';
    }
    final d = double.tryParse(s);
    if (d == null || d < -180 || d > 180) {
      return 'Longitude must be between -180 and 180';
    }
    return null;
  }

  Widget _timezoneDropdown() {
    final items = [..._kTimezones];
    if (!items.contains(_timezone)) items.add(_timezone);
    return AnvSearchableSelect<String>(
      value: _timezone,
      label: 'Timezone',
      items: [for (final tz in items) AnvSearchableItem(tz, tz)],
      onChanged: (v) => setState(() => _timezone = v ?? 'Asia/Kolkata'),
    );
  }

  /// `600:21254`. Manager on the left, Status on the right.
  ///
  /// Status is a **Switch**, not the Text field the frame draws — and it appears
  /// only when editing, because a branch being created is always active and a
  /// toggle that cannot be off is not a control. That leaves one column on
  /// create, which is what `AnvFormCard` does with a single list.
  Widget _managerSection(bool isEdit) {
    // The default branch anchors the workspace (the super_admin's branch) — it's
    // always active and can't be deactivated, so the toggle is locked off for it
    // (the backend also 409s the attempt).
    final isDefault = _original?.isDefault ?? false;
    return AnvFormCard(
      title: 'Manager & status',
      columns: <List<Widget>>[
        <Widget>[_managerDropdown()],
        if (isEdit)
          <Widget>[
            AnvStatusRow(
              value: isDefault ? true : _isActive,
              subtitle: isDefault
                  ? 'Your default branch is always active — it anchors your workspace and can\u2019t be deactivated.'
                  : 'Deactivating is blocked while people are still assigned.',
              onChanged: isDefault
                  ? null
                  : (v) => setState(() {
                      _isActive = v;
                      _isDirty = true;
                    }),
            ),
          ],
      ],
    );
  }

  Widget _managerDropdown() {
    final items = <AnvSearchableItem<String?>>[
      const AnvSearchableItem(null, 'No manager'),
      for (final u in _managers)
        AnvSearchableItem(u.id, u.pickerLabel, searchText: u.roleLabel),
    ];
    // Surface a stored manager that isn't in the loaded list (e.g. inactive) so
    // the trigger isn't blank (which invites an accidental wipe).
    if (_managerId != null && !_managers.any((u) => u.id == _managerId)) {
      items.add(
        AnvSearchableItem(
          _managerId,
          _original?.managerName ?? 'Current manager',
        ),
      );
    }
    return AnvSearchableSelect<String?>(
      value: _managerId,
      label: 'Manager',
      helper: 'Approves attendance and leave for this branch.',
      items: items,
      onChanged: (v) => setState(() => _managerId = v),
    );
  }

  Widget _loadErrorView() {
    final canRetry =
        widget.branchId != null && _uuidRe.hasMatch(widget.branchId!);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              size: 52,
              color: AppColors.error,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Couldn\'t load this branch to edit.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.textPrimary, height: 1.4),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (canRetry)
              AppButton(
                label: 'Retry',
                icon: Icons.refresh_rounded,
                onPressed: () => _fetchExisting(widget.branchId!),
                keepLabelOnMobile: true,
              )
            else
              AppButton(
                label: 'Back to branches',
                variant: AppButtonVariant.secondary,
                onPressed: () => Navigator.of(context).canPop()
                    ? Navigator.of(context).pop()
                    : context.go('/app/branches'),
                keepLabelOnMobile: true,
              ),
          ],
        ),
      ),
    );
  }
}

/// Forces typed / pasted text to upper-case — branch codes are stored upper-cased
/// (the backend also uppercases, so this just keeps the field in sync as you type).
class _UpperCaseFormatter extends TextInputFormatter {
  const _UpperCaseFormatter();
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final upper = newValue.text.toUpperCase();
    return upper == newValue.text ? newValue : newValue.copyWith(text: upper);
  }
}
