import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/lead_forms_api.dart';
import '../../state/integration_status_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level header inset. Carries `context.workforceHeaderPadding` — the
/// gutter the page title/action row and everything under it share (`D-401`;
/// Connections › Website forms Desktop `519:4136` / DARK `519:4258`).
const Key websiteFormsHeaderKey = ValueKey<String>('website-forms-header');

/// The data-table band's body block, at the SAME gutter as the header —
/// `context.workforceBodyPadding`. Only mounted at ≥1024, where the table
/// representation replaces the card registry; the two are never siblings, so
/// the compact band below keeps its own key rather than reusing this one.
const Key websiteFormsBodyKey = ValueKey<String>('website-forms-body');

/// The compact band's search/control row, at the same gutter x as the header.
/// Its bottom stays the control-band-to-list gap (component geometry, not a
/// page inset), so the whole inset is pinned by the band test rather than
/// derived.
const Key websiteFormsControlBandKey = ValueKey<String>(
  'website-forms-control-band',
);

/// Website Forms (Day 113) — admin creates a lead-capture form, copies the embed snippet onto their
/// website, and submissions flow into the CRM Leads inbox (with a "Website" source chip). Admin-tier
/// only (route-guarded, mirrors Connect Facebook). The public_key in the snippet is an opaque routing
/// key (not a secret); the submit endpoint is public + Turnstile/honeypot/rate-limit protected.
class WebsiteFormsPage extends StatefulWidget {
  const WebsiteFormsPage({super.key});

  @override
  State<WebsiteFormsPage> createState() => _WebsiteFormsPageState();
}

class _WebsiteFormsPageState extends State<WebsiteFormsPage> {
  final _search = TextEditingController();
  final _compactController = InMemoryWindowController();
  bool _loading = true;
  bool _creating = false;
  String? _busyId; // the form id whose toggle is in flight
  List<LeadForm> _forms = const [];
  String _status = 'all';
  String _submissions = 'all';
  Object? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _search.dispose();
    _compactController.dispose();
    super.dispose();
  }

  List<LeadForm> get _filteredForms {
    final query = _search.text.trim().toLowerCase();
    return _forms.where((form) {
      final matchesQuery =
          query.isEmpty ||
          form.name.toLowerCase().contains(query) ||
          form.publicKey.toLowerCase().contains(query);
      final matchesStatus = switch (_status) {
        'active' => form.isActive,
        'inactive' => !form.isActive,
        _ => true,
      };
      final matchesSubmissions = switch (_submissions) {
        'has_submissions' => form.submissionCount > 0,
        'no_submissions' => form.submissionCount == 0,
        _ => true,
      };
      return matchesQuery && matchesStatus && matchesSubmissions;
    }).toList();
  }

  List<FilterSpec> get _filterSpecs => [
    FilterSpec(
      label: 'Submissions',
      allLabel: 'Any submissions',
      icon: Icons.analytics_outlined,
      value: _submissions == 'all' ? null : _submissions,
      options: const [
        AppSearchableItem<String?>('has_submissions', 'Has submissions'),
        AppSearchableItem<String?>('no_submissions', 'No submissions'),
      ],
      onChanged: (value) => setState(() => _submissions = value ?? 'all'),
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _status == 'all' ? null : _status,
      options: const [
        AppSearchableItem<String?>('active', 'Active'),
        AppSearchableItem<String?>('inactive', 'Inactive'),
      ],
      onChanged: (value) => setState(() => _status = value ?? 'all'),
    ),
  ];

  String get _registryRefreshKey => [
    _search.text,
    _submissions,
    _status,
    for (final form in _forms)
      '${form.id}:${form.name}:${form.isActive}:${form.submissionCount}:'
          '${form.fields.length}:${form.publicKey}',
  ].join('|');

  void _clearFilters() {
    if (_status == 'all' && _submissions == 'all') return;
    setState(() {
      _status = 'all';
      _submissions = 'all';
    });
  }

  Future<void> _fetch() async {
    _compactController.reset();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final forms = await context.read<LeadFormsApi>().list();
      if (!mounted) return;
      setState(() {
        _forms = forms;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _create() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final form = await context.read<LeadFormsApi>().create();
      if (!mounted) return;
      setState(() {
        _forms = [form, ..._forms];
        _creating = false;
      });
      _compactController.reset();
      AppSnack.success(
        context,
        'Form created. Copy the embed code below onto your website.',
      );
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      AppSnack.error(context, 'Could not create the form. Please try again.');
    }
  }

  Future<void> _toggle(LeadForm form, bool active) async {
    if (_busyId != null) return;
    setState(() => _busyId = form.id);
    try {
      final updated = await context.read<LeadFormsApi>().setActive(
        form.id,
        active,
      );
      if (!mounted) return;
      setState(() {
        _forms = _forms.map((f) => f.id == updated.id ? updated : f).toList();
        _busyId = null;
      });
      _compactController.reset();
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not update the form.');
    }
  }

  void _copy(LeadForm form) {
    final snippet = form.embedSnippet;
    if (snippet == null || snippet.isEmpty) return;
    copyAppValue(
      context,
      label: 'embed code',
      value: snippet,
      copiedMessage: 'Embed code copied — paste it into your website HTML.',
    );
  }

  Future<void> _openEditor(LeadForm f) async {
    final updated = await showAppSideSheet<LeadForm>(
      context,
      child: _FormCustomizeDialog(form: f, api: context.read<LeadFormsApi>()),
    );
    if (updated != null && mounted) {
      setState(() {
        _forms = _forms.map((x) => x.id == updated.id ? updated : x).toList();
      });
      _compactController.reset();
      AppSnack.success(
        context,
        'Form updated — copy the embed code again to use the new design.',
      );
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'website-forms',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: _filterSpecs,
              onClearAll: _clearFilters,
              heroTag: 'website-forms-filter-fab',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The page gutter is the shared workforce body contract (`D-401`):
          // 28 across / 24 down on both wide bands, 16 / 16 on a phone, with
          // the header's bottom carrying the body's section gap (16 / 12).
          //
          // These frames have a Desktop and a DARK twin but no tablet or mobile
          // frame, so the mobile row is the HOUSE CONVENTION, not frame-backed:
          // the route genuinely renders on a phone inside the nav shell and
          // every other adopted screen spends 16 there. The header used to be a
          // flat const inset that never changed with width at all — a phone and
          // a 1280 desktop both got the desktop number.
          Padding(
            key: websiteFormsHeaderKey,
            padding: context.workforceHeaderPadding,
            child: PageHeaderRow(
              title: Text(
                'Website forms',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: context.pageTitleSize,
                  fontWeight: FontWeight.w800,
                ),
              ),
              actions: [
                AppButton(
                  label: _creating ? 'Creating…' : 'New form',
                  icon: Icons.add_rounded,
                  loading: _creating,
                  forceIconOnly: context.isCompact,
                  onPressed: _creating ? null : _create,
                ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading your website forms...');
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load your forms',
        message: 'Please check your connection and try again.',
        actionLabel: 'Retry',
        onAction: _fetch,
      );
    }
    if (context.useDataTable) return _table();
    return _cardRegistry();
  }

  Widget _table() {
    return SingleChildScrollView(
      // The table shell used to sit flush against the window edge while the
      // header was inset, so the column titles and the page title started at
      // different x. It is a child of the body now, at the header's gutter.
      child: Padding(
        key: websiteFormsBodyKey,
        padding: context.workforceBodyPadding,
        child: AppPagedDataTable<LeadForm>(
          naturalHeight: true,
          refreshKey: _registryRefreshKey,
          fetch: (page, limit) async {
            final forms = _filteredForms;
            final start = (page - 1) * limit;
            return PagedResult<LeadForm>(
              start >= forms.length
                  ? const []
                  : forms.skip(start).take(limit).toList(),
              forms.length,
            );
          },
          controlBand: Row(
            children: [
              Expanded(
                child: AppSearchField(
                  controller: _search,
                  hintText: 'Search website forms',
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          columnFilters: {1: _filterSpecs[0], 2: _filterSpecs[1]},
          columns: const [
            DataColumn(label: Text('FORM NAME')),
            DataColumn(label: Text('SUBMISSIONS'), numeric: true),
            DataColumn(label: Text('STATUS')),
            DataColumn(label: Text('ENABLED FIELDS'), numeric: true),
            DataColumn(label: Text('PUBLIC KEY')),
            DataColumn(label: Text('ACTION')),
          ],
          minTableWidth: 1120,
          cellsBuilder: (context, form, _) => [
            DataCell(
              Text(form.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            DataCell(
              Align(
                alignment: Alignment.centerRight,
                child: Text('${form.submissionCount}'),
              ),
            ),
            DataCell(
              AppChip(
                label: form.isActive ? 'Active' : 'Inactive',
                variant: form.isActive
                    ? AppChipVariant.success
                    : AppChipVariant.neutral,
                dense: true,
              ),
            ),
            DataCell(
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '${form.fields.where((field) => field.enabled).length}',
                ),
              ),
            ),
            DataCell(
              SelectableText(
                form.publicKey,
                maxLines: 1,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
            DataCell(_tableActions(form)),
          ],
          emptyBuilder: (_) => _filteredEmpty(),
        ),
      ),
    );
  }

  /// Clearance under the last card so the compact Filters FAB never sits on
  /// top of it. Component geometry, not a page inset — it stays flat across
  /// bands and is spent on TOP of nothing else, because the body's own bottom
  /// pad would disappear under the FAB anyway.
  static const double _filterFabClearance = 112;

  Widget _cardRegistry() {
    final forms = _filteredForms;
    // The compact band shares the header's x. The header already spent the
    // body's top pad, so both blocks under it open at 0.
    final gutter = context.workforceBodyPadding;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          key: websiteFormsControlBandKey,
          padding: EdgeInsets.fromLTRB(
            gutter.left,
            0,
            gutter.right,
            AppSpacing.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: AppSearchField(
                  controller: _search,
                  hintText: 'Search website forms',
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: forms.isEmpty
              ? _filteredEmpty()
              : InMemoryWindowedListView<LeadForm>(
                  controller: _compactController,
                  refreshKey: _registryRefreshKey,
                  items: forms,
                  onRefresh: _fetch,
                  padding: EdgeInsets.fromLTRB(
                    gutter.left,
                    0,
                    gutter.right,
                    _filterFabClearance,
                  ),
                  separatorHeight: AppSpacing.lg,
                  itemBuilder: (_, form, _) => _formCard(form),
                ),
        ),
      ],
    );
  }

  Widget _filteredEmpty() {
    if (_forms.isEmpty) return _emptyForms();
    return const EmptyState(
      embedded: true,
      title: 'No matching forms',
      message: 'Change the search or filters.',
    );
  }

  Widget _tableActions(LeadForm form) {
    final busy = _busyId == form.id;
    if (busy) {
      return const SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Customize',
          onPressed: () => _openEditor(form),
          icon: const Icon(Icons.tune_rounded, size: 19),
        ),
        if ((form.embedSnippet ?? '').isNotEmpty)
          AppCopyIconButton(
            label: 'embed code',
            value: form.embedSnippet!,
            copiedMessage:
                'Embed code copied — paste it into your website HTML.',
          ),
        IconButton(
          tooltip: form.isActive ? 'Disable form' : 'Enable form',
          onPressed: () => _toggle(form, !form.isActive),
          icon: Icon(
            form.isActive ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 19,
          ),
        ),
      ],
    );
  }

  Widget _emptyForms() => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.xl),
    child: EmptyState(
      title: 'No website forms yet',
      message:
          'Create your first form to start capturing leads from your website.',
      actionLabel: 'New form',
      onAction: _create,
    ),
  );

  Widget _formCard(LeadForm f) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      f.name,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${f.submissionCount} submission${f.submissionCount == 1 ? '' : 's'}'
                      '${f.isActive ? '' : '  •  disabled'}',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (_busyId == f.id)
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Switch(value: f.isActive, onChanged: (v) => _toggle(f, v)),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Embed code',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 180),
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.border),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                f.embedSnippet ?? '',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 11.5,
                  fontFamily: 'monospace',
                  height: 1.4,
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Customize',
                  icon: Icons.tune_rounded,
                  variant: AppButtonVariant.tertiary,
                  onPressed: () => _openEditor(f),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Copy embed code',
                  icon: Icons.copy_rounded,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _copy(f),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Customize editor (Day 114) — fields (enable/required), brand color, consent text, thank-you
/// message, and redirect URL. Saves via PATCH; the server re-normalizes (sanitizes colors/redirect,
/// keeps phone-or-email enabled + consent present) and returns the form with a fresh embed snippet.
class _FormCustomizeDialog extends StatefulWidget {
  const _FormCustomizeDialog({required this.form, required this.api});

  final LeadForm form;
  final LeadFormsApi api;

  @override
  State<_FormCustomizeDialog> createState() => _FormCustomizeDialogState();
}

class _FormCustomizeDialogState extends State<_FormCustomizeDialog> {
  late final TextEditingController _color;
  late final TextEditingController _redirect;
  late final TextEditingController _success;
  late final TextEditingController _consent;
  late List<FormFieldConfig> _fields;
  bool _saving = false;

  static const _presets = [
    '#4f46e5',
    '#0ea5e9',
    '#16a34a',
    '#db2777',
    '#f59e0b',
    '#111827',
  ];
  static const _defaults = [
    FormFieldConfig(key: 'name', label: 'Name', enabled: true, required: true),
    FormFieldConfig(
      key: 'email',
      label: 'Email',
      enabled: true,
      required: false,
    ),
    FormFieldConfig(
      key: 'phone',
      label: 'Phone',
      enabled: true,
      required: false,
    ),
    FormFieldConfig(key: 'city', label: 'City', enabled: true, required: false),
    FormFieldConfig(
      key: 'message',
      label: 'Message',
      enabled: true,
      required: false,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _color = TextEditingController(text: widget.form.primaryColor);
    _redirect = TextEditingController(text: widget.form.redirectUrl ?? '');
    _success = TextEditingController(text: widget.form.successMessage);
    _consent = TextEditingController(text: widget.form.consentLabel);
    _fields = (widget.form.fields.isNotEmpty ? widget.form.fields : _defaults)
        .map((f) => f.copyWith())
        .toList();
  }

  @override
  void dispose() {
    _color.dispose();
    _redirect.dispose();
    _success.dispose();
    _consent.dispose();
    super.dispose();
  }

  Color _parseColor(String hex) {
    final h = hex.replaceAll('#', '').trim();
    final v = h.length == 6 ? int.tryParse(h, radix: 16) : null;
    return v == null ? AppColors.primary : Color(0xFF000000 | v);
  }

  bool get _hasReachable {
    final email = _fields.firstWhere(
      (f) => f.key == 'email',
      orElse: () => _defaults[1],
    );
    final phone = _fields.firstWhere(
      (f) => f.key == 'phone',
      orElse: () => _defaults[2],
    );
    return email.enabled || phone.enabled;
  }

  static const _labels = {
    'name': 'Name',
    'email': 'Email',
    'phone': 'Phone',
    'city': 'City',
    'message': 'Message',
  };

  Future<void> _save() async {
    if (_saving) return;
    if (!_hasReachable) {
      AppSnack.warning(
        context,
        'Keep at least Phone or Email enabled — we need a way to reach the lead.',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final updated = await widget.api.update(
        widget.form.id,
        primaryColor: _color.text.trim(),
        redirectUrl: _redirect.text.trim(),
        successMessage: _success.text.trim(),
        consentLabel: _consent.text.trim(),
        fields: _fields,
      );
      if (!mounted) return;
      Navigator.of(context).pop(updated);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Customize form',
      onClose: () => Navigator.of(context).pop(),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(AppSpacing.xl),
        children: [
          // Approved W5 banner, verified true against the repository.
          const AppInlineNotice(
            title:
                'The public key in the embed snippet routes the submission. It is not a '
                'secret — the submit endpoint is protected by rate limiting and a bot check.',
          ),
          const SizedBox(height: AppSpacing.lg),
          _sectionLabel('Fields'),
          for (final field in _fields) _fieldRow(field),
          const SizedBox(height: AppSpacing.lg),
          _sectionLabel('Brand color'),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: _parseColor(_color.text),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: colors.border),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppTextField(
                  controller: _color,
                  label: 'Hex color',
                  icon: Icons.palette_outlined,
                  hint: '#4f46e5',
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final preset in _presets)
                GestureDetector(
                  onTap: () => setState(() => _color.text = preset),
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: _parseColor(preset),
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.border),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _sectionLabel('Messages'),
          const SizedBox(height: AppSpacing.sm),
          AppTextField(
            controller: _consent,
            label: 'Consent checkbox text',
            icon: Icons.verified_user_outlined,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _success,
            label: 'Thank-you message',
            icon: Icons.check_circle_outline,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _redirect,
            label: 'Redirect URL (optional)',
            icon: Icons.link_rounded,
            hint: 'https://yoursite.com/thank-you',
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
      bottomNavigationBar: HrmsClayControlBar(
        safeBottom: true,
        fallbackBorderColor: colors.border,
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: _saving ? null : () => Navigator.of(context).pop(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: _saving ? 'Saving…' : 'Save',
                icon: Icons.save_outlined,
                loading: _saving,
                keepLabelOnMobile: true,
                onPressed: _saving ? null : _save,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String t) => Text(
    t.toUpperCase(),
    style: TextStyle(
      color: context.colors.textSecondary,
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.4,
    ),
  );

  Widget _fieldRow(FormFieldConfig f) {
    final colors = context.colors;
    final i = _fields.indexWhere((x) => x.key == f.key);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _labels[f.key] ?? f.key,
              style: TextStyle(color: colors.textPrimary, fontSize: 14),
            ),
          ),
          if (f.enabled) ...[
            Text(
              'Required',
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
            Checkbox(
              value: f.required,
              onChanged: (v) =>
                  setState(() => _fields[i] = f.copyWith(required: v ?? false)),
            ),
          ],
          Switch(
            value: f.enabled,
            onChanged: (v) =>
                setState(() => _fields[i] = f.copyWith(enabled: v)),
          ),
        ],
      ),
    );
  }
}
