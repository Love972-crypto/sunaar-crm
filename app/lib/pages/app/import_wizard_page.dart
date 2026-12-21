import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/save_bytes.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/import_preview.dart';
import '../../models/import_run.dart';
import '../../services/import_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/lead_assign_sheet.dart';
import '../../widgets/step_indicator.dart';
import 'app_shell.dart';

/// The downloadable lead import template (header + two example rows). The byte-order mark makes
/// Excel open it as UTF-8.
@visibleForTesting
const String leadImportTemplateCsv =
    '\uFEFFName,Phone,Email,City,State,Pincode,Source,Notes,Tags\r\n'
    'Asha Rao (example - delete this row),9876543210,asha@example.com,Ludhiana,Punjab,141001,Facebook,Interested in a bridal set,bridal;gold\r\n'
    'Rohit Verma (example - delete this row),9812345678,,Chandigarh,Punjab,,Exhibition,Asked for a call back in the evening,\r\n';

/// The wizard's max-width cap — the 720px column the whole flow is centred in.
/// Keyed as the REFERENCE for the rendered-gutter check: this page deliberately
/// does not reach the window's right edge, so `expectReachesRightEdge` would be
/// the wrong helper. `expectNoAncestorGutter(body, cap)` is the right one — it
/// proves nothing between the cap and the keyed block adds an inset of its own.
const Key importWizardCapKey = ValueKey<String>('import-wizard-cap');

/// The one scroll owner. Keyed so a test can prove it spends NOTHING: the block
/// below owns every inset on this page, and a stray pad here would stack on top
/// of the contract's where no padding assertion could see it.
const Key importWizardScrollKey = ValueKey<String>('import-wizard-scroll');

/// The page-level gutter. Carries `context.workforceHeaderPadding` (`D-401`):
/// the contract gutter on both sides, the body's top pad above it and the body's
/// section gap below it — the gap to the action bar that closes the column.
///
/// Frames: Imports › Import leads — Desktop `533:5935` / DARK `533:6155`.
///
/// THIS SCREEN HAS NO TABLET AND NO MOBILE FRAME — a desktop frame and its dark
/// twin, nothing else. The tablet band takes the desktop number because the
/// contract's tablet and desktop values are equal right across this wave
/// (28 / 24 / gap 16), and the mobile row — 16 across, 16 down, gap 12 — is the
/// HOUSE CONVENTION every adopted screen uses at that band, not a frame
/// measurement. It is asserted anyway rather than dropped: the route renders on
/// a phone inside the nav shell, so the phone band has to resolve to something
/// and that something has to be pinned.
///
/// What this replaced: a flat 24 on every side at every width, unbanded, so it
/// was already wrong on both wide bands (the contract asks 28 across and 24 down
/// from 600 up) and four pixels too roomy on a phone. (The old expression is
/// deliberately not quoted here — a source-text guard greps a comment as happily
/// as it greps code.)
/// KNOWN GAP, deliberately NOT fixed here: the step rail above this block is
/// `StepIndicator`, a widget shared with the signup wizard and the onboarding
/// tour, and it hard-codes a fixed 24 across at every width. So the rail now
/// starts 8px inside this block on a phone and 4px outside it from 600 up.
/// Converting it is a shared-widget change that would move three screens at
/// once; it belongs to whoever adopts that widget, not to this page.
const Key importWizardBodyKey = ValueKey<String>('import-wizard-body');

/// The footer action band. Its BACKGROUND spans the full width of the wizard
/// column — the top border is the page's footer rule — so only its content is
/// inset, and that inset is the page gutter, shared with [importWizardBodyKey].
/// The band's vertical rhythm is its own toolbar spacing and is not part of the
/// body contract.
const Key importWizardBottomBarKey = ValueKey<String>(
  'import-wizard-bottombar',
);

/// CSV / Excel import wizard (apptask Day-21, §7.10). A focused full-page flow
/// launched from Leads. Five steps:
///   0 Upload   → pick a file, PUT it straight to R2 (presigned), confirm        ✅ live
///   1 Encoding → show the auto-detected encoding + let the user override it      ✅ live
///   2 Columns  → map file columns → lead fields                                  ⏳ Day 22
///   3 Dates    → date-format detection                                          ⏳ Day 22
///   4 Preview  → preview rows + run the import                                   ⏳ Day 23
///
/// Steps 2-4 are navigable shells today (so the full flow is visible) — they ship
/// in the next sprint. The file is fully uploaded + encoding-detected after step 1.
class ImportWizardPage extends StatefulWidget {
  const ImportWizardPage({
    super.key,
    this.debugInitialRun,
    this.debugInitialPreview,
    this.backFallback,
  });

  final String? backFallback;

  /// Test-only seam: start the wizard already at the Encoding step with this run,
  /// so the post-upload UI can be widget-tested without the file-picker platform
  /// channel. The production route never sets it.
  @visibleForTesting
  final ImportRun? debugInitialRun;

  /// Test-only seam: start at the Column-mapping step (3) with this preview, so
  /// steps 3–4 can be golden-tested without hitting the network. Production never sets it.
  @visibleForTesting
  final ImportPreview? debugInitialPreview;

  @override
  State<ImportWizardPage> createState() => _ImportWizardPageState();
}

class _ImportWizardPageState extends State<ImportWizardPage> {
  static const _steps = <String>[
    'Upload',
    'Encoding',
    'Columns',
    'Dates',
    'Preview',
  ];

  // Common text encodings offered in the override dropdown. The detected value is
  // always unioned in (so chardet can return something exotic and still display).
  static const _encodingChoices = <String>[
    'UTF-8',
    'windows-1252',
    'ISO-8859-1',
    'UTF-16LE',
    'UTF-16BE',
  ];

  int _step = 0;

  _PickedFile? _picked;
  ImportRun? _run;
  String? _detectedEncoding;
  String _encodingChoice = 'UTF-8';

  // Step 3/4 state (loaded from GET /preview when entering the Columns step).
  ImportPreview? _preview;
  Map<String, String?> _mapping =
      {}; // header → customer field (null = don't import)
  Map<String, String> _dateFormats = {}; // header → ISO|DMY|MDY
  bool _loadingPreview = false;
  String? _previewError;

  // Step 5 (Preview / import) state.
  ImportValidation? _validation;
  ImportResult? _result;
  bool _undone = false;
  bool _importAssigned = false; // the new leads were handed to chosen CRM users
  bool _loadingValidation = false;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final seed = widget.debugInitialRun;
    if (seed != null) {
      _run = seed;
      _detectedEncoding = seed.encoding;
      _encodingChoice = seed.encoding ?? 'UTF-8';
      _step = 1;
    }
    final seedPreview = widget.debugInitialPreview;
    if (seedPreview != null) {
      _preview = seedPreview;
      _mapping = {
        for (final h in seedPreview.headers) h: seedPreview.suggestedMapping[h],
      };
      _dateFormats = {
        for (final dc in seedPreview.dateColumns)
          dc.header: dc.needsConfirm ? 'DMY' : dc.format,
      };
      _step = 2;
    }
  }

  // ── file picking (file_selector — Flutter-team, AGP-9 safe) ──────────────────
  Future<void> _pickFile() async {
    // extensions drive web/desktop; mimeTypes drive the Android SAF picker.
    const group = XTypeGroup(
      label: 'CSV / Excel',
      extensions: ['csv', 'xlsx', 'xls', 'tsv', 'txt'],
      mimeTypes: [
        'text/csv',
        'text/comma-separated-values',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'application/vnd.ms-excel',
        'text/plain',
      ],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    final bytes = await file
        .readAsBytes(); // into memory (≤25 MB) for the R2 PUT
    if (!mounted) return;
    setState(
      () => _picked = _PickedFile(
        name: file.name,
        size: bytes.length,
        bytes: bytes,
      ),
    );
  }

  // ── step 0 → 1 : upload to R2 + detect encoding ──────────────────────────────
  Future<void> _upload() async {
    final file = _picked;
    if (file == null) return;
    final api = context.read<ImportApi>();
    try {
      final done = await context.runLoading(() async {
        final created = await api.create(
          fileName: file.name,
          fileSize: file.size,
        );
        await api.putToR2(created.uploadUrl!, file.bytes, created.contentType!);
        return api.markUploaded(created.id);
      });
      if (!mounted) return;
      setState(() {
        _run = done;
        _detectedEncoding = done.encoding;
        _encodingChoice = done.encoding ?? 'UTF-8';
        _step = 1;
      });
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _uploadError(e));
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Upload failed. Please check your connection and try again.',
        );
      }
    }
  }

  String _uploadError(DioException e) {
    final code = e.response?.statusCode;
    if (code == 503) {
      return 'File storage isn’t ready yet. Please try again shortly.';
    }
    if (code == 413) return 'That file is too large (max 25 MB).';
    if (code == 400) return 'That file type isn’t supported. Use CSV or Excel.';
    return 'Upload failed. Please check your connection and try again.';
  }

  String _previewErrorText(DioException e) {
    if (e.response?.statusCode != 422) {
      return 'Could not load the file preview. Please try again.';
    }
    final data = e.response?.data;
    final reason = data is Map ? data['error']?.toString() : null;
    final bytes = data is Map ? data['bytes'] : null;
    if (reason == 'no_headers') {
      if (bytes == 0) {
        return 'The uploaded file came through EMPTY (0 bytes). Fully STOP the app and re-run it '
            '(not a hot-restart), then upload again.';
      }
      return 'No column headers were found. Make sure the first row of the file has the column names.';
    }
    return 'We couldn’t read this file (parse error). Make sure it’s a valid CSV or Excel.';
  }

  // ── step 1 → 2 : persist encoding override (only if changed) ──────────────────
  Future<void> _confirmEncoding() async {
    final run = _run;
    if (run == null) {
      setState(() => _step = 0);
      return;
    }
    if (_encodingChoice != _detectedEncoding) {
      try {
        await context.runLoading(
          () => context.read<ImportApi>().setEncoding(run.id, _encodingChoice),
        );
      } on DioException {
        if (mounted) {
          AppSnack.error(context, 'Could not save the encoding. Try again.');
        }
        return;
      }
    }
    if (mounted) {
      setState(() => _step = 2);
      _loadPreview();
    }
  }

  // ── preview (headers + auto-map + date detection) for steps 3 + 4 ─────────────
  Future<void> _loadPreview() async {
    final run = _run;
    if (run == null) return;
    setState(() {
      _loadingPreview = true;
      _previewError = null;
    });
    try {
      final p = await context.read<ImportApi>().preview(run.id);
      if (!mounted) return;
      setState(() {
        _preview = p;
        _mapping = {for (final h in p.headers) h: p.suggestedMapping[h]};
        _dateFormats = {
          for (final dc in p.dateColumns)
            dc.header: dc.needsConfirm ? 'DMY' : dc.format,
        };
        _loadingPreview = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingPreview = false;
        _previewError = _previewErrorText(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingPreview = false;
        _previewError = 'Could not load the file preview. Please try again.';
      });
    }
  }

  // ── step 2 → 3 : require Name mapped ──────────────────────────────────────────
  void _confirmColumns() {
    if (!_mapping.values.contains('name')) {
      AppSnack.warning(context, 'Map a column to “Name” to continue.');
      return;
    }
    setState(() => _step = 3);
  }

  // ── step 3 → 4 : save the column map + confirmed date formats ──────────────────
  Future<void> _confirmDates() async {
    final run = _run;
    if (run == null) {
      setState(() => _step = 0);
      return;
    }
    final mapping = <String, String>{};
    _mapping.forEach((header, field) {
      if (field != null) mapping[header] = field;
    });
    final dateFormats = <String, String>{};
    for (final dc in _preview?.dateColumns ?? const <ImportDateColumn>[]) {
      if (mapping.containsKey(dc.header)) {
        dateFormats[dc.header] =
            _dateFormats[dc.header] ?? (dc.needsConfirm ? 'DMY' : dc.format);
      }
    }
    try {
      await context.runLoading(
        () => context.read<ImportApi>().saveMapping(
          run.id,
          mapping: mapping,
          dateFormats: dateFormats,
        ),
      );
    } on DioException {
      if (mounted) {
        AppSnack.error(context, 'Could not save the mapping. Try again.');
      }
      return;
    }
    if (mounted) {
      setState(() => _step = 4);
      _loadValidation();
    }
  }

  // ── step 4 (Preview): dry-run validation, then the real import ────────────────
  Future<void> _loadValidation() async {
    final run = _run;
    if (run == null) return;
    setState(() {
      _loadingValidation = true;
      _validationError = null;
    });
    try {
      final v = await context.read<ImportApi>().validate(run.id);
      if (!mounted) return;
      setState(() {
        _validation = v;
        _loadingValidation = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingValidation = false;
        _validationError = _previewErrorText(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingValidation = false;
        _validationError = 'Could not check the file. Please try again.';
      });
    }
  }

  Future<void> _runImport() async {
    final run = _run;
    if (run == null) return;
    try {
      final r = await context.runLoading(
        () => context.read<ImportApi>().runImport(run.id),
      );
      if (!mounted) return;
      setState(() => _result = r);
    } on DioException {
      if (mounted) AppSnack.error(context, 'Import failed. Please try again.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Import failed. Please try again.');
    }
  }

  void _finish() {
    // Back to Leads — the inbox re-fetches on return, so the imported leads show.
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/app');
    }
  }

  Future<void> _undoImport() async {
    final run = _run;
    final r = _result;
    if (run == null || r == null) return;
    final n = r.imported;
    final confirmation = await showAppConfirm(
      context,
      title: 'Undo this import?',
      message:
          'This removes the $n new ${n == 1 ? 'lead' : 'leads'} this import added. '
          'Leads merged into existing ones are kept.',
      confirmLabel: 'Undo',
      cancelLabel: 'Keep',
      danger: true,
      icon: Icons.undo_rounded,
    );
    if (!confirmation.confirmed || !mounted) return;
    try {
      final removed = await context.runLoading(
        () => context.read<ImportApi>().undo(run.id),
      );
      if (!mounted) return;
      setState(() => _undone = true);
      AppSnack.success(
        context,
        '$removed ${removed == 1 ? 'lead' : 'leads'} removed — import undone.',
      );
    } on DioException {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not undo — it may be older than 24 hours.',
        );
      }
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not undo. Please try again.');
    }
  }

  // ── bottom bar primary action, per step ──────────────────────────────────────
  void _onPrimary() {
    switch (_step) {
      case 0:
        _upload();
      case 1:
        _confirmEncoding();
      case 2:
        _confirmColumns();
      case 3:
        _confirmDates();
      default:
        // Step 5 (Preview): run the import, then finish → Leads.
        if (_result == null) {
          _runImport();
        } else {
          _finish();
        }
    }
  }

  bool get _primaryEnabled {
    if (_step == 0) return _picked != null;
    if (_step == 2) {
      return _preview != null &&
          !_loadingPreview &&
          _previewError == null &&
          _mapping.values.contains('name');
    }
    if (_step == 4) {
      if (_result != null) return true; // "Done"
      return _validation != null &&
          !_loadingValidation &&
          _validationError == null &&
          _validation!.valid > 0;
    }
    return true;
  }

  String get _primaryLabel {
    switch (_step) {
      case 0:
        return 'Upload & continue';
      case 4:
        if (_result != null) return 'Done';
        final n = _validation?.valid ?? 0;
        return n > 0 ? 'Import $n ${n == 1 ? 'lead' : 'leads'}' : 'Import';
      default:
        return 'Continue';
    }
  }

  IconData get _primaryIcon {
    switch (_step) {
      case 0:
        return Icons.cloud_upload_outlined;
      case 4:
        return _result != null ? Icons.check : Icons.download_done_rounded;
      default:
        return Icons.arrow_forward;
    }
  }

  void _back() {
    if (_step == 0) {
      context.canPop()
          ? context.pop()
          : context.go(widget.backFallback ?? '/app');
    } else {
      setState(() => _step -= 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'import-leads',
      title: 'Import leads',
      showBack: true,
      backFallback: widget.backFallback,
      onBack: _back,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            key: importWizardCapKey,
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              children: [
                StepIndicator(step: _step, labels: _steps),
                Expanded(
                  child: SingleChildScrollView(
                    key: importWizardScrollKey,
                    // Zero on purpose: the keyed block below owns the page's
                    // gutter, so a pad here would stack on top of the contract's.
                    padding: EdgeInsets.zero,
                    child: Padding(
                      key: importWizardBodyKey,
                      padding: context.workforceHeaderPadding,
                      child: _card(child: _stepBody()),
                    ),
                  ),
                ),
                _bottomBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── current step content ──────────────────────────────────────────────────
  Widget _stepBody() {
    switch (_step) {
      case 0:
        return _uploadStep();
      case 1:
        return _encodingStep();
      case 2:
        return _columnStep();
      case 3:
        return _dateStep();
      default:
        return _previewStep();
    }
  }

  // Step 0 — upload --------------------------------------------------------------
  Widget _uploadStep() {
    final picked = _picked;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stepTitle('Upload a file', 'CSV or Excel, up to 25 MB.'),
        const SizedBox(height: AppSpacing.lg),
        if (picked == null)
          _Dropzone(onTap: _pickFile)
        else
          _PickedFileTile(file: picked, onChange: _pickFile),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Icon(
              Icons.lock_outline,
              size: 15,
              color: context.colors.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Your file uploads securely and is only visible to your workspace.',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        // 21-Dec-2026 (owner request): a ready-made file, so nobody has to guess the columns.
        Text(
          'Not sure about the format? Download the template, fill one lead per row and upload it here. '
          'Only Name is required; a 10-digit mobile number is enough for Phone.',
          style: TextStyle(color: context.colors.textSecondary, fontSize: 12.5),
        ),
        const SizedBox(height: AppSpacing.sm),
        AppButton(
          key: const ValueKey('import-download-template'),
          label: 'Download template',
          icon: Icons.file_download_outlined,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: _downloadTemplate,
        ),
      ],
    );
  }

  /// The lead import template: every column the importer maps on its own, plus two example rows
  /// (delete them before uploading). Kept in step with services/importParse.js ALIASES.
  Future<void> _downloadTemplate() async {
    try {
      await saveBytes(
        name: 'lead-import-template',
        bytes: Uint8List.fromList(utf8.encode(leadImportTemplateCsv)),
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Template downloaded.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not download the template.');
    }
  }

  // Step 1 — encoding ------------------------------------------------------------
  Widget _encodingStep() {
    final colors = context.colors;
    final detected = _detectedEncoding ?? 'UTF-8';
    final items = <String>{..._encodingChoices, detected}.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stepTitle('Text encoding', 'We detected this automatically.'),
        const SizedBox(height: AppSpacing.lg),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: AppColors.success.withValues(alpha: 0.30),
            ),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.check_circle,
                color: AppColors.success,
                size: 20,
              ),
              const SizedBox(width: AppSpacing.sm),
              Text('Detected: ', style: TextStyle(color: colors.textSecondary)),
              Text(
                detected,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Change this only if you see garbled characters (e.g. an old Excel export is often Windows-1252).',
          style: TextStyle(color: colors.textSecondary, fontSize: 13),
        ),
        const SizedBox(height: AppSpacing.md),
        AppSearchableSelect<String>(
          value: items.contains(_encodingChoice) ? _encodingChoice : detected,
          label: 'Encoding',
          icon: Icons.translate_rounded,
          searchHint: 'Search encodings...',
          items: [for (final e in items) AppSearchableItem<String>(e, e)],
          onChanged: (v) => setState(() => _encodingChoice = v ?? detected),
        ),
      ],
    );
  }

  // Step 3 — column mapping -------------------------------------------------------
  Widget _columnStep() {
    if (_loadingPreview) {
      return const SizedBox(
        height: 220,
        child: BrandLoadingView(message: 'Reading your file…'),
      );
    }
    final err = _previewError;
    if (err != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _stepTitle('Map your columns', null),
          const SizedBox(height: AppSpacing.lg),
          Text(err, style: const TextStyle(color: AppColors.errorInk)),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: 'Try again',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            onPressed: _loadPreview,
            keepLabelOnMobile: true,
          ),
        ],
      );
    }
    final p = _preview;
    if (p == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stepTitle(
          'Map your columns',
          'We auto-matched what we could — check each one.',
        ),
        const SizedBox(height: AppSpacing.lg),
        for (final header in p.headers) _mapRow(p, header),
      ],
    );
  }

  Widget _mapRow(ImportPreview p, String header) {
    final colors = context.colors;
    final idx = p.headers.indexOf(header);
    final sample = p.sampleFor(idx);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  header,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                if (sample.isNotEmpty)
                  Text(
                    'e.g. $sample',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          SizedBox(
            width: 168,
            // Searchable per §2.8 ("import mapping dropdowns are searchable") —
            // 16 field targets filter as you type instead of a long raw menu.
            child: AppSearchableSelect<String?>(
              value: _mapping[header],
              label: 'CRM field',
              showLabel: false,
              searchHint: 'Search fields...',
              items: [
                const AppSearchableItem<String?>(null, 'Don’t import'),
                for (final f in p.fieldTargets)
                  AppSearchableItem<String?>(f.field, f.label),
              ],
              onChanged: (v) => setState(() => _mapping[header] = v),
            ),
          ),
        ],
      ),
    );
  }

  // Step 4 — date format ----------------------------------------------------------
  static const _humanFmt = {
    'ISO': 'YYYY-MM-DD',
    'DMY': 'DD/MM/YYYY',
    'MDY': 'MM/DD/YYYY',
  };

  Widget _dateStep() {
    final p = _preview;
    if (p == null) return const SizedBox.shrink();
    final mapped = p.dateColumns
        .where((dc) => _mapping[dc.header] != null)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stepTitle(
          'Date format',
          mapped.isEmpty ? null : 'Confirm how dates are written in your file.',
        ),
        const SizedBox(height: AppSpacing.lg),
        if (mapped.isEmpty)
          _noDates()
        else
          for (final dc in mapped) _dateRow(dc),
      ],
    );
  }

  Widget _noDates() {
    final colors = context.colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
      child: Column(
        children: [
          Icon(
            Icons.event_available_outlined,
            size: 40,
            color: colors.textSecondary,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'No date columns to confirm.',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'You can continue.',
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
        ],
      ),
    );
  }

  Widget _dateRow(ImportDateColumn dc) {
    final colors = context.colors;
    final selected = _dateFormats[dc.header] ?? 'DMY';
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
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
              const Icon(
                Icons.event_outlined,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  dc.header,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (!dc.needsConfirm)
            Text(
              'Detected: ${_humanFmt[dc.format] ?? dc.format}',
              style: TextStyle(color: colors.textSecondary),
            )
          else ...[
            Text(
              'We found “${dc.sample}”. Is it day-first or month-first?',
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: AppSpacing.sm),
            // A data-value pick → searchable select, never a segmented-chip
            // picker (§1.1.10 / §2.4).
            AppSearchableSelect<String>(
              value: selected,
              label: 'Date order',
              showLabel: false,
              icon: Icons.event_outlined,
              searchHint: 'Search...',
              items: const [
                AppSearchableItem<String>('DMY', 'Day first · DD/MM/YYYY'),
                AppSearchableItem<String>('MDY', 'Month first · MM/DD/YYYY'),
              ],
              onChanged: (v) =>
                  setState(() => _dateFormats[dc.header] = v ?? 'DMY'),
            ),
          ],
        ],
      ),
    );
  }

  // Step 5 — review & import -------------------------------------------------------
  Widget _previewStep() {
    if (_result != null) return _resultView(_result!);
    if (_loadingValidation) {
      return const SizedBox(
        height: 220,
        child: BrandLoadingView(message: 'Checking your file…'),
      );
    }
    final err = _validationError;
    if (err != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _stepTitle('Review & import', null),
          const SizedBox(height: AppSpacing.lg),
          Text(err, style: const TextStyle(color: AppColors.errorInk)),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: 'Try again',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            onPressed: _loadValidation,
            keepLabelOnMobile: true,
          ),
        ],
      );
    }
    final v = _validation;
    if (v == null) return const SizedBox.shrink();
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stepTitle('Review & import', 'Check the summary, then import.'),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: [
            Expanded(
              child: _summaryChip(
                '${v.valid}',
                'ready to import',
                AppColors.success,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: _summaryChip(
                '${v.errored}',
                'with errors',
                v.errored > 0 ? AppColors.error : colors.textSecondary,
              ),
            ),
          ],
        ),
        if (v.errors.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Rows skipped (errors):',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final e in v.errors.take(5))
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                'Row ${e.row}: ${e.message}',
                style: TextStyle(color: colors.textSecondary, fontSize: 13),
              ),
            ),
          if (v.errored > 5)
            Text(
              '…and ${v.errored - 5} more',
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
        ],
        if (v.preview.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Preview',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final row in v.preview.take(5)) _previewRow(row),
        ],
      ],
    );
  }

  Widget _summaryChip(String value, String label, Color color) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: context.prominentValueSize,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _previewRow(Map<String, dynamic> row) {
    final name = (row['name'] ?? '').toString();
    final extra = [row['phone'], row['email'], row['city']]
        .where((e) => e != null && e.toString().trim().isNotEmpty)
        .map((e) => e.toString())
        .join('  ·  ');
    final colors = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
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
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
          ),
          if (extra.isNotEmpty)
            Flexible(
              child: Text(
                extra,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _resultView(ImportResult r) {
    final colors = context.colors;
    if (_undone) {
      return Column(
        children: [
          const SizedBox(height: AppSpacing.md),
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: colors.textSecondary.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.undo_rounded,
              color: colors.textSecondary,
              size: 32,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Import undone',
            style: TextStyle(
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'The leads this import added were removed.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary),
          ),
        ],
      );
    }
    return Column(
      children: [
        const SizedBox(height: AppSpacing.md),
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.check_rounded,
            color: AppColors.success,
            size: 34,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          'Import complete',
          style: TextStyle(
            fontSize: context.sectionTitleSize,
            fontWeight: FontWeight.w800,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        _resultRow(
          Icons.person_add_alt_1,
          '${r.imported} new ${r.imported == 1 ? 'lead' : 'leads'} added',
          AppColors.success,
        ),
        if (r.updated > 0)
          _resultRow(
            Icons.sync_rounded,
            '${r.updated} existing updated (matched by phone)',
            AppColors.primary,
          ),
        if (r.errored > 0)
          _resultRow(
            Icons.error_outline,
            '${r.errored} skipped (errors)',
            AppColors.error,
          ),
        // 20-Dec-2026 (owner request): the leads an admin imports land unassigned — offer to hand
        // them to one or several CRM users straight away.
        if (r.imported > 0 && _canAssignImported) ...[
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('import-assign-leads'),
            label: _importAssigned ? 'Leads assigned' : 'Give these leads to…',
            icon: _importAssigned
                ? Icons.check_circle_outline
                : Icons.how_to_reg_outlined,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: _importAssigned ? null : () => _assignImported(r),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Choose one or more team members — the new leads are shared equally between them.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
        ],
        if (r.errored > 0 && r.errors.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Skipped rows (fix & re-import):',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final e in r.errors.take(5))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      'Row ${e.row}: ${e.message}',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                if (r.errored > 5)
                  Text(
                    '…and ${r.errored - 5} more',
                    style: TextStyle(color: colors.textSecondary, fontSize: 12),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  bool get _canAssignImported => const {
    'super_admin',
    'admin',
  }.contains(context.read<AppState>().currentUser?.role ?? '');

  Future<void> _assignImported(ImportResult r) async {
    final run = _run;
    if (run == null) return;
    final changed = await showLeadAssignSheet(
      context,
      importRunId: run.id,
      leadCount: r.imported,
    );
    if (changed && mounted) setState(() => _importAssigned = true);
  }

  Widget _resultRow(IconData icon, String text, Color color) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              text,
              style: TextStyle(color: context.colors.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  // ── shared bits ─────────────────────────────────────────────────────────────
  Widget _stepTitle(String title, String? subtitle) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: context.sectionTitleSize,
            fontWeight: FontWeight.w800,
            color: colors.textPrimary,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(subtitle, style: TextStyle(color: colors.textSecondary)),
        ],
      ],
    );
  }

  Widget _card({required Widget child}) {
    final colors = context.colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.border),
      ),
      child: child,
    );
  }

  Widget _bottomBar() {
    final colors = context.colors;
    // Horizontal only: the band must line its buttons up with the card above it,
    // so its sides are the page gutter. Top/bottom stay the bar's own rhythm.
    final gutterX = context.workforceGutterX;
    return Container(
      key: importWizardBottomBarKey,
      padding: EdgeInsets.fromLTRB(
        gutterX,
        AppSpacing.md,
        gutterX,
        AppSpacing.lg,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      // Natural-width buttons (no stretching). On mobile the primary collapses to
      // its icon; "Back/Cancel" is a low-emphasis text button.
      child: Row(
        children: [
          if (_step == 4 && _result != null)
            // After import: offer Undo (only if it added rows and isn't undone yet).
            (_result!.imported > 0 && !_undone)
                ? AppButton(
                    label: 'Undo',
                    icon: Icons.undo_rounded,
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    onPressed: _undoImport,
                  )
                : const SizedBox.shrink()
          else
            AppButton(
              label: _step == 0 ? 'Cancel' : 'Back',
              variant: AppButtonVariant.tertiary,
              onPressed: _back,
            ),
          const Spacer(),
          AppButton(
            label: _primaryLabel,
            icon: _primaryIcon,
            onPressed: _primaryEnabled ? _onPrimary : null,
            // Step 5's label carries a count ("Import 25 leads") → keep it on mobile.
            keepLabelOnMobile: _step == 4,
          ),
        ],
      ),
    );
  }
}

// ── empty-state dropzone (tap to pick) ─────────────────────────────────────────
class _Dropzone extends StatelessWidget {
  const _Dropzone({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.xxl,
          horizontal: AppSpacing.lg,
        ),
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: AppColors.primary.withValues(alpha: 0.35),
            width: 1.4,
          ),
        ),
        child: Column(
          children: [
            const Icon(
              Icons.cloud_upload_outlined,
              size: 40,
              color: AppColors.primary,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Choose a file to import',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'CSV, XLSX, XLS · up to 25 MB',
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Browse files',
              icon: Icons.folder_open,
              variant: AppButtonVariant.secondary,
              onPressed: onTap,
              keepLabelOnMobile:
                  true, // hero CTA in the dropzone — keep it readable
            ),
          ],
        ),
      ),
    );
  }
}

// ── picked-file row (name + size + change) ─────────────────────────────────────
/// A file chosen in step 1 — name, size, and the bytes (read eagerly on pick) we
/// PUT to R2. Replaces file_picker's PlatformFile (file_selector returns an XFile,
/// from which we read these once).
class _PickedFile {
  const _PickedFile({
    required this.name,
    required this.size,
    required this.bytes,
  });

  final String name;
  final int size;
  final Uint8List bytes;
}

class _PickedFileTile extends StatelessWidget {
  const _PickedFileTile({required this.file, required this.onChange});

  final _PickedFile file;
  final VoidCallback onChange;

  String get _size {
    final b = file.size;
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: const Icon(
              Icons.description_outlined,
              color: AppColors.primary,
              size: 22,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _size,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ],
            ),
          ),
          AppButton(
            label: 'Change',
            variant: AppButtonVariant.tertiary,
            onPressed: onChange,
          ),
        ],
      ),
    );
  }
}
