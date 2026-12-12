import 'dart:convert';
import 'dart:typed_data';

import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/snackbars.dart';
import '../../services/user_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/anv_chip.dart';
import '../../widgets/anv_state_block.dart';
import 'app_shell.dart';

/// Bulk employee onboarding from a CSV (apptask Day-49 T3). Pick a CSV → the
/// server resolves branch/dept/designation/shift by NAME, dedups, seat-caps, and
/// creates each employee UNVERIFIED — then returns a per-row error list + the
/// set-password links to share (NO email is sent). Admin / super_admin only.
///
/// ## Rebuilt from the approved W2 frames (`D-367`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, family *Team › Employees › Import*, all
/// five drawn bands: `119:2140` Desktop 1280 · `121:2566` its dark twin ·
/// `123:2453` Mobile 390 · `123:2528` its dark twin · `121:2197` Tablet 834.
/// This is the first W2 screen built from the contract, and the first screen in
/// the programme to consume [AnvChip].
///
/// It does **not** use [AnvStateBlock], and that is a finding rather than an
/// omission: the frames draw none. The route issues no GET on mount — its only
/// call is the `POST` the person triggers by picking a file — so it has no
/// loading, skeleton, empty or not-found state to show. Its one failure surface
/// is a whole-file rejection, which the frames draw as a static banner. The
/// component that homes eleven states has nothing to home here.
///
/// **Nothing about the import itself changed.** The call, the nine error
/// branches, the 422 `no_valid_rows` special case, both downloads, the CSV
/// quoting, the filenames and the two navigations are byte-identical to what
/// shipped before; only the presentation is rebuilt.
///
/// ### Two declared divergences, both written on the frames themselves
///
/// 1. **The content column.** The shipped route centred a 640-wide column. The
///    frame carries a note — *"Declared layout change … This rebuild draws the
///    page across the full content column instead"* — so the 640 cap is gone and
///    the page uses [AnvContentCap], which stops growth at the band's own
///    `contentMax` (1440 on desktop, uncapped below).
/// 2. **The button icons.** The frame carries a second note: *"Icons are not
///    drawn — the Button component (6:35) carries no icon slot"*, and then names
///    all four glyphs. They are drawn here as the note specifies.
///
/// ### Three things that change by band, measured rather than assumed
///
/// | | mobile | tablet | desktop |
/// |---|---|---|---|
/// | page padding | 12/16/16/16 | 20/24/24/24 | 20/24/24/24 |
/// | card padding | 16 | 16 | 24 |
/// | rules between the column rows | **6 dividers** | none | none |
/// | result card | flat | flat | grouped, with a status chip and a rule |
/// | error banner | icon + one line | icon + one line | icon + title + line |
class EmployeeImportPage extends StatefulWidget {
  const EmployeeImportPage({super.key});

  @override
  State<EmployeeImportPage> createState() => _EmployeeImportPageState();
}

/// One row of the "Columns the importer reads" table: the column name and the
/// rule that governs it. Read verbatim off the frames.
class _ColumnRule {
  const _ColumnRule(this.name, this.rule);
  final String name;
  final String rule;
}

const List<_ColumnRule> _columnRules = <_ColumnRule>[
  _ColumnRule('Employee code', 'optional — must be unique'),
  _ColumnRule('Name', 'required'),
  _ColumnRule('Email', 'required — no email is sent'),
  _ColumnRule('Mobile', 'required'),
  _ColumnRule('Role', 'optional — admin / manager / user'),
  _ColumnRule('Branch', 'must already exist'),
  _ColumnRule('Department · Designation · Shift', 'must already exist'),
];

class _EmployeeImportPageState extends State<EmployeeImportPage> {
  bool _busy = false;
  String? _fileName;
  String? _error;
  EmployeeImportResult? _result;

  Future<void> _pickAndImport() async {
    const group = XTypeGroup(
      label: 'CSV',
      extensions: ['csv'],
      mimeTypes: ['text/csv'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) return;
    setState(() {
      _busy = true;
      _fileName = file.name;
      _error = null;
      _result = null;
    });
    // Capture both before the awaits (no ctx-across-async-gap).
    final api = context.read<UserApi>();
    final loader = context.read<LoadingController>();
    try {
      final csv = await file.readAsString();
      // Branded blocking loader for the awaited import (a big CSV can take seconds);
      // _busy still drives the button's own "Importing…" state + re-tap guard.
      final res = await loader.run(() => api.importEmployees(csv));
      if (!mounted) return;
      setState(() {
        _result = res;
        _busy = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      // 422 `no_valid_rows` still carries the per-row errors → render them as a result.
      final data = e.response?.data;
      if (e.response?.statusCode == 422 &&
          data is Map &&
          data['error'] == 'no_valid_rows') {
        setState(() {
          _result = EmployeeImportResult.fromJson(
            Map<String, dynamic>.from(data),
          );
          _busy = false;
        });
        return;
      }
      setState(() {
        _busy = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not read or import that file. Please try again.';
      });
    }
  }

  /// The eight strings the frame's annotation enumerates, in its order. The
  /// server-code switch runs BEFORE the transport check on purpose: reversing
  /// them would report a 402 plan-limit as a connectivity problem.
  String _errMsg(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'empty_csv':
        return 'That file has no data rows.';
      case 'too_many_rows':
        final m = data is Map ? data['max'] : null;
        return 'Too many rows${m != null ? ' (max $m)' : ''} — split the file and try again.';
      case 'unparseable_csv':
        return 'Could not read that as a CSV file.';
      case 'plan_limit_reached':
        final l = data is Map ? (data['limit'] as num?)?.toInt() : null;
        return 'This import would exceed your plan\'s limit${l != null ? ' of $l users' : ''}. '
            'Upgrade in Billing to add more.';
      case 'forbidden':
        return 'You don\'t have permission to import employees.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not import. Please try again.';
  }

  // A starter CSV (header + one example row) so admins don't hand-build the format —
  // the #1 cause of failed imports. Names here are illustrative; the server resolves
  // Branch/Department/Designation/Shift by NAME against what already exists.
  Future<void> _downloadTemplate() async {
    const csv =
        'Name,Email,Mobile,Emp code,Role,Branch,Department,Designation,Shift\n'
        'Asha Rao,asha@example.com,9876543210,EMP001,user,Head Office,Sales,Executive,General\n';
    try {
      await saveBytes(
        name: 'employee-import-template',
        bytes: Uint8List.fromList(utf8.encode(csv)),
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Template downloaded.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not download the template.');
    }
  }

  Future<void> _downloadLinks() async {
    final r = _result;
    if (r == null || r.links.isEmpty) return;
    // RFC-4180: every field quoted, embedded quotes doubled. A name containing a
    // comma corrupts the file without this.
    String esc(String s) => '"${s.replaceAll('"', '""')}"';
    final sb = StringBuffer()..writeln('Name,Email,Set-password link');
    for (final l in r.links) {
      sb.writeln('${esc(l.name)},${esc(l.email)},${esc(l.link)}');
    }
    try {
      await saveBytes(
        name: 'employee-setup-links',
        bytes: Uint8List.fromList(utf8.encode(sb.toString())),
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) {
        AppSnack.success(
          context,
          'Downloaded ${r.links.length} set-password links.',
        );
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download. Please try again.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'users',
      // Only opened from the Users registry "Import" widget — Back pops to
      // that exact origin; a cold deep link falls back there (§4.7).
      showBack: true,
      backFallback: '/app/users',
      // AnvTheme wraps the CONTENT, never `AppShell` — the shell is shared by
      // every authenticated route and no sign-off covers it (the settings_page
      // precedent, D-037).
      child: AnvTheme(child: Builder(builder: _buildBody)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final AnvBand band = anvBandFor(MediaQuery.sizeOf(context).width);
    final bool compact = band.name == 'mobile';
    final bool desktop = band.name == 'desktop';

    return SingleChildScrollView(
      // Page padding: 12/16/16/16 on mobile, 20/24/24/24 on tablet and desktop.
      padding: compact
          ? const EdgeInsets.fromLTRB(
              AnvSpace.s200,
              AnvSpace.s150,
              AnvSpace.s200,
              AnvSpace.s200,
            )
          : const EdgeInsets.fromLTRB(
              AnvSpace.s300,
              AnvSpace.s250,
              AnvSpace.s300,
              AnvSpace.s300,
            ),
      child: AnvContentCap(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _title(c, compact),
            const SizedBox(height: AnvSpace.s150),
            _standingNotice(c, desktop),
            const SizedBox(height: AnvSpace.s150),
            _uploadCard(c, compact, desktop),
            const SizedBox(height: AnvSpace.s150),
            _actions(),
            if (_fileName != null && _error == null) ...<Widget>[
              const SizedBox(height: AnvSpace.s100),
              Text(
                'File: $_fileName',
                style: AnvType.caption.copyWith(color: c.textSecondary),
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: AnvSpace.s150),
              _errorBanner(c, desktop, _error!),
            ],
            if (_result != null) ...<Widget>[
              const SizedBox(height: AnvSpace.s150),
              _resultCard(c, compact, desktop, _result!),
            ],
          ],
        ),
      ),
    );
  }

  /// Desktop and tablet draw the title in the page at 24/32; mobile draws it at
  /// 16/24. The frame sets the desktop weight Bold where `heading/lg` in the
  /// type contract is Semi Bold — a one-step divergence recorded in `D-367`
  /// rather than silently resolved either way.
  Widget _title(AnvColors c, bool compact) => Text(
    'Import employees',
    style: compact
        ? AnvType.headingSm.copyWith(color: c.textPrimary)
        : AnvType.headingLg.copyWith(
            color: c.textPrimary,
            fontWeight: FontWeight.w700,
          ),
  );

  /// The standing warning. It is NOT an [AnvNotice]: the frames draw a bespoke
  /// banner here — padding 24/16 against the component's 12/14, radius 12
  /// against 10, and no indicator dot — so the component would have been the
  /// wrong shape. Recorded in `D-367`.
  Widget _standingNotice(AnvColors c, bool desktop) => _Card(
    bg: c.statusWarningBg,
    border: c.statusWarningBorder,
    pad: desktop ? AnvSpace.s300 : AnvSpace.s200,
    gap: AnvSpace.s75,
    children: <Widget>[
      Text(
        'An import only adds people — it never updates anyone who already exists.',
        style: AnvType.labelMd.copyWith(
          color: c.statusWarningFg,
          fontWeight: FontWeight.w600,
        ),
      ),
      Text(
        'A row whose email, mobile or employee code already exists is skipped '
        'with a reason — nobody is overwritten. Every other valid row creates '
        'the person unverified and gives you a set-password link, valid 24 '
        'hours, to share. The import emails no one.',
        style: AnvType.bodySm.copyWith(color: c.statusWarningFg),
      ),
    ],
  );

  Widget _uploadCard(AnvColors c, bool compact, bool desktop) => _Card(
    // Keyed so a test can address this card's own padding unambiguously: a
    // `find.ancestor(... Padding)` walk picks up whichever Padding happens to be
    // nearest, which is how the first version of that assertion read 14 where
    // the card is 16.
    key: const ValueKey<String>('import-upload-card'),
    bg: c.bgSurface,
    border: c.borderSubtle,
    pad: desktop ? AnvSpace.s300 : AnvSpace.s200,
    gap: AnvSpace.s150,
    children: <Widget>[
      Text(
        'Choose a CSV',
        style: AnvType.labelMd.copyWith(
          color: c.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
      // The sunken hint block. Its border is load-bearing rather than
      // decorative: in dark mode `bg/sunken` resolves to #000000, darker than
      // both the card and the canvas, and `border/default` is what keeps it
      // reading as a panel instead of a hole. The frame says so in a note.
      _Card(
        bg: c.bgSunken,
        border: c.borderDefault,
        pad: AnvSpace.s150,
        padX: AnvSpace.s250,
        gap: AnvSpace.s50,
        children: <Widget>[
          Text(
            'Importing starts as soon as you pick the file.',
            style: AnvType.labelMd.copyWith(color: c.textPrimary),
          ),
          Text(
            'Up to 1000 rows · one row per person',
            style: AnvType.caption.copyWith(color: c.textTertiary),
          ),
        ],
      ),
      _columnsCard(c, compact),
    ],
  );

  Widget _columnsCard(AnvColors c, bool compact) => _Card(
    bg: c.bgSurface,
    border: c.borderSubtle,
    pad: 18,
    padX: AnvSpace.s250,
    gap: AnvSpace.s150,
    children: <Widget>[
      Text(
        'Columns the importer reads',
        style: AnvType.bodySm.copyWith(
          color: c.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < _columnRules.length; i++) ...<Widget>[
            // Mobile rules its rows and the wider bands do not — 6 dividers at
            // 390, 0 at 834 and 0 at 1280, counted on the frames.
            if (compact && i > 0)
              Divider(
                height: AnvComponentGeometry.dividerThickness,
                thickness: AnvComponentGeometry.dividerThickness,
                color: c.borderSubtle,
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AnvSpace.s75),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // Two tight flex slots, not Expanded + Flexible. A loose
                  // Flexible sizes to its content and is laid out at the START
                  // of its slot, which parked every rule at the row's midpoint
                  // instead of against the card's right edge — the frame puts
                  // the name at 744 and the rule at 152, i.e. hard right.
                  // Tight slots plus `TextAlign.end` reproduce that, and they
                  // still let the longest pair wrap at 390, where the frame's
                  // own row for it is 48 tall against the others' 30.
                  Expanded(
                    flex: 3,
                    child: Text(
                      _columnRules[i].name,
                      style: AnvType.bodySm.copyWith(color: c.textPrimary),
                    ),
                  ),
                  const SizedBox(width: AnvSpace.s100),
                  Expanded(
                    flex: 2,
                    child: Text(
                      _columnRules[i].rule,
                      textAlign: TextAlign.end,
                      style: AnvType.caption.copyWith(color: c.textTertiary),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      Text(
        'A branch, department, designation or shift is matched by name and never '
        'created by the import — a name that does not resolve rejects that row '
        'and is named in the reason, so a typo cannot silently invent an org '
        'unit. Placement must also be coherent: a department needs a branch on '
        'the same row and must sit in it, and a designation needs a department '
        'and must sit in that one.',
        style: AnvType.caption.copyWith(color: c.textTertiary),
      ),
      Text(
        'A missing or unrecognised role becomes user. Only a Super admin can '
        'grant admin — if an admin imports a row asking for admin, that person '
        'is created as user instead, and the row is not flagged.',
        style: AnvType.caption.copyWith(color: c.textTertiary),
      ),
    ],
  );

  /// Both buttons are full width. Inside [AnvTheme] a plain OutlinedButton and
  /// FilledButton already carry contract geometry from `AnvButtonStyles`, so
  /// there is no button twin to write — which is what `anv_form.dart` said when
  /// it deliberately left buttons out.
  Widget _actions() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      OutlinedButton.icon(
        onPressed: _busy ? null : _downloadTemplate,
        icon: const Icon(Icons.file_download_outlined),
        label: const Text('Download CSV template'),
      ),
      const SizedBox(height: AnvSpace.s100),
      FilledButton.icon(
        onPressed: _busy ? null : _pickAndImport,
        icon: _busy
            // The in-flight affordance. `state-homes.json` names
            // "Button / State=Loading" as the home of `submitting`, and the
            // approved behaviour keeps the label readable and swaps it for the
            // present participle rather than replacing it with a bare spinner.
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.upload_file_outlined),
        label: Text(_busy ? 'Importing…' : 'Choose a CSV file'),
      ),
    ],
  );

  /// The whole-file rejection. Static by design — the frame's annotation says
  /// *"an icon and one line, with no link, no button and no tap target"*.
  /// Desktop adds a title line above it; the two narrower bands do not.
  Widget _errorBanner(AnvColors c, bool desktop, String message) => _Card(
    bg: c.statusDangerBg,
    border: c.statusDangerBorder,
    pad: desktop ? AnvSpace.s300 : AnvSpace.s200,
    gap: 0,
    row: true,
    rowGap: desktop ? AnvSpace.s150 : AnvSpace.s100,
    children: <Widget>[
      Icon(
        Icons.error_outline_rounded,
        size: AnvSpace.s250,
        color: c.statusDangerFg,
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (desktop) ...<Widget>[
              Text(
                'Import blocked',
                style: AnvType.bodySm.copyWith(
                  color: c.statusDangerFg,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AnvSpace.s25),
            ],
            Text(
              message,
              style: AnvType.bodySm.copyWith(color: c.statusDangerFg),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _resultCard(
    AnvColors c,
    bool compact,
    bool desktop,
    EmployeeImportResult r,
  ) {
    final Widget title = Text(
      '${r.imported} imported · ${r.skipped} skipped',
      style: AnvType.labelMd.copyWith(
        color: c.textPrimary,
        fontWeight: FontWeight.w600,
      ),
    );
    final Widget blurb = Text(
      'Share each person their set-password link (valid 24h). They set a '
      'password, then can log in.',
      style: AnvType.caption.copyWith(color: c.textSecondary),
    );

    return _Card(
      bg: c.bgSurface,
      border: c.borderSubtle,
      pad: desktop ? AnvSpace.s300 : AnvSpace.s200,
      gap: AnvSpace.s150,
      children: <Widget>[
        // Desktop groups the copy beside a status chip; the two narrower bands
        // draw the same two strings flat, with no chip anywhere on the band.
        if (desktop)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    title,
                    const SizedBox(height: AnvSpace.s25),
                    blurb,
                  ],
                ),
              ),
              const SizedBox(width: AnvSpace.s150),
              AnvChip(
                label: r.imported > 0 ? 'Completed' : 'Nothing imported',
                tone: r.imported > 0
                    ? AnvChipTone.success
                    : AnvChipTone.neutral,
              ),
            ],
          )
        else ...<Widget>[title, blurb],
        if (r.imported > 0) ...<Widget>[
          OutlinedButton.icon(
            onPressed: _downloadLinks,
            icon: const Icon(Icons.download_outlined),
            label: Text('Download set-password links (${r.links.length})'),
          ),
          const SizedBox(height: AnvSpace.s100),
          // Live-reflect: jump to the directory, which loads fresh and shows the
          // just-imported employees (the import runs on its own route).
          FilledButton.icon(
            onPressed: () => context.go('/app/users'),
            icon: const Icon(Icons.group_outlined),
            label: const Text('View imported users'),
          ),
        ],
        if (r.errors.isNotEmpty) ...<Widget>[
          if (desktop)
            Divider(
              height: AnvComponentGeometry.dividerThickness,
              thickness: AnvComponentGeometry.dividerThickness,
              color: c.borderSubtle,
            ),
          Text(
            'Skipped rows',
            style: AnvType.bodySm.copyWith(
              color: c.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          // Capped and scrolled inside the card, exactly as the frame's note
          // says. Raising the cap would hand the scroll back to the page and
          // push the buttons off screen on a long failure list.
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: r.errors.length,
              separatorBuilder: (_, _) => Divider(
                height: AnvComponentGeometry.dividerThickness,
                thickness: AnvComponentGeometry.dividerThickness,
                color: c.borderSubtle,
              ),
              itemBuilder: (_, int i) {
                final e = r.errors[i];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: AnvSpace.s100),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: 56,
                        child: Text(
                          'Row ${e.row}',
                          style: AnvType.caption.copyWith(
                            color: c.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: AnvSpace.s100),
                      Expanded(
                        child: Text(
                          e.reason,
                          style: AnvType.caption.copyWith(color: c.textPrimary),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

/// The page's card shape: a surface with an INSIDE stroke and its own padding.
///
/// `DecoratedBox` + `Padding`, never `Container` — every stroke in the approved
/// component sets is `strokeAlign: INSIDE`, which takes no part in layout, while
/// a Container's border is added to its child's inset and would make every card
/// 2px larger than drawn (`D-366`).
class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.bg,
    required this.border,
    required this.pad,
    required this.gap,
    required this.children,
    this.padX,
    this.row = false,
    this.rowGap = 0,
  });

  final Color bg;
  final Color border;
  final double pad;
  final double? padX;
  final double gap;
  final bool row;
  final double rowGap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final List<Widget> spaced = <Widget>[];
    final double between = row ? rowGap : gap;
    for (int i = 0; i < children.length; i++) {
      if (i > 0 && between > 0) {
        spaced.add(row ? SizedBox(width: between) : SizedBox(height: between));
      }
      spaced.add(children[i]);
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(
          color: border,
          width: AnvComponentGeometry.dividerThickness,
        ),
        borderRadius: BorderRadius.circular(AnvComponentGeometry.cardRadius),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: padX ?? pad, vertical: pad),
        child: row
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: spaced,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: spaced,
              ),
      ),
    );
  }
}
