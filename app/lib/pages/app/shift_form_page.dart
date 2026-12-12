import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/shift_fines.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/shift.dart';
import '../../services/shift_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/app_time_picker_field.dart';
import '../../widgets/field_label.dart';
import '../../widgets/form_section.dart';
import 'app_shell.dart';

const List<String> _dayShort = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
const List<String> _dayFull = [
  'Sunday',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
];

/// The page-level gutter block — the ONE inset this screen spends, carrying
/// `context.workforceHeaderPadding` (the shared W4/W5 workforce body contract,
/// `D-401`).
///
/// New shift draws a single section inside its `body` node, so like
/// Correction request (`correctionDetailGutterKey`) it has one keyed block and
/// no separate body block: the block's top pad is the body's top pad and its
/// bottom pad is the wave's section gap. Tests read the resolved inset through
/// this key AND measure the block's rendered rect — reading the property alone
/// would not notice an ancestor adding a second gutter.
///
/// Figma: Workforce policy › New shift — Desktop `533:4517` / DARK `533:4731`.
/// THIS SCREEN HAS NO TABLET AND NO MOBILE FRAME. The tablet row takes the
/// desktop numbers because the contract's tablet and desktop values are equal
/// across this wave (28 across / 24 down / gap 16); the mobile row — 16 across,
/// 16 down, gap 12 — is the HOUSE CONVENTION every adopted screen uses at that
/// band, not a frame measurement. It is spent anyway rather than dropped,
/// because the route renders on a phone inside the nav shell and that band has
/// to resolve to something pinned.
const Key shiftFormGutterKey = ValueKey<String>('shift-form-gutter');

/// The scroll view around that block. It must spend NOTHING of its own: an
/// inset here would stack on top of the contract's and the `.padding`
/// assertion on [shiftFormGutterKey] could not see it.
const Key shiftFormScrollKey = ValueKey<String>('shift-form-scroll');

/// The 560px form column inside the gutter block. Keyed so the max-width cap
/// and the centring that places it are both measurable: the gutter block spans
/// the full content width, so without the centring step this column would
/// stretch edge to edge on a desktop.
const Key shiftFormContentKey = ValueKey<String>('shift-form-content');

/// How the late fine is configured. The two modes are a VIEW over the same underlying
/// list of slab rows — a single fine is just one tier pinned to (half-day − 1).
enum _FineMode { single, tiered }

/// One editable fine tier (an `upto_min` ceiling + a money amount), each owning its own
/// controllers + a key (for scroll-to-error). Disposed when removed / on form dispose.
class _SlabRow {
  _SlabRow({String upto = '', String fine = ''})
    : upto = TextEditingController(text: upto),
      fine = TextEditingController(text: fine),
      key = GlobalKey();
  final TextEditingController upto;
  final TextEditingController fine;
  final GlobalKey key;
  void dispose() {
    upto.dispose();
    fine.dispose();
  }
}

/// Create / edit a shift (apptask Day-29 T3, §7.13 tiered-fines redesign). Two modes:
///   • CREATE — `ShiftFormPage()`         → `POST /v1/shifts`
///   • EDIT   — `ShiftFormPage(initial:)` → `PATCH /v1/shifts/:id`
class ShiftFormPage extends StatefulWidget {
  const ShiftFormPage({super.key, this.initial, this.inSheet = false});

  final Shift? initial;
  final bool inSheet;

  bool get isEdit => initial != null;

  @override
  State<ShiftFormPage> createState() => _ShiftFormPageState();
}

class _ShiftFormPageState extends State<ShiftFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _break = TextEditingController(text: '60');
  final _grace = TextEditingController(text: '15');
  final _halfDay = TextEditingController(text: '60');
  final _absent = TextEditingController(text: '240');
  final List<_SlabRow> _slabs = [_SlabRow()];
  _FineMode _mode = _FineMode.single;

  String _startTime = '09:00';
  String _endTime = '18:00';
  final Set<int> _offs = {0};
  bool _isActive = true;
  Shift? _original;
  bool _submitting = false;
  bool _isDirty = false;
  bool _didInit = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    if (widget.initial != null) {
      _prefill(widget.initial!);
    } else {
      _syncGeneratedName();
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _break, _grace, _halfDay, _absent]) {
      c.dispose();
    }
    for (final s in _slabs) {
      s.dispose();
    }
    super.dispose();
  }

  void _prefill(Shift s) {
    _original = s;
    _startTime = s.startTime.isNotEmpty ? s.startTime : '09:00';
    _endTime = s.endTime.isNotEmpty ? s.endTime : '18:00';
    _syncGeneratedName();
    _break.text = '${s.breakMinutes}';
    _grace.text = '${s.lateGraceMin}';
    _halfDay.text = '${s.halfDayAfterLateMin}';
    _absent.text = '${s.absentAfterLateMin}';
    for (final r in _slabs) {
      r.dispose();
    }
    _slabs.clear();
    if (s.lateFineSlabs.isEmpty) {
      _slabs.add(_SlabRow()); // no-fine shift → single mode, blank amount
      _mode = _FineMode.single;
    } else {
      for (final fs in s.lateFineSlabs) {
        _slabs.add(_SlabRow(upto: '${fs.uptoMin}', fine: fs.fine));
      }
      _mode = s.lateFineSlabs.length <= 1 ? _FineMode.single : _FineMode.tiered;
    }
    _offs
      ..clear()
      ..addAll(s.weeklyOffDays);
    _isActive = s.isActive;
    if (mounted) setState(() {});
  }

  String get _generatedShiftName =>
      '${_formatShiftNameTime(_startTime)} To ${_formatShiftNameTime(_endTime)}';

  static String _formatShiftNameTime(String value) {
    final p = value.split(':');
    final h = p.isNotEmpty ? int.tryParse(p[0]) : null;
    final m = p.length > 1 ? int.tryParse(p[1]) : null;
    final hour = (h ?? 0).clamp(0, 23);
    final minute = (m ?? 0).clamp(0, 59);
    final h12 = hour % 12 == 0 ? 12 : hour % 12;
    final suffix = hour < 12 ? 'AM' : 'PM';
    return '${h12.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')} $suffix';
  }

  void _syncGeneratedName() {
    final next = _generatedShiftName;
    if (_name.text != next) _name.text = next;
  }

  TimeOfDay _parseTime(String s) {
    final p = s.split(':');
    final h = p.isNotEmpty ? int.tryParse(p[0]) : null;
    final m = p.length > 1 ? int.tryParse(p[1]) : null;
    return TimeOfDay(hour: h ?? 9, minute: m ?? 0);
  }

  void _applyPickedTime(bool isStart, TimeOfDay? picked) {
    if (picked == null) return;
    final t =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() {
      _isDirty = true; // time pickers aren't FormFields → mark dirty explicitly
      if (isStart) {
        _startTime = t;
      } else {
        _endTime = t;
      }
      _syncGeneratedName();
    });
  }

  int _intField(TextEditingController c, int dflt) =>
      int.tryParse(c.text.trim()) ?? dflt;

  // ── The fine ladder: parse + validate ─────────────────────────────────────────
  /// Build the effective slab list from the live fields, or null if any tier is
  /// unparseable. In single mode a BLANK amount means "no fine" (empty list); a filled
  /// amount becomes one tier pinned to (half-day − 1).
  List<FineSlab>? _buildSlabs(int? half) {
    if (_mode == _FineMode.single) {
      final raw = _slabs.first.fine.text.trim();
      if (raw.isEmpty) return const []; // no-fine policy
      final f = canonicalMoney(raw);
      if (f == null || half == null) return null;
      return [FineSlab(uptoMin: half - kHalfDayGap, fine: f)];
    }
    final out = <FineSlab>[];
    for (final r in _slabs) {
      final u = int.tryParse(r.upto.text.trim());
      final f = canonicalMoney(r.fine.text);
      if (u == null || f == null) return null;
      out.add(FineSlab(uptoMin: u, fine: f));
    }
    return out;
  }

  /// AUTHORITATIVE client gate (R20/R21): returns the FIRST blocking reason or null. Reads
  /// every threshold with NO silent default — a blank grace/half-day/absent is an error,
  /// so the value validated is exactly the value sent (they can never desync).
  String? _ladderError() {
    final grace = int.tryParse(_grace.text.trim());
    final half = int.tryParse(_halfDay.text.trim());
    final absent = int.tryParse(_absent.text.trim());
    if (grace == null) return 'Enter the grace minutes.';
    if (grace < 0 || grace > 240) return 'Grace must be 0–240 minutes.';
    if (half == null) return 'Enter the half-day minutes.';
    if (half < 1 || half > 1440) return 'Half-day must be 1–1440 minutes.';
    if (absent == null) return 'Enter the absent minutes.';
    if (absent < 1 || absent > 1440) return 'Absent must be 1–1440 minutes.';
    final slabs = _buildSlabs(half);
    if (slabs == null) {
      return _mode == _FineMode.single
          ? 'Enter a valid fine amount (e.g. 29.00).'
          : 'Enter valid minutes and an amount for every tier.';
    }
    return validateLadder(
      grace: grace,
      half: half,
      absent: absent,
      slabs: slabs,
    );
  }

  // ── Mode + tier mutations ──────────────────────────────────────────────────────
  void _switchMode(_FineMode m) {
    if (m == _mode) return;
    if (m == _FineMode.tiered) {
      final half = int.tryParse(_halfDay.text.trim());
      if (_slabs.isNotEmpty &&
          _slabs.first.upto.text.trim().isEmpty &&
          half != null) {
        _slabs.first.upto.text =
            '${half - kHalfDayGap}'; // single fine → first/last tier
      }
      setState(() {
        _isDirty = true;
        _mode = m;
      });
    } else if (_slabs.length > 1) {
      _confirmCollapseToSingle();
    } else {
      setState(() {
        _isDirty = true;
        _mode = m;
      });
    }
  }

  Future<void> _confirmCollapseToSingle() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        title: const Text('Switch to a single fine?'),
        content: const Text(
          'Only the first tier is kept — the other tiers will be removed.',
        ),
        actions: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.tertiary,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          AppButton(
            label: 'Keep first tier',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _isDirty = true;
      for (var i = _slabs.length - 1; i >= 1; i--) {
        _slabs[i].dispose();
        _slabs.removeAt(i);
      }
      _mode = _FineMode.single;
    });
  }

  void _addTier() {
    final half = int.tryParse(_halfDay.text.trim());
    final lastUpto = _slabs.isNotEmpty
        ? (int.tryParse(_slabs.last.upto.text.trim()) ?? 0)
        : 0;
    var next = lastUpto + 15;
    if (half != null && next > half - kHalfDayGap) next = half - kHalfDayGap;
    final lastFine = _slabs.isNotEmpty ? _slabs.last.fine.text : '';
    setState(() {
      _isDirty = true;
      _slabs.add(
        _SlabRow(upto: next > lastUpto ? '$next' : '', fine: lastFine),
      );
    });
  }

  void _removeTier(int i) {
    if (_slabs.length <= 1) return;
    setState(() {
      _isDirty = true;
      _slabs[i].dispose();
      _slabs.removeAt(i);
    });
  }

  // ── Submit ─────────────────────────────────────────────────────────────────────
  Future<void> _submit() async {
    if (_submitting) return;
    final err = _ladderError();
    if (err != null) {
      AppSnack.warning(context, err);
      return;
    }
    _syncGeneratedName();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_startTime == _endTime) {
      AppSnack.warning(context, 'Start and end time must differ.');
      return;
    }
    final shiftName = _generatedShiftName;
    final grace = int.tryParse(_grace.text.trim())!;
    final half = int.tryParse(_halfDay.text.trim())!;
    final absent = int.tryParse(_absent.text.trim())!;
    final slabs = _buildSlabs(half)!;
    final api = context.read<ShiftApi>();
    setState(() => _submitting = true);
    final breakM = _intField(_break, 60);
    final offs = _offs.toList()..sort();
    try {
      if (widget.isEdit) {
        final s = await context.runLoading(
          () => api.update(
            _original!.id,
            name: shiftName,
            startTime: _startTime,
            endTime: _endTime,
            breakMinutes: breakM,
            lateGraceMin: grace,
            lateFineSlabs: slabs,
            halfDayAfterLateMin: half,
            absentAfterLateMin: absent,
            weeklyOffDays: offs,
            isActive: _isActive,
          ),
        );
        if (!mounted) return;
        AppSnack.success(
          context,
          'Saved changes to “${s.name}”.',
          title: 'Updated',
        );
        _close();
      } else {
        final s = await context.runLoading(
          () => api.create(
            name: shiftName,
            startTime: _startTime,
            endTime: _endTime,
            breakMinutes: breakM,
            lateGraceMin: grace,
            lateFineSlabs: slabs,
            halfDayAfterLateMin: half,
            absentAfterLateMin: absent,
            weeklyOffDays: offs,
          ),
        );
        if (!mounted) return;
        AppSnack.success(
          context,
          'Shift “${s.name}” has been created.',
          title: 'Shift added',
        );
        _close();
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, _formError(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, 'Could not save the shift. Please try again.');
    }
  }

  void _close() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go('/app/shifts');
    }
  }

  String _formError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'duplicate_name':
        return 'A shift with this name already exists.';
      case 'not_found':
        return 'This shift no longer exists.';
      case 'shift_has_users':
        final n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        return 'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another shift before deactivating.';
      case 'forbidden':
        return 'You don\'t have permission to manage shifts.';
      case 'invalid_body':
        // Surface the server's precise ladder reason when present (it names the field/tier).
        final d = data is Map ? data['details'] : null;
        final msg = d is Map ? d['message']?.toString() : null;
        return msg ?? 'Please check the fine rules — some values look invalid.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save the shift. Please try again.';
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
      context.go('/app/shifts');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.isEdit;
    final ladderError = _ladderError();
    final canSave = ladderError == null && !_submitting;
    final body = Center(
      child: SingleChildScrollView(
        key: shiftFormScrollKey,
        // The page-level inset lives on the keyed block below, NOT here. The
        // scroll view spends nothing of its own so the block's declared
        // padding is the whole truth about the inset the user sees.
        child: Padding(
          key: shiftFormGutterKey,
          padding: context.workforceHeaderPadding,
          // This Center is load-bearing, not decoration. The block above
          // spans the full content width, and a ConstrainedBox under tight
          // constraints is ignored — without this the 560 column would
          // stretch edge to edge on every desktop. It also keeps the column
          // at exactly the x it has always had, because the inset is
          // symmetric.
          child: Center(
            child: ConstrainedBox(
              key: shiftFormContentKey,
              constraints: const BoxConstraints(maxWidth: 560),
              child: Form(
                key: _formKey,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                onChanged: () {
                  if (!_isDirty) setState(() => _isDirty = true);
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _timingsSection(isEdit),
                    const SizedBox(height: AppSpacing.lg),
                    _rulesSection(ladderError),
                    const SizedBox(height: AppSpacing.xl),
                    AppButton(
                      label: _submitting
                          ? 'Saving…'
                          : (isEdit ? 'Save changes' : 'Create shift'),
                      icon: isEdit ? Icons.save_outlined : Icons.check_rounded,
                      fullWidth: true,
                      loading: _submitting,
                      onPressed: canSave ? _submit : null,
                    ),
                    if (ladderError != null) ...[
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        ladderError,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.errorInk,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _attemptClose();
      },
      // In a side-sheet the form keeps its own compact close-X chrome; as a full route it
      // adopts the shared app shell (sidebar + topbar + standard backdrop).
      child: widget.inSheet
          ? AppSideSheetScaffold(
              title: isEdit ? 'Edit shift' : 'Add shift',
              onClose: _attemptClose,
              body: body,
            )
          : AppShell(
              activeNav: 'shifts',
              title: isEdit ? 'Edit shift' : 'Add shift',
              showBack: true,
              child: body,
            ),
    );
  }

  Widget _timingsSection(bool isEdit) {
    final overnight = _endTime.compareTo(_startTime) < 0;
    return FormSection(
      title: 'Shift & timings',
      icon: Icons.schedule_outlined,
      children: [
        AppTextField(
          controller: _name,
          label: 'Shift name',
          helper: 'Generated from start and end time.',
          icon: Icons.badge_outlined,
          readOnly: true,
          validator: (v) {
            final s = (v ?? '').trim();
            if (s.isEmpty) return 'Pick start and end time.';
            return null;
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const FieldLabel('Start time'),
                  const SizedBox(height: AppSpacing.xs),
                  AppTimePickerField(
                    value: _parseTime(_startTime),
                    helpText: 'Start time',
                    allowClear: false,
                    onChanged: (picked) => _applyPickedTime(true, picked),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const FieldLabel('End time'),
                  const SizedBox(height: AppSpacing.xs),
                  AppTimePickerField(
                    value: _parseTime(_endTime),
                    helpText: 'End time',
                    allowClear: false,
                    onChanged: (picked) => _applyPickedTime(false, picked),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (overnight)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              'Overnight shift — ends the next day.',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ),
        const SizedBox(height: AppSpacing.lg),
        _weeklyOffs(),
        if (isEdit) ...[
          const SizedBox(height: AppSpacing.md),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _isActive,
              activeThumbColor: AppColors.primary,
              title: Text(
                'Active',
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 14.5,
                ),
              ),
              subtitle: Text(
                _isActive
                    ? 'This shift is in use.'
                    : 'Hidden from the active list (you can re-activate anytime).',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
              onChanged: (v) => setState(() {
                _isDirty =
                    true; // the Active toggle isn't a FormField → mark dirty
                _isActive = v;
              }),
            ),
          ),
        ],
      ],
    );
  }

  Widget _rulesSection(String? ladderError) {
    return FormSection(
      title: 'Attendance rules',
      icon: Icons.rule_outlined,
      children: [
        Row(
          children: [
            Expanded(child: _numField(_break, 'Break (min)', '60', max: 720)),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: _thresholdField(
                _grace,
                'Late grace (min)',
                '15',
                min: 0,
                max: 240,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Late fine',
          style: TextStyle(
            color: context.colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        _modeToggle(),
        const SizedBox(height: AppSpacing.md),
        _graceRecap(),
        const SizedBox(height: AppSpacing.md),
        _slabEditor(),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: [
            Expanded(
              child: _thresholdField(
                _halfDay,
                'Half-day after late (min)',
                '60',
                min: 1,
                max: 1440,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: _thresholdField(
                _absent,
                'Absent after late (min)',
                '240',
                min: 1,
                max: 1440,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        _previewStrip(ladderError),
      ],
    );
  }

  Widget _modeToggle() {
    return Align(
      alignment: Alignment.centerLeft,
      child: SegmentedButton<_FineMode>(
        segments: const [
          ButtonSegment(
            value: _FineMode.single,
            label: Text('Single fine'),
            icon: Icon(Icons.payments_outlined, size: 16),
          ),
          ButtonSegment(
            value: _FineMode.tiered,
            label: Text('Tiered'),
            icon: Icon(Icons.stairs_outlined, size: 16),
          ),
        ],
        selected: {_mode},
        showSelectedIcon: false,
        style: ButtonStyle(
          visualDensity: VisualDensity.compact,
          textStyle: WidgetStatePropertyAll(
            const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
        onSelectionChanged: (sel) => _switchMode(sel.first),
      ),
    );
  }

  Widget _graceRecap() {
    final grace = int.tryParse(_grace.text.trim());
    final txt = grace == null
        ? 'Set a grace period above.'
        : '0–$grace min late: no fine (grace).';
    return _infoChip(Icons.verified_outlined, txt);
  }

  Widget _infoChip(IconData icon, String text) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: colors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _slabEditor() {
    if (_mode == _FineMode.single) {
      return AppTextField(
        controller: _slabs.first.fine,
        label: 'Flat late fine (₹)',
        hint: 'e.g. 50.00',
        helper:
            'Charged for any lateness past grace, up to half-day. Leave blank for no fine.',
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [
          MoneyInputFormatter(),
          LengthLimitingTextInputFormatter(11),
        ],
        onChanged: (_) => setState(() {}),
        validator: (v) {
          final raw = (v ?? '').trim();
          if (raw.isEmpty) return null; // blank = no fine
          final f = canonicalMoney(raw);
          if (f == null) return 'Enter a valid amount (e.g. 29.00)';
          if ((double.tryParse(f) ?? -1) > kMaxFine) return 'Fine is too large';
          return null;
        },
      );
    }
    return AnimatedSize(
      duration: AppDuration.hover,
      curve: AppCurve.standard,
      alignment: Alignment.topCenter,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < _slabs.length; i++) _slabRow(i),
          _addTierButton(),
        ],
      ),
    );
  }

  Widget _slabRow(int i) {
    final colors = context.colors;
    final row = _slabs[i];
    final prevBound = i == 0
        ? (int.tryParse(_grace.text.trim()) ?? 0)
        : (int.tryParse(_slabs[i - 1].upto.text.trim()) ?? 0);
    final fromMin = prevBound + 1;
    final half = int.tryParse(_halfDay.text.trim());
    final isLast = i == _slabs.length - 1;
    return Padding(
      key: row.key,
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppChip(
                  label: 'Tier ${i + 1}',
                  variant: AppChipVariant.info,
                  dense: true,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'from $fromMin min',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                if (_slabs.length > 1)
                  IconButton(
                    tooltip: 'Remove tier',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    icon: const Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: AppColors.error,
                    ),
                    onPressed: () => _removeTier(i),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: AppTextField(
                    controller: row.upto,
                    label: 'Up to (min)',
                    hint: '${prevBound + 15}',
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(4),
                    ],
                    onChanged: (_) => setState(() {}),
                    validator: (v) {
                      final u = int.tryParse((v ?? '').trim());
                      if (u == null) return 'End minute';
                      if (u < 1 || u > 1440) return '1–1440';
                      if (u <= prevBound) return 'Must be > $prevBound';
                      if (half != null && isLast && u != half - kHalfDayGap) {
                        return 'End at ${half - kHalfDayGap}';
                      }
                      if (half != null && u >= half) return 'Below half-day';
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: AppTextField(
                    controller: row.fine,
                    label: 'Fine (₹)',
                    hint: 'e.g. 29.00',
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      MoneyInputFormatter(),
                      LengthLimitingTextInputFormatter(11),
                    ],
                    onChanged: (_) => setState(() {}),
                    validator: (v) {
                      final raw = (v ?? '').trim();
                      if (raw.isEmpty) return 'Enter a fine';
                      final f = canonicalMoney(raw);
                      if (f == null) return 'e.g. 29.00';
                      if ((double.tryParse(f) ?? -1) > kMaxFine) {
                        return 'Too large';
                      }
                      if (i >= 1 && (double.tryParse(f) ?? -1) == 0) {
                        return 'Free tier only first';
                      }
                      return null;
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _addTierButton() {
    final half = int.tryParse(_halfDay.text.trim());
    final lastUpto = _slabs.isNotEmpty
        ? int.tryParse(_slabs.last.upto.text.trim())
        : null;
    final noRoom =
        half != null && lastUpto != null && lastUpto >= half - kHalfDayGap;
    final disabled = _slabs.length >= kMaxSlabs || noRoom;
    return Align(
      alignment: Alignment.centerLeft,
      child: Tooltip(
        message: _slabs.length >= kMaxSlabs
            ? 'Up to $kMaxSlabs tiers'
            : (noRoom ? 'No room before half-day' : 'Add another fine tier'),
        child: AppButton(
          label: 'Add tier',
          icon: Icons.add_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: disabled ? null : _addTier,
        ),
      ),
    );
  }

  /// Read-only escalation preview, derived from the SAME live values the engine uses
  /// (classifyLate). What the owner sees fined IS the minute the engine charges.
  Widget _previewStrip(String? ladderError) {
    final grace = int.tryParse(_grace.text.trim());
    final half = int.tryParse(_halfDay.text.trim());
    final absent = int.tryParse(_absent.text.trim());
    final slabs = _buildSlabs(half);
    final lines = <Widget>[];
    if (ladderError != null ||
        grace == null ||
        half == null ||
        absent == null ||
        slabs == null) {
      lines.add(
        Text(
          'Fix the rules above to preview.',
          style: TextStyle(color: context.colors.textSecondary, fontSize: 12.5),
        ),
      );
    } else {
      lines.add(_previewLine('0–$grace min', 'No fine (grace)'));
      var prev = grace;
      for (final s in slabs) {
        lines.add(_previewLine('${prev + 1}–${s.uptoMin} min', '₹${s.fine}'));
        prev = s.uptoMin;
      }
      final halfTop = absent - 1;
      lines.add(
        _previewLine(
          half == halfTop ? '$half min' : '$half–$halfTop min',
          'Half day',
        ),
      );
      lines.add(_previewLine('$absent+ min', 'Absent'));
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.visibility_outlined,
                size: 15,
                color: context.colors.textSecondary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'Fine preview',
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          ...lines,
        ],
      ),
    );
  }

  Widget _previewLine(String range, String outcome) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 116,
            child: Text(
              range,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ),
          Expanded(
            child: Text(
              outcome,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// An integer field that may be left blank → a default applies on submit. Use ONLY for an
  /// independent field (break) that no ladder rule depends on (see _thresholdField for the rest).
  Widget _numField(
    TextEditingController c,
    String label,
    String hint, {
    bool decimal = false,
    required num max,
  }) {
    return AppTextField(
      controller: c,
      label: label,
      hint: hint,
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      inputFormatters: [
        FilteringTextInputFormatter.allow(
          RegExp(decimal ? r'[0-9.]' : r'[0-9]'),
        ),
        LengthLimitingTextInputFormatter(decimal ? 9 : 5),
      ],
      validator: (v) {
        final s = (v ?? '').trim();
        if (s.isEmpty) return null; // blank → the default applies on submit
        final n = decimal ? double.tryParse(s) : int.tryParse(s)?.toDouble();
        if (n == null) return 'Enter a valid number';
        if (n < 0 || n > max) {
          return 'Must be 0–${max % 1 == 0 ? max.toInt() : max}';
        }
        return null;
      },
    );
  }

  /// A REQUIRED integer threshold (grace / half-day / absent). A blank is an ERROR — never a
  /// silent default — because the fine ladder's correctness depends on these values (R21).
  Widget _thresholdField(
    TextEditingController c,
    String label,
    String hint, {
    required int min,
    required int max,
  }) {
    return AppTextField(
      controller: c,
      label: label,
      hint: hint,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(4),
      ],
      onChanged: (_) => setState(() {}),
      validator: (v) {
        final s = (v ?? '').trim();
        if (s.isEmpty) return 'Enter a value';
        final n = int.tryParse(s);
        if (n == null) return 'Whole number';
        if (n < min || n > max) return 'Must be $min–$max';
        return null;
      },
    );
  }

  Widget _weeklyOffs() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.event_busy_outlined,
              size: 18,
              color: context.colors.fieldIconIdle,
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              'Weekly offs',
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (int d = 0; d < 7; d++)
              _DayChip(
                label: _dayShort[d],
                tooltip: _dayFull[d],
                selected: _offs.contains(d),
                onTap: () => setState(() {
                  _isDirty =
                      true; // off-day chips aren't FormFields → mark dirty
                  if (!_offs.remove(d)) _offs.add(d);
                }),
              ),
          ],
        ),
      ],
    );
  }
}

/// A toggleable day pill for the weekly-offs editor (matches the settings page).
class _DayChip extends StatelessWidget {
  const _DayChip({
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final selectedSurface = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.12);
    final selectedBorder = clayEnabled
        ? clay.semanticBorder(AppColors.primary)
        : AppColors.primary;
    final selectedInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: selectedSurface)
        : AppColors.primary;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            width: 44,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? selectedSurface : colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: selected ? selectedBorder : colors.border,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? selectedInk : colors.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
