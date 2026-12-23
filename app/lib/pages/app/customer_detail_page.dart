import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/custom_field_def.dart';
import '../../models/customer.dart';
import '../../models/lead_conversion.dart';
import '../../models/stage_event.dart';
import '../../models/task.dart';
import '../../services/customer_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import 'calls_tab.dart';
import '../../widgets/anv_record_card.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/app_time_picker_field.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/color_cards.dart';
import '../../widgets/lead_assign_sheet.dart';
import '../../widgets/lead_conversion_sheet.dart';
import '../../widgets/lead_custom_field_schema_adapter.dart';
import '../../widgets/stage_chip.dart';
import '../../widgets/whatsapp_window_chip.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// The 360° lead/customer profile (apptask Day-13). Opened from the Lead Inbox
/// as a side-sheet (or at `/app/leads/:id` via deep link). Tabs: Profile ·
/// Tasks · History · Calls (call recordings + notes, §7.7 Day 94).
/// The profile tab's own box, so a test can read the band gutter it was
/// given rather than its position on screen (`D-391`).
const Key customer360BodyKey = ValueKey<String>('customer-360-body');

class CustomerDetailPage extends StatefulWidget {
  const CustomerDetailPage({
    super.key,
    required this.id,
    this.inSheet = false,
    this.onChanged,
    this.initialTabIndex = 0,
  });

  /// Day 99 — the Calls tab's index, so a deep link (?tab=calls) and tests reference one
  /// named constant instead of a raw literal that a future tab reorder would silently break.
  static const int callsTabIndex = 3;

  final String id;

  /// True when hosted inside a side-sheet (shows a close-X instead of back).
  final bool inSheet;

  /// Which tab to open on (Profile=0 … Calls=3). A coaching-feedback deep link
  /// (`anvatrix://customer/<id>/calls`) passes [callsTabIndex]; defaults to Profile.
  final int initialTabIndex;

  /// Fired the instant an in-sheet edit / task succeeds, so the opener (inbox /
  /// pipeline) can refresh IMMEDIATELY — independent of how the sheet is later
  /// dismissed (scrim tap / ESC / back / close-X all drop the popped value).
  final VoidCallback? onChanged;

  @override
  State<CustomerDetailPage> createState() => _CustomerDetailPageState();
}

class _CustomerDetailPageState extends State<CustomerDetailPage> {
  CustomerDetail? _detail;

  /// Conversion Details (the bill) of a Won lead. Null until loaded, and for a lead that is not
  /// Won — then the Profile tab shows no Conversion history section at all.
  LeadConversions? _conversions;
  bool _loading = true;
  String? _error;
  bool _didInitialLoad = false;
  bool _openingConversation = false;
  bool _changed = false; // an edit/task happened → caller should refresh
  List<CustomFieldDef> _fieldDefs =
      const []; // industry custom-field schema (§7.23)

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInitialLoad) {
      _didInitialLoad = true;
      _load();
      _loadFieldDefs();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<CustomerApi>();
      final d = await api.getDetail(widget.id);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _loading = false;
        if (d.customer.lifecycleStage != 'won') _conversions = null;
      });
      if (d.customer.lifecycleStage == 'won') _loadConversions();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _err(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this lead. Please try again.';
      });
    }
  }

  /// A Won lead's conversions + the showroom list (non-fatal — the section is hidden on failure).
  Future<void> _loadConversions() async {
    try {
      final c = await context.read<CustomerApi>().getConversions(widget.id);
      if (mounted) setState(() => _conversions = c);
    } catch (_) {
      if (mounted) setState(() => _conversions = null);
    }
  }

  /// Open the Conversion Details form ("Record another purchase" once one exists).
  Future<void> _recordConversion() async {
    final info = _conversions;
    final customer = _detail?.customer;
    if (info == null || customer == null) return;
    final saved = await showLeadConversionSheet(
      context,
      customerId: widget.id,
      customerName: customer.name.isEmpty ? 'Lead' : customer.name,
      showrooms: info.showrooms,
      alreadyRecorded: info.items.length,
      previous: info.items.isEmpty ? null : info.items.last,
      purchaseClosedFrom: info.purchaseClosedFrom,
    );
    if (saved && mounted) {
      _changed = true;
      widget.onChanged?.call(); // refresh the opener now, not on close
      _loadConversions();
    }
  }

  /// Owner / admin: take a typed-in entry off (it stays as history, and no longer counts).
  Future<void> _cancelConversion(LeadConversion v) async {
    final answer = await showAppConfirm(
      context,
      title: 'Cancel this entry?',
      message:
          '${conversionTypeLabel(v.type)} of ₹${inr(v.totalAmount)} will no longer count for '
          'the deal value or the incentive. It cannot be put back — it would have to be entered again.',
      confirmLabel: 'Cancel entry',
      cancelLabel: 'Keep it',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason',
      noteHint: 'e.g. Entered twice',
      icon: Icons.delete_outline,
    );
    if (!answer.confirmed || !mounted) return;
    try {
      await context.read<CustomerApi>().cancelConversion(
        widget.id,
        v.id,
        reason: (answer.note ?? '').trim(),
      );
      if (!mounted) return;
      AppSnack.success(context, 'Entry cancelled.');
      _changed = true;
      widget.onChanged?.call();
      _load();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? '${data['error'] ?? ''}' : '';
      AppSnack.error(
        context,
        code == 'remove_on_erp_bills'
            ? 'This bill came from the showroom billing. Take it off on the Showroom bills screen.'
            : 'Could not cancel the entry.',
      );
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not cancel the entry.');
    }
  }

  Future<void> _openBillUrl(String url) async {
    final uri = Uri.tryParse(url);
    final ok =
        uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      AppSnack.error(context, 'Could not open the bill link.');
    }
  }

  /// Fetch the tenant's industry custom-field schema (non-fatal — hidden on failure).
  Future<void> _loadFieldDefs() async {
    try {
      final defs = await context.read<CustomerApi>().fetchFieldDefs();
      if (mounted) setState(() => _fieldDefs = defs);
    } catch (_) {
      /* a hidden section is the safe default */
    }
  }

  String _err(DioException e) {
    if (e.response?.statusCode == 404) return 'This lead was not found.';
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load this lead. Please try again.';
  }

  Future<void> _launch(String scheme, String value) async {
    final what = scheme == 'tel' ? 'the dialer' : 'your mail app';
    try {
      final ok = await launchUrl(Uri(scheme: scheme, path: value));
      if (!ok && mounted) AppSnack.warning(context, 'Could not open $what.');
    } catch (_) {
      if (mounted) AppSnack.warning(context, 'Could not open $what.');
    }
  }

  Future<void> _openEdit() async {
    final d = _detail;
    if (d == null) return;
    final changed = await openEditLeadSheet(context, d.customer);
    if (changed == true && mounted) {
      _changed = true;
      widget.onChanged?.call(); // refresh the opener now, not on close
      _load();
    }
  }

  /// Admin tier: hand this one lead to another CRM user (20-Dec-2026, owner request).
  Future<void> _reassign() async {
    final changed = await showLeadAssignSheet(
      context,
      customerIds: [widget.id],
    );
    if (changed && mounted) {
      _changed = true;
      widget.onChanged?.call(); // refresh the opener now, not on close
      _load();
    }
  }

  /// [followUp] opens the same dialog from the Profile tab's "Add follow-up": it is still an
  /// ordinary task (so it gets the same reminders), just pre-titled for the lead.
  Future<void> _addTask({bool followUp = false}) async {
    final api = context.read<CustomerApi>();
    final loader = context
        .read<LoadingController>(); // capture before the sheet await
    final leadName = _detail?.customer.name.trim() ?? '';
    final result = await showAppFormDialog<_NewTask>(
      context,
      child: _AddTaskDialog(followUpFor: followUp ? leadName : null),
    );
    if (result == null) return;
    try {
      await loader.run(
        () => api.addTask(
          widget.id,
          title: result.title,
          type: result.type,
          dueAt: result.dueAt,
        ),
      );
      if (!mounted) return;
      _changed = true;
      widget.onChanged?.call(); // refresh the opener now, not on close
      AppSnack.success(context, followUp ? 'Follow-up added.' : 'Task added.');
      _load();
    } on DioException catch (e) {
      if (!mounted) return;
      AppSnack.error(context, _err(e));
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not add the task.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    final colors = context.colors;
    final body = _loading
        ? const BrandLoadingView()
        : _error != null
        ? _errorView(_error!)
        : _content(d!);
    final actions = <Widget>[
      if (d != null)
        IconButton(
          tooltip: 'Manage consent',
          onPressed: () => context.push(
            '/app/leads/${widget.id}/consent?name=${Uri.encodeComponent(d.customer.name)}',
          ),
          icon: Icon(Icons.privacy_tip_outlined, color: colors.textPrimary),
        ),
      if (d != null)
        IconButton(
          tooltip: 'Edit lead',
          onPressed: _openEdit,
          icon: const Icon(Icons.edit_outlined, color: AppColors.primary),
        ),
    ];

    // In a side-sheet the page keeps its own compact close-X chrome; as a full route it
    // adopts the shared app shell (sidebar + topbar + standard backdrop).
    if (widget.inSheet) {
      return AppSideSheetScaffold(
        title: d?.customer.name ?? 'Lead details',
        onClose: () => Navigator.of(context).maybePop(_changed),
        actions: actions,
        body: body,
      );
    }

    return AppShell(
      activeNav: 'leads',
      title: d?.customer.name ?? 'Lead details',
      showBack: true,
      actions: actions,
      child: body,
    );
  }

  Widget _errorView(String message) {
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
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.textPrimary, height: 1.4),
            ),
            const SizedBox(height: AppSpacing.lg),
            AppButton(
              label: 'Retry',
              icon: Icons.refresh_rounded,
              onPressed: _load,
              keepLabelOnMobile: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(CustomerDetail d) {
    final colors = context.colors;
    // NOTE: the tabs list and the TabBarView children list MUST stay the same length
    // (DefaultTabController.length below) — a mismatch panics at runtime. 4 entries each.
    return DefaultTabController(
      length: 4,
      initialIndex: widget.initialTabIndex,
      child: Column(
        children: [
          _header(d.customer),
          ColoredBox(
            color: colors.surface,
            // isScrollable so 4 labels never clip/wrap on a full-width phone sheet at a
            // large OS font scale (the sheet is full-width on mobile, not 480px).
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: AppColors.primary,
              unselectedLabelColor: colors.textSecondary,
              indicatorColor: AppColors.primary,
              tabs: const [
                Tab(text: 'Profile'),
                Tab(text: 'Tasks'),
                Tab(text: 'History'),
                Tab(text: 'Calls'),
              ],
            ),
          ),
          Divider(height: 1, color: colors.border),
          Expanded(
            child: TabBarView(
              children: [
                _profileTab(d.customer),
                _tasksTab(d.tasks),
                _historyTab(d.history, d.customer),
                // Lazy: CallsTab fetches only when this tab is first built (TabBarView
                // builds the page on demand), never via the detail-page getDetail().
                CallsTab(customerId: widget.id),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── header ───────────────────────────────────────────────────────────────
  Widget _header(Customer c) {
    final colors = context.colors;
    final hasPhone = c.phone != null && c.phone!.isNotEmpty;
    final hasEmail = c.email != null && c.email!.isNotEmpty;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      // Light: the soft white→lavender lift (unchanged). Dark: the surface steps
      // off the canvas with a faint violet tint — an ink drop-shadow is invisible
      // on a dark canvas, so a 1px bottom border draws the separation instead.
      decoration: BoxDecoration(
        gradient: colors.isDark
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  colors.surface,
                  Color.alphaBlend(
                    AppColors.accentViolet.withValues(alpha: 0.10),
                    colors.surface,
                  ),
                ],
              )
            : const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFFFFFFFF), Color(0xFFF3F1FE)],
              ),
        border: colors.isDark
            ? Border(bottom: BorderSide(color: colors.border))
            : null,
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _avatar(c.name),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.name.isEmpty ? 'Unnamed lead' : c.name,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontSize: context.pageTitleSize,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      children: [
                        StageChip(c.lifecycleStage),
                        if (c.hasScore) _scoreChip(c.score!),
                        if (_detail?.whatsappWindow != null)
                          WhatsappWindowChip(window: _detail!.whatsappWindow!),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          // Colourful stat boxes (the snackbar-style boxes Vipin likes).
          // IntrinsicHeight bounds the Row's height so the three equal-height
          // (stretch) StatBoxes don't demand infinite height in the scroll view.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: StatBox(
                    icon: Icons.speed,
                    value: c.hasScore ? '${c.score}' : '—',
                    label: 'Lead score',
                    color: AppColors.secondary,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: StatBox(
                    icon: Icons.flag_outlined,
                    value: _cap(c.lifecycleStage),
                    label: 'Stage',
                    color: stageColor(c.lifecycleStage),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: StatBox(
                    icon: Icons.thermostat_outlined,
                    value: c.temperature != null ? _cap(c.temperature!) : '—',
                    label: 'Temp.',
                    color: AppColors.tertiary,
                  ),
                ),
              ],
            ),
          ),
          if (hasPhone || hasEmail) ...[
            const SizedBox(height: AppSpacing.lg),
            Row(
              children: [
                if (hasPhone)
                  Expanded(
                    child: AppButton(
                      label: 'WhatsApp',
                      iconWidget: const FaIcon(
                        FontAwesomeIcons.whatsapp,
                        size: 18,
                      ),
                      loading: _openingConversation,
                      onPressed: _openingConversation
                          ? null
                          : () => _openConversation(c),
                    ),
                  ),
                if (hasPhone) const SizedBox(width: AppSpacing.md),
                if (hasPhone)
                  Expanded(
                    child: AppButton(
                      label: 'Call',
                      icon: Icons.call_outlined,
                      variant: AppButtonVariant.secondary,
                      onPressed: () => _launch('tel', c.phone!),
                    ),
                  ),
                if (hasPhone && hasEmail) const SizedBox(width: AppSpacing.md),
                if (hasEmail)
                  Expanded(
                    child: AppButton(
                      label: 'Email',
                      icon: Icons.mail_outline,
                      variant: AppButtonVariant.secondary,
                      onPressed: () => _launch('mailto', c.email!),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Open the full-screen WhatsApp conversation (Day 76). A detail side-sheet is
  // a pageless route on the root Navigator. Close it completely before adding
  // the GoRouter page so the chat cannot remain hidden under stale sheet chrome.
  Future<void> _openConversation(Customer c) async {
    if (_openingConversation) return;
    final name = Uri.encodeComponent(c.name.isEmpty ? 'Conversation' : c.name);
    final destination = '/app/leads/${widget.id}/conversation?name=$name';
    final initialWindow = _detail?.whatsappWindow;
    final router = GoRouter.of(context);

    setState(() => _openingConversation = true);
    try {
      if (widget.inSheet) {
        final sheetRoute = ModalRoute.of(context);
        Navigator.of(context, rootNavigator: true).pop(_changed);
        if (sheetRoute != null) await sheetRoute.completed;
        await router.push(destination, extra: initialWindow);
      } else {
        await router.push(destination, extra: initialWindow);
      }
    } finally {
      if (mounted) setState(() => _openingConversation = false);
    }
  }

  // ── profile tab ───────────────────────────────────────────────────────--
  Widget _profileTab(Customer c) {
    final colors = context.colors;
    final tempLabel = c.temperature == null ? '—' : _cap(c.temperature!);
    return ListView(
      key: customer360BodyKey,
      padding: _bodyPadding,
      children: [
        _card([
          _infoRow(Icons.call_outlined, 'Phone', c.phone ?? '—'),
          _infoRow(Icons.mail_outline, 'Email', c.email ?? '—'),
          _infoRow(Icons.location_city_outlined, 'City', c.city ?? '—'),
          _infoRow(Icons.thermostat_outlined, 'Temperature', tempLabel),
          _infoRow(Icons.speed, 'Lead score', c.hasScore ? '${c.score}' : '—'),
          if (c.hasScore) _scoreWhy(c),
          if (c.sourceLabel != null)
            _infoRow(Icons.campaign_outlined, 'Source', c.sourceLabel!),
          _infoRow(
            Icons.person_outline,
            'Assigned to',
            c.assignedAgentName ?? 'Unassigned',
          ),
          // Re-owning a lead is an admin-tier action — the same tier that can Distribute.
          if (const {
            'super_admin',
            'admin',
          }.contains(context.watch<AppState>().currentUser?.role ?? ''))
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton(
                key: const ValueKey('lead-reassign'),
                label: c.assignedAgentName == null ? 'Assign' : 'Reassign',
                icon: Icons.how_to_reg_outlined,
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: _reassign,
              ),
            ),
        ]),
        // Personal details — only when at least one is set (no card full of "—").
        if (c.gender != null ||
            c.dob != null ||
            c.doa != null ||
            (c.maritalStatus != null && c.maritalStatus != 'unknown')) ...[
          const SizedBox(height: AppSpacing.lg),
          _card([
            if (c.gender != null)
              _infoRow(
                Icons.wc_outlined,
                'Gender',
                _cap(c.gender!.replaceAll('_', ' ')),
              ),
            if (c.dob != null)
              _infoRow(Icons.cake_outlined, 'Date of birth', _fmtDate(c.dob)),
            if (c.maritalStatus != null && c.maritalStatus != 'unknown')
              _infoRow(
                Icons.favorite_border,
                'Marital status',
                _cap(c.maritalStatus!),
              ),
            if (c.doa != null)
              _infoRow(
                Icons.celebration_outlined,
                'Anniversary',
                _fmtDate(c.doa),
              ),
          ]),
        ],
        ..._industryRows(c),
        const SizedBox(height: AppSpacing.lg),
        _card([
          _infoRow(Icons.event_outlined, 'Created', _fmtDate(c.createdAt)),
          _infoRow(
            Icons.history_toggle_off,
            'Last contacted',
            _fmtDate(c.lastContactedAt),
          ),
          // Date AND time: the reminders go out one hour before and at this time.
          _infoRow(
            Icons.notifications_outlined,
            'Next follow-up',
            c.nextFollowUpAt == null
                ? 'Not planned'
                : _fmtDateTime(c.nextFollowUpAt),
          ),
          // Anyone who can open the lead can plan its follow-up (it is a task on the lead).
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              key: const ValueKey('lead-add-follow-up'),
              label: 'Add follow-up',
              icon: Icons.add_alert_outlined,
              variant: AppButtonVariant.tertiary,
              keepLabelOnMobile: true,
              onPressed: () => _addTask(followUp: true),
            ),
          ),
        ]),
        ..._conversionHistory(),
        if (c.tags.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          _sectionLabel('Tags'),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final t in c.tags)
                Chip(
                  label: Text(t),
                  backgroundColor: colors.surfaceMuted,
                  side: BorderSide(color: colors.border),
                ),
            ],
          ),
        ],
        if (c.notes != null && c.notes!.trim().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          _sectionLabel('Notes'),
          const SizedBox(height: AppSpacing.sm),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.border),
            ),
            child: Text(
              c.notes!,
              style: TextStyle(color: colors.textPrimary, height: 1.5),
            ),
          ),
        ],
      ],
    );
  }

  // ── conversion history (Won leads) ────────────────────────────────────────
  /// "Purchase #1, #2 …" — what was sold on this Won lead, and the button to record another.
  /// Empty (no section at all) for a lead that is not Won or when the list could not load.
  List<Widget> _conversionHistory() {
    final info = _conversions;
    if (info == null || !info.available) return const [];
    if (info.items.isEmpty && !info.canRecord) return const [];
    return [
      const SizedBox(height: AppSpacing.lg),
      _sectionLabel('Conversion history'),
      const SizedBox(height: AppSpacing.sm),
      if (info.items.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: Text(
            info.purchaseClosedFrom != null
                ? 'No bill yet. A purchase appears here by itself, from the showroom billing.'
                : 'No conversion details yet. Record what this customer bought.',
            key: const ValueKey('lead-conversions-empty'),
            style: TextStyle(color: context.colors.textSecondary),
          ),
        ),
      for (var i = 0; i < info.items.length; i++) ...[
        _conversionCard(info.items[i], i + 1),
        const SizedBox(height: AppSpacing.md),
      ],
      if (info.canRecord)
        AppButton(
          key: const ValueKey('lead-record-conversion'),
          label: info.purchaseClosedFrom != null
              ? 'Add a Kitty enrolment'
              : info.items.isEmpty
              ? 'Add conversion details'
              : 'Record another purchase',
          icon: Icons.receipt_long_outlined,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          fullWidth: true,
          onPressed: _recordConversion,
        ),
    ];
  }

  Widget _conversionCard(LeadConversion v, int number) {
    final by = [
      if (v.recordedByName != null && v.recordedByName!.isNotEmpty)
        v.recordedByName!,
      if (v.createdAt != null) formatDateTime(v.createdAt),
    ].join(' · ');
    return KeyedSubtree(
      key: ValueKey('lead-conversion-${v.id}'),
      child: _card([
        _infoRow(
          Icons.verified_outlined,
          'Purchase #$number',
          '${conversionTypeLabel(v.type)} · ₹${inr(v.totalAmount)}',
        ),
        _infoRow(Icons.badge_outlined, 'Customer ID', v.storeCustomerId),
        _infoRow(Icons.phone_android_outlined, 'Mobile', v.customerMobile),
        _infoRow(Icons.storefront_outlined, 'Showroom', v.showroomLabel),
        if (v.hasKitty) ...[
          for (final k in v.kittyEntries)
            _infoRow(
              Icons.savings_outlined,
              'Kitty',
              'Group ${k.groupNo} · A/c ${k.accountNo} · ₹${inr(k.amount)}',
            ),
          if (v.kittyEntries.length > 1)
            _infoRow(Icons.functions, 'Kitty total', '₹${inr(v.kittyAmount)}'),
          _infoRow(
            Icons.event_outlined,
            'Enrolment date',
            _fmtDate(v.kittyEnrolmentDate),
          ),
        ],
        if (v.hasPurchase) ...[
          for (final inv in v.invoices)
            _infoRow(
              Icons.receipt_long_outlined,
              'Invoice',
              '${inv.number} · ₹${inr(inv.amount)}',
            ),
          if (v.invoices.length > 1)
            _infoRow(
              Icons.functions,
              'Purchase total',
              '₹${inr(v.purchaseAmount)}',
            ),
          _infoRow(Icons.event_outlined, 'Bill date', _fmtDate(v.billDate)),
        ],
        if (v.fromErp)
          _infoRow(
            Icons.sync_alt_rounded,
            'Source',
            'Showroom billing${v.createdAt == null ? '' : ' · ${formatDateTime(v.createdAt)}'}',
          )
        else if (by.isNotEmpty)
          _infoRow(Icons.edit_note_outlined, 'Recorded', by),
        if (!v.fromErp && (_conversions?.canCancel ?? false))
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              key: ValueKey('lead-conversion-cancel-${v.id}'),
              label: 'Cancel this entry',
              icon: Icons.delete_outline,
              variant: AppButtonVariant.tertiary,
              keepLabelOnMobile: true,
              onPressed: () => _cancelConversion(v),
            ),
          ),
        if (v.billUrl != null && v.billUrl!.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              key: ValueKey('lead-conversion-bill-${v.id}'),
              label: 'Open bill link',
              icon: Icons.open_in_new,
              variant: AppButtonVariant.tertiary,
              keepLabelOnMobile: true,
              onPressed: () => _openBillUrl(v.billUrl!),
            ),
          ),
      ]),
    );
  }

  // ── tasks tab ──────────────────────────────────────────────────────────--
  Widget _tasksTab(List<Task> tasks) {
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      children: [
        AppButton(
          label: 'Add task',
          icon: Icons.add,
          variant: AppButtonVariant.secondary,
          fullWidth: true,
          onPressed: _addTask,
        ),
        const SizedBox(height: AppSpacing.lg),
        if (tasks.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xl),
            child: Center(
              child: Text(
                'No tasks yet. Add a follow-up to stay on top of this lead.',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.textSecondary),
              ),
            ),
          )
        else
          for (final t in tasks) ...[
            _taskTile(t),
            const SizedBox(height: AppSpacing.md),
          ],
      ],
    );
  }

  Widget _taskTile(Task t) {
    final colors = context.colors;
    final done = t.isDone;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.border),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            done ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 20,
            color: done ? AppColors.success : colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                    decoration: done ? TextDecoration.lineThrough : null,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (t.type != null) _cap(t.type!.replaceAll('_', ' ')),
                    if (t.dueAt != null) 'Due ${_fmtDateTime(t.dueAt)}',
                  ].join('  •  '),
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── history tab ─────────────────────────────────────────────────────────
  Widget _historyTab(List<StageEvent> history, Customer c) {
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      children: [
        for (final e in history)
          _timelineRow(
            'Stage changed',
            [
              if (e.reason != null && e.reason!.isNotEmpty) e.reason!,
              _fmtDateTime(e.changedAt),
            ].join('  •  '),
          ),
        _timelineRow('Lead created', _fmtDateTime(c.createdAt), last: true),
      ],
    );
  }

  Widget _timelineRow(String title, String subtitle, {bool last = false}) {
    final colors = context.colors;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 12,
                height: 12,
                margin: const EdgeInsets.only(top: 3),
                decoration: const BoxDecoration(
                  color: AppColors.primary,
                  shape: BoxShape.circle,
                ),
              ),
              if (!last)
                Expanded(
                  child: SizedBox(
                    width: 1,
                    child: ColoredBox(color: colors.border),
                  ),
                ),
            ],
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── small shared pieces ──────────────────────────────────────────────────
  /// `55:492` / `65:1157` — r12 on `bg/surface` inside a 1px `border/subtle`,
  /// with NO shadow. The legacy card carried `AppShadow.sm` in light mode; the
  /// frames draw a border on both bands and no elevation on either (`D-391`).
  Widget _card(List<Widget> rows) =>
      AnvRecordCard(rows: rows, compact: _mobileBand);

  bool get _mobileBand =>
      anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

  /// `55:489` pads 28/20/28/24 at gap 16, `63:2849` pads 20/20/20/24 at gap 16
  /// and `65:1149` pads 16/14 at gap 12 — one gutter per band, shared by every
  /// card in the tab.
  EdgeInsets get _bodyPadding {
    final String band = anvBandFor(MediaQuery.sizeOf(context).width).name;
    final double x = switch (band) {
      'mobile' => AnvComponentGeometry.recordBodyGutterMobile,
      'tablet' => AnvComponentGeometry.recordBodyGutterTablet,
      _ => AnvComponentGeometry.recordBodyGutterDesktop,
    };
    return band == 'mobile'
        ? EdgeInsets.fromLTRB(
            x,
            AnvComponentGeometry.recordBodyPadTopMobile,
            x,
            AnvComponentGeometry.recordBodyPadBottomMobile,
          )
        : EdgeInsets.fromLTRB(
            x,
            AnvComponentGeometry.recordBodyPadTop,
            x,
            AnvComponentGeometry.recordBodyPadBottom,
          );
  }

  /// The gap BETWEEN cards — 16 on the wide bands, 12 on mobile.
  double get _bodyGap => _mobileBand
      ? AnvComponentGeometry.recordBodyGapMobile
      : AnvComponentGeometry.recordBodyGap;

  /// `288:13799` — an 18x18 icon slot, a FIXED 110 label at `body/sm`
  /// `text/tertiary`, and a FILL value at `label/sm` `text/primary`. The legacy
  /// row sized its own icon, wrapped its label at whatever width the text
  /// wanted and used one type ramp for both halves (`D-391`).
  Widget _infoRow(IconData icon, String label, String value) =>
      AnvRecordRowLine(icon: icon, label: label, value: value);

  Widget _sectionLabel(String text) => Text(
    text,
    style: TextStyle(
      color: context.colors.textSecondary,
      fontWeight: FontWeight.w700,
      fontSize: 12.5,
      letterSpacing: 0.4,
    ),
  );

  Widget _avatar(String name) {
    return Container(
      width: 56,
      height: 56,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.primary, AppColors.secondary],
        ),
        boxShadow: AppShadow.avatarGlow,
      ),
      child: Text(
        _initials(name),
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          fontSize: context.sectionTitleSize,
        ),
      ),
    );
  }

  Widget _scoreChip(int score) {
    final colors = context.colors;
    final ink = colors.isDark
        ? Color.lerp(AppColors.secondary, Colors.white, 0.55)!
        : const Color(0xFF0E7A6E);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: AppColors.secondary.withValues(
          alpha: colors.isDark ? 0.20 : 0.14,
        ),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: AppColors.secondary.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.speed, size: 12, color: ink),
          const SizedBox(width: 4),
          Text(
            '$score',
            style: TextStyle(
              color: ink,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  // D166 — "Why this score?" breakdown under the Lead score row (explainability, not a black box).
  /// `288:13819` — 12/Semi Bold over 12/Regular on `text/tertiary`, indented
  /// 34 so it hangs under the label column. It was 11px on `text/secondary`,
  /// a size the type scale does not carry at all (`D-391`).
  Widget _scoreWhy(Customer c) {
    final reasons = c.scoreReasons.where((e) => e.value != 0).toList();
    if (reasons.isEmpty) return const SizedBox.shrink();
    return AnvRecordWhy(
      title: 'Why this score?',
      lines: [for (final e in reasons) '\u2022 ${e.key}  +${e.value}'],
    );
  }

  // ── industry custom fields (§7.23, read-only) ────────────────────────────────
  /// [SizedBox, card] for the fields that have a value — or [] (the section hides).
  List<Widget> _industryRows(Customer c) {
    final rows = <Widget>[];
    for (final d in _fieldDefs) {
      final v = c.customFields[d.key];
      if (v == null) continue;
      if (v is String && v.trim().isEmpty) continue;
      if (v is List && v.isEmpty) continue;
      rows.add(_infoRow(_customIcon(d.type), d.label, _fmtCustom(d, v)));
    }
    if (rows.isEmpty) return const [];
    return [SizedBox(height: _bodyGap), _card(rows)];
  }

  String _fmtCustom(CustomFieldDef d, Object v) =>
      LeadCustomFieldSchemaAdapter.display(d, v);

  IconData _customIcon(CustomFieldType t) {
    switch (t) {
      case CustomFieldType.currencyInr:
        return Icons.currency_rupee_rounded;
      case CustomFieldType.date:
        return Icons.event_outlined;
      case CustomFieldType.boolean:
        return Icons.check_circle_outline;
      case CustomFieldType.multiSelect:
        return Icons.checklist_rounded;
      case CustomFieldType.enumChoice:
        return Icons.list_alt_outlined;
      case CustomFieldType.number:
        return Icons.tag_rounded;
      default:
        return Icons.label_outline;
    }
  }

  String _fmtDate(DateTime? d) {
    final s = formatDate(d);
    return s.isEmpty ? '—' : s;
  }

  String _fmtDateTime(DateTime? d) {
    final s = formatDateTime(d);
    return s.isEmpty ? '—' : s;
  }

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static String _initials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'L';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }
}

/// Data returned by the add-task form dialog.
/// The time a freshly picked follow-up day starts with: 10:00 AM, or — for today, once that is
/// no longer comfortably ahead — the next full hour, so the reminder is still to come.
@visibleForTesting
TimeOfDay defaultFollowUpTime(DateTime day, DateTime now) {
  final isToday =
      day.year == now.year && day.month == now.month && day.day == now.day;
  if (!isToday || now.hour < 9) return const TimeOfDay(hour: 10, minute: 0);
  if (now.hour >= 23) return const TimeOfDay(hour: 23, minute: 59);
  return TimeOfDay(hour: now.hour + 1, minute: 0);
}

class _NewTask {
  const _NewTask({required this.title, this.type, this.dueAt});
  final String title;
  final String? type;
  final DateTime? dueAt;
}

class _AddTaskDialog extends StatefulWidget {
  const _AddTaskDialog({this.followUpFor});

  /// Set when opened from "Add follow-up": the lead's name, used to pre-fill the title.
  /// Null for the Tasks tab's plain "Add task".
  final String? followUpFor;

  @override
  State<_AddTaskDialog> createState() => _AddTaskDialogState();
}

class _AddTaskDialogState extends State<_AddTaskDialog> {
  final _title = TextEditingController();
  String _type = 'call';
  DateTime? _due; // the chosen DAY (time part unused)
  TimeOfDay?
  _time; // null until the day is chosen, then a sensible default the user can change
  bool _showError = false;

  bool get _isFollowUp => widget.followUpFor != null;

  @override
  void initState() {
    super.initState();
    final who = widget.followUpFor;
    if (who != null) {
      _title.text = who.isEmpty ? 'Follow up' : 'Follow up with $who';
    }
  }

  /// Day + time as one local instant — what the reminders are scheduled from.
  DateTime? get _dueAt {
    final d = _due;
    final t = _time;
    if (d == null || t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  Future<void> _pickTime() async {
    final picked = await showBrandTimePicker(
      context,
      initialTime: _time ?? const TimeOfDay(hour: 10, minute: 0),
      helpText: 'Follow-up time',
    );
    if (picked != null && mounted) setState(() => _time = picked);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final picked = await showBrandDatePicker(
      context,
      firstDate: now.subtract(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 365 * 2)),
      initial: _due ?? now,
      title: 'Due date',
    );
    if (picked != null) {
      setState(() {
        _due = picked;
        _time ??= defaultFollowUpTime(picked, DateTime.now());
      });
    }
  }

  void _submit() {
    // Title AND a due date — a task with no date never surfaces in Today/Overdue, so it is lost.
    if (_title.text.trim().isEmpty || _due == null) {
      setState(() => _showError = true);
      return;
    }
    Navigator.of(
      context,
    ).pop(_NewTask(title: _title.text.trim(), type: _type, dueAt: _dueAt));
  }

  @override
  Widget build(BuildContext context) {
    const types = [
      'call', 'meeting', 'whatsapp', 'email', //
      'sms', 'site_visit', 'demo', 'other',
    ];
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _isFollowUp ? 'New follow-up' : 'New task',
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontSize: context.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  AppTextField(
                    controller: _title,
                    label: 'Title *',
                    autofocus: !_isFollowUp,
                    hint: 'e.g. Call to discuss requirements',
                    errorText: _showError && _title.text.trim().isEmpty
                        ? 'Title is required'
                        : null,
                    onChanged: (_) {
                      if (_showError) setState(() => _showError = false);
                    },
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final typePicker = AppSearchableSelect<String>(
                        value: _type,
                        label: 'Type *',
                        icon: Icons.category_outlined,
                        items: [
                          for (final t in types)
                            AppSearchableItem(t, _cap(t.replaceAll('_', ' '))),
                        ],
                        onChanged: (v) => setState(() => _type = v ?? 'call'),
                      );
                      final missingDue = _showError && _due == null;
                      final dueButton = Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AppButton(
                            label: _due == null
                                ? 'Due date *'
                                : _fmtShort(_due!),
                            icon: Icons.event_outlined,
                            variant: missingDue
                                ? AppButtonVariant.danger
                                : AppButtonVariant.secondary,
                            keepLabelOnMobile: true,
                            fullWidth: true,
                            onPressed: () async {
                              await _pickDue();
                              if (mounted && _due != null && _showError) {
                                setState(() => _showError = false);
                              }
                            },
                          ),
                          if (missingDue)
                            Padding(
                              padding: const EdgeInsets.only(top: 6, left: 2),
                              child: Text(
                                'Due date is required',
                                style: const TextStyle(
                                  color: AppColors.errorInk,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      );
                      if (constraints.maxWidth < 340) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            typePicker,
                            const SizedBox(height: AppSpacing.md),
                            dueButton,
                          ],
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(child: typePicker),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(child: dueButton),
                        ],
                      );
                    },
                  ),
                  // The time of day. It appears once a day is chosen (10:00 AM to start with)
                  // because the reminders — one hour before and at the time — are set from it.
                  if (_due != null && _time != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    AppButton(
                      key: const ValueKey('task-due-time'),
                      label: 'Time: ${formatTimeOfDay12(_time)}',
                      icon: Icons.schedule_outlined,
                      variant: AppButtonVariant.secondary,
                      keepLabelOnMobile: true,
                      fullWidth: true,
                      onPressed: _pickTime,
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 2),
                      child: Text(
                        'You get a reminder 1 hour before and at this time.',
                        key: const ValueKey('task-due-reminder-note'),
                        style: TextStyle(
                          color: context.colors.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          AppButton(
            key: const ValueKey('task-dialog-submit'),
            label: _isFollowUp ? 'Add follow-up' : 'Add task',
            icon: Icons.check_rounded,
            keepLabelOnMobile: true,
            fullWidth: true,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }

  static const _m = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static String _fmtShort(DateTime d) => '${d.day} ${_m[d.month - 1]}';

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}
