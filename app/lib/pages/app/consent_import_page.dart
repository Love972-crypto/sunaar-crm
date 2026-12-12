import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/import_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/form_section.dart';
import 'app_shell.dart';

/// The page-level gutter, carried by this screen's FIRST (and only) body block —
/// the section card every loaded state renders inside. It holds
/// `context.workforceHeaderPadding` (`D-401`): the contract gutter on both
/// sides, the body's top pad above it, and the body's section gap below it.
/// Keyed so a widget test can read the inset instead of eyeballing it.
///
/// Frames: Consent import Desktop `97:386` / DARK `103:2252`, Tablet `101:1191`,
/// Mobile `102:1828` / DARK `103:3284`, plus FILE PICKED `594:18276`. In
/// `97:386` the `Content` frame `97:445` opens every child at x 28 and its first
/// child at y 24 — the wave's shared 28 / 24, which is what the getters return
/// on both wide bands (16 / 16 on a phone).
///
/// Named `…HeaderKey` like every sibling in the wave so one grep finds them
/// all, even though on this screen the header block IS the whole body: the page
/// title lives in the shell's context bar, not in the scroll view.
const Key consentImportHeaderKey = ValueKey<String>('consent-import-header');

/// Bulk CONSENT import for migrated customers (Day 78 T2 · §10.3 DPDP). A focused single-screen
/// flow (deliberately separate from the lead-import wizard — it MATCHES existing customers and
/// updates consent only, never creates leads). Admin-only (the backend run-consent is admin-gated).
///
/// CSV columns (header-auto-mapped by the backend): Phone (required), Consent date, Consent proof
/// URL, and one or more of WhatsApp/SMS/Email marketing + Call consent (yes/no). An opt-IN row
/// REQUIRES a proof URL + consent date — this RECORDS pre-existing consent, it never manufactures it.
class ConsentImportPage extends StatefulWidget {
  const ConsentImportPage({super.key});

  @override
  State<ConsentImportPage> createState() => _ConsentImportPageState();
}

class _ConsentImportPageState extends State<ConsentImportPage> {
  ({String name, Uint8List bytes, int size})? _picked;
  bool _busy = false;
  ConsentImportResult? _result;

  Future<void> _pick() async {
    const group = XTypeGroup(
      label: 'CSV',
      extensions: ['csv', 'CSV', 'tsv', 'txt'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _picked = (name: file.name, bytes: bytes, size: bytes.length);
      _result = null;
    });
  }

  Future<void> _import() async {
    final file = _picked;
    if (file == null) return;
    final api = context.read<ImportApi>();
    setState(() => _busy = true);
    try {
      final result = await context.runLoading(() async {
        final created = await api.create(
          fileName: file.name,
          fileSize: file.size,
        );
        // uploadUrl/contentType are nullable on ImportRun — a partial response would otherwise
        // throw a TypeError that bypasses the DioException handler. Convert to a typed error.
        final uploadUrl = created.uploadUrl;
        final ct = created.contentType;
        if (uploadUrl == null || ct == null) {
          throw const _ConsentImportError(
            'Upload could not start — please try again.',
          );
        }
        await api.putToR2(uploadUrl, file.bytes, ct);
        await api.markUploaded(created.id);
        final p = await api.preview(created.id, consentMode: true);
        // Auto-map via the backend's consent header-suggestion (phone/consented_at/proof_url/channels).
        final mapping = <String, String>{
          for (final h in p.headers)
            if (p.suggestedMapping[h] != null) h: p.suggestedMapping[h]!,
        };
        if (!mapping.values.contains('phone')) {
          throw const _ConsentImportError(
            "Couldn't find a Phone column. Name the phone column 'Phone' and re-upload.",
          );
        }
        final dateFormats = <String, String>{
          for (final dc in p.dateColumns)
            dc.header: dc.needsConfirm ? 'DMY' : dc.format,
        };
        await api.saveMapping(
          created.id,
          mapping: mapping,
          dateFormats: dateFormats,
        );
        return api.runConsent(created.id);
      });
      if (!mounted) return;
      setState(() {
        _result = result;
        _busy = false;
      });
    } on _ConsentImportError catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(context, e.message);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final code = e.response?.statusCode;
      AppSnack.error(
        context,
        code == 403
            ? 'Only an admin can import consent.'
            : code == 413
            ? 'That file is too large (max 25 MB) or has too many rows (max 5000).'
            : 'Consent import failed. Please check the file and try again.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(
        context,
        'Consent import failed. Please check your connection and try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'consent-import',
      title: 'Import consent',
      showBack: true,
      child: _busy
          ? const BrandLoadingView()
          : _result != null
          ? _scrollBody(_resultSection(_result!))
          : _scrollBody(_pickSection()),
    );
  }

  /// The one scroll owner, shared by both loaded states. Each of them is a
  /// single section block, so the page gutter is spent once — on the keyed
  /// [consentImportHeaderKey] `Padding` — and the list itself spends nothing.
  ///
  /// This replaces a flat 16 on every side at every width. That inset was not
  /// banded at all, so it was already wrong on both wide bands; the contract
  /// asks 28 across and 24 down from 600 up.
  Widget _scrollBody(Widget section) => ListView(
    padding: EdgeInsets.zero,
    children: [
      Padding(
        key: consentImportHeaderKey,
        padding: context.workforceHeaderPadding,
        child: section,
      ),
    ],
  );

  Widget _pickSection() {
    final colors = context.colors;
    final file = _picked;
    return FormSection(
      title: 'Bulk consent import',
      icon: Icons.privacy_tip_outlined,
      subtitle:
          'Updates consent for EXISTING customers only — it never creates new leads.',
      children: [
        Text(
          'Your CSV needs a Phone column (to match customers) plus one or more consent columns: '
          'WhatsApp / SMS / Email marketing, or Call (yes / no). To record an opt-IN you must also '
          'include a Consent date and a Consent proof URL (https) — this records consent you already '
          'have, it never creates it.',
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 13,
            height: 1.45,
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        if (file != null)
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.description_outlined,
                  size: 18,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${file.name}  ·  ${(file.size / 1024).toStringAsFixed(0)} KB',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        if (file != null) const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.sm,
          children: [
            AppButton(
              label: file == null ? 'Choose CSV' : 'Choose another',
              icon: Icons.upload_file_outlined,
              variant: file == null
                  ? AppButtonVariant.primary
                  : AppButtonVariant.secondary,
              onPressed: _pick,
              keepLabelOnMobile: true,
            ),
            if (file != null)
              AppButton(
                label: 'Import consent',
                icon: Icons.check_circle_outline,
                onPressed: _import,
                keepLabelOnMobile: true,
              ),
          ],
        ),
      ],
    );
  }

  Widget _resultSection(ConsentImportResult r) {
    final colors = context.colors;
    return FormSection(
      title: 'Import complete',
      icon: r.errored == 0 ? Icons.check_circle_outline : Icons.info_outline,
      children: [
        Text(
          '${r.matched} of ${r.total} ${r.total == 1 ? 'row' : 'rows'} updated'
          '${r.errored > 0 ? '  ·  ${r.errored} could not be applied' : ''}.',
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (r.errored > 0) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            'Rows that could not be matched or were missing proof/date were skipped — fix them in '
            'the CSV and re-import. No customer was created.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          ...r.errors.map(
            (e) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Text(
                'Row ${e.row}: ${_errorLabel(e.error)}',
                style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: 'Import another file',
          icon: Icons.refresh_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: () => setState(() {
            _result = null;
            _picked = null;
          }),
        ),
      ],
    );
  }

  String _errorLabel(String code) {
    switch (code) {
      case 'customer_not_found':
        return 'no customer with that phone';
      case 'unresolvable_phone':
        return 'phone could not be read';
      case 'duplicate_in_file':
        return 'duplicate phone in this file';
      case 'missing_or_invalid_proof_url':
        return 'opt-in needs a valid https proof URL';
      case 'missing_consented_at':
        return 'opt-in needs a consent date';
      case 'no_consent_fields':
        return 'no consent column had a value';
      default:
        if (code.startsWith('invalid_consent_value'))
          return 'a consent value was not yes/no';
        return code;
    }
  }
}

class _ConsentImportError implements Exception {
  const _ConsentImportError(this.message);
  final String message;
}
