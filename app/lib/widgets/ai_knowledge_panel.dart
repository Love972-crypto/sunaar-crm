import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../core/responsive.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/ai_agent.dart';
import '../services/ai_agent_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_error_state.dart';
import 'app_inline_actions.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'empty_state.dart';

/// Knowledge base panel (22-Aug-2026) — what every AI agent may read before answering: pasted
/// text, FAQ pairs, a public web page, or an uploaded TXT / MD / CSV / DOCX / PDF. Shared across
/// the workspace's agents; retrieval (full-text + embeddings when available) is server-side.
class AiKnowledgePanel extends StatefulWidget {
  const AiKnowledgePanel({
    super.key,
    required this.api,
    this.onDocumentsChanged,
    this.reloadToken = 0,
  });

  final AiAgentApi api;

  /// Bump to make the panel reload its list (the page's pull-to-refresh / retry).
  final int reloadToken;

  /// Fired after every successful list load (the page shows the count in its KPI strip).
  final void Function(List<AiKnowledgeDoc> documents)? onDocumentsChanged;

  @override
  State<AiKnowledgePanel> createState() => _AiKnowledgePanelState();
}

class _AiKnowledgePanelState extends State<AiKnowledgePanel> {
  List<AiKnowledgeDoc> _docs = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;
  bool _storageReady = true;
  String? _progress; // "Uploading 2 of 5 · policy.pdf" while a batch runs

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(covariant AiKnowledgePanel old) {
    super.didUpdateWidget(old);
    if (old.reloadToken != widget.reloadToken && !_busy) _fetch();
  }

  Future<void> _fetch() async {
    try {
      final page = await widget.api.knowledgeList();
      if (!mounted) return;
      setState(() {
        _docs = page.documents;
        _storageReady = page.storageReady;
        _loading = false;
        _error = null;
      });
      widget.onDocumentsChanged?.call(page.documents);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _kbError(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the knowledge base.';
      });
    }
  }

  static String _kbError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final detail = data is Map ? data['detail']?.toString() : null;
    return switch (code) {
      'knowledge_source_failed' => detail ?? 'That source could not be read.',
      'unsupported_media_type' => 'Use a TXT, Markdown, CSV, DOCX or PDF file.',
      'storage_unconfigured' => 'File storage is not configured on the server.',
      'not_migrated' => 'The knowledge base is not enabled on this server yet.',
      'invalid_body' => 'Please check the fields.',
      'file_too_large' => 'Keep files under 10 MB.',
      'agent_not_found' =>
        'That agent no longer exists — refresh and try again.',
      'too_many_requests' => 'Too many requests — wait a minute and try again.',
      'ai_agents_disabled' => 'AI agents are switched off on this server.',
      'plan_upgrade_required' => 'AI agents are not included in your plan.',
      _ => 'Could not update the knowledge base.',
    };
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      AppSnack.success(context, success);
      await _fetch();
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _kbError(e));
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not update the knowledge base.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addText() async {
    final result = await showAppSideSheet<({String title, String text})>(
      context,
      child: const _TextSourceSheet(),
    );
    if (result == null) return;
    await _run(
      () => widget.api.knowledgeAddText(title: result.title, text: result.text),
      'Added to the knowledge base.',
    );
  }

  Future<void> _addFaq() async {
    final result =
        await showAppSideSheet<
          ({String title, List<({String q, String a})> entries})
        >(context, child: const _FaqSourceSheet());
    if (result == null) return;
    await _run(
      () => widget.api.knowledgeAddFaq(
        title: result.title,
        entries: [
          for (final e in result.entries) {'question': e.q, 'answer': e.a},
        ],
      ),
      'FAQ added to the knowledge base.',
    );
  }

  Future<void> _addUrl() async {
    final result = await showAppSideSheet<({String title, String url})>(
      context,
      child: const _UrlSourceSheet(),
    );
    if (result == null) return;
    await _run(
      () => widget.api.knowledgeAddUrl(
        url: result.url,
        title: result.title.isEmpty ? null : result.title,
      ),
      'Page added to the knowledge base.',
    );
  }

  Future<void> _addFile() async {
    // iOS requires uniformTypeIdentifiers (file_selector_ios throws without them).
    const group = XTypeGroup(
      label: 'Text, Markdown, CSV, Word or PDF',
      extensions: ['txt', 'md', 'csv', 'docx', 'pdf'],
      mimeTypes: [
        'text/plain',
        'text/markdown',
        'text/csv',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'application/pdf',
      ],
      uniformTypeIdentifiers: [
        'public.plain-text',
        'net.daringfireball.markdown',
        'public.comma-separated-values-text',
        'org.openxmlformats.wordprocessingml.document',
        'com.adobe.pdf',
      ],
    );
    List<XFile> picked;
    try {
      picked = await openFiles(acceptedTypeGroups: const [group]);
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not open the file picker.');
      return;
    }
    if (picked.isEmpty || _busy) return;
    // Every file becomes its own source (policy, deductions, SOP…) so the agent can quote the
    // right document; failures are collected and reported once, never one snackbar per file.
    setState(() => _busy = true);
    var added = 0;
    final failed = <String>[];
    for (var i = 0; i < picked.length; i += 1) {
      final file = picked[i];
      if (!mounted) return;
      setState(
        () =>
            _progress = 'Uploading ${i + 1} of ${picked.length} · ${file.name}',
      );
      final reason = await _uploadOne(file);
      if (reason == null) {
        added += 1;
      } else {
        failed.add('${file.name} — $reason');
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = null;
    });
    // Exactly one toast (AppSnack replaces, never stacks): success, partial, or failure.
    if (failed.isEmpty) {
      AppSnack.success(
        context,
        added == 1
            ? '${picked.first.name} added to the knowledge base.'
            : '$added files added to the knowledge base.',
      );
    } else if (added == 0) {
      AppSnack.error(
        context,
        failed.length == 1
            ? 'Not added: ${failed.first}'
            : 'Not added (${failed.length}): ${failed.take(2).join('; ')}${failed.length > 2 ? '…' : ''}',
      );
    } else {
      AppSnack.warning(
        context,
        '$added added · ${failed.length} not added: ${failed.take(2).join('; ')}${failed.length > 2 ? '…' : ''}',
      );
    }
    await _fetch();
  }

  /// Returns null on success, else a short human reason.
  Future<String?> _uploadOne(XFile file) async {
    // Size first (cheap), bytes second — never pull a 600 MB mistake into memory.
    final length = await file.length();
    if (length > 10 * 1024 * 1024) return 'over 10 MB';
    final ext = file.name.contains('.')
        ? file.name.split('.').last.toLowerCase()
        : '';
    final type = switch (ext) {
      'txt' => 'text/plain',
      'md' => 'text/markdown',
      'csv' => 'text/csv',
      'docx' =>
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'pdf' => 'application/pdf',
      _ => null,
    };
    if (type == null) return 'use TXT, MD, CSV, DOCX or PDF';
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      return 'could not be read';
    }
    if (bytes.isEmpty) return 'empty file';
    try {
      await widget.api.knowledgeUploadFile(
        bytes: bytes,
        fileName: file.name,
        contentType: type,
        title: file.name,
      );
      return null;
    } on DioException catch (e) {
      return _kbError(e);
    } catch (_) {
      return 'upload failed';
    }
  }

  Future<void> _openTest() async {
    await showAppSideSheet<void>(
      context,
      child: _KnowledgeTestSheet(api: widget.api),
    );
  }

  Future<void> _delete(AiKnowledgeDoc doc) async {
    final result = await showAppConfirm(
      context,
      title: 'Remove “${doc.title}”?',
      message: 'Agents stop using this source immediately.',
      confirmLabel: 'Remove',
      danger: true,
    );
    if (!result.confirmed) return;
    await _run(
      () => widget.api.knowledgeDelete(doc.id),
      'Removed from the knowledge base.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey('ai-knowledge-panel'),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.menu_book_outlined,
                color: AppColors.primary,
                size: 20,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Knowledge base',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: context.sectionTitleSize,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (_docs.isNotEmpty)
                AppChip(
                  label:
                      '${_docs.length} source${_docs.length == 1 ? '' : 's'}',
                  icon: Icons.folder_outlined,
                  dense: true,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AppInlineActions(
            items: [
              AppInlineAction(
                key: const ValueKey('ai-knowledge-add-text'),
                label: 'Add text',
                icon: Icons.notes_rounded,
                primary: true,
                loading: _busy,
                onPressed: _busy ? null : _addText,
              ),
              AppInlineAction(
                key: const ValueKey('ai-knowledge-add-faq'),
                label: 'Add FAQ',
                icon: Icons.quiz_outlined,
                onPressed: _busy ? null : _addFaq,
              ),
              AppInlineAction(
                key: const ValueKey('ai-knowledge-add-url'),
                label: 'Add web page',
                icon: Icons.link_rounded,
                onPressed: _busy ? null : _addUrl,
              ),
              AppInlineAction(
                key: const ValueKey('ai-knowledge-add-file'),
                label: 'Upload files',
                icon: Icons.upload_file_outlined,
                onPressed: _busy || !_storageReady ? null : _addFile,
              ),
              AppInlineAction(
                key: const ValueKey('ai-knowledge-test'),
                label: 'Test knowledge',
                icon: Icons.manage_search_rounded,
                onPressed: _docs.isEmpty ? null : _openTest,
              ),
            ],
          ),
          if (_progress != null) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              _progress!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            const LinearProgressIndicator(minHeight: 3),
          ],
          const SizedBox(height: AppSpacing.md),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_error != null)
            AppErrorState(
              key: const ValueKey('ai-knowledge-error'),
              title: 'Could not load the knowledge base',
              message: _error!,
              onRetry: _fetch,
              scrollable: false,
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
            )
          else if (_docs.isEmpty)
            const EmptyState(
              embedded: true,
              title: 'Nothing to read yet',
              message:
                  'Add your price list, policies, FAQs or a web page — agents answer from it instead of guessing.',
            )
          else
            for (final doc in _docs)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _docRow(doc),
              ),
        ],
      ),
    );
  }

  Widget _docRow(AiKnowledgeDoc doc) {
    final colors = context.colors;
    final icon = switch (doc.sourceType) {
      'faq' => Icons.quiz_outlined,
      'url' => Icons.link_rounded,
      'file' => Icons.description_outlined,
      _ => Icons.notes_rounded,
    };
    return Container(
      key: ValueKey('ai-knowledge-doc-${doc.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  doc.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${doc.chunkCount} chunk${doc.chunkCount == 1 ? '' : 's'} · ${doc.embeddingModel != null ? 'semantic + keyword search' : 'keyword search'}'
                  '${doc.status == 'failed' ? ' · failed' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: doc.status == 'failed'
                        ? AppColors.errorInk
                        : colors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Remove',
            icon: const Icon(
              Icons.delete_outline,
              color: AppColors.error,
              size: 19,
            ),
            onPressed: _busy ? null : () => _delete(doc),
          ),
        ],
      ),
    );
  }
}

// ---- source sheets -------------------------------------------------------------------------------

class _TextSourceSheet extends StatefulWidget {
  const _TextSourceSheet();

  @override
  State<_TextSourceSheet> createState() => _TextSourceSheetState();
}

class _TextSourceSheetState extends State<_TextSourceSheet> {
  final _title = TextEditingController();
  final _text = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _title.text.trim().isNotEmpty && _text.text.trim().isNotEmpty;
    return AppSideSheetScaffold(
      title: 'Add text',
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: AppButton(
            key: const ValueKey('ai-knowledge-text-save'),
            label: 'Add to knowledge base',
            icon: Icons.add_rounded,
            fullWidth: true,
            onPressed: ready
                ? () => Navigator.of(
                    context,
                  ).pop((title: _title.text.trim(), text: _text.text))
                : null,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(
              key: const ValueKey('ai-knowledge-text-title'),
              controller: _title,
              label: 'Title',
              hint: 'Store policy',
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              key: const ValueKey('ai-knowledge-text-body'),
              controller: _text,
              label: 'Text the agent may use',
              hint:
                  'Prices, timings, policies, offers… one topic per paragraph.',
              maxLines: 14,
              alignLabelWithHint: true,
              inputFormatters: [LengthLimitingTextInputFormatter(400000)],
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
    );
  }
}

class _FaqSourceSheet extends StatefulWidget {
  const _FaqSourceSheet();

  @override
  State<_FaqSourceSheet> createState() => _FaqSourceSheetState();
}

class _FaqSourceSheetState extends State<_FaqSourceSheet> {
  final _title = TextEditingController(text: 'FAQ');
  final _entries = <({TextEditingController q, TextEditingController a})>[];

  @override
  void initState() {
    super.initState();
    _add();
  }

  void _add() => setState(() {
    _entries.add((q: TextEditingController(), a: TextEditingController()));
  });

  @override
  void dispose() {
    _title.dispose();
    for (final e in _entries) {
      e.q.dispose();
      e.a.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filled = _entries
        .where((e) => e.q.text.trim().isNotEmpty && e.a.text.trim().isNotEmpty)
        .toList();
    return AppSideSheetScaffold(
      title: 'Add FAQ',
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: AppButton(
            key: const ValueKey('ai-knowledge-faq-save'),
            label:
                'Add ${filled.length} question${filled.length == 1 ? '' : 's'}',
            icon: Icons.add_rounded,
            fullWidth: true,
            onPressed: filled.isNotEmpty && _title.text.trim().isNotEmpty
                ? () => Navigator.of(context).pop((
                    title: _title.text.trim(),
                    entries: [
                      for (final e in filled)
                        (q: e.q.text.trim(), a: e.a.text.trim()),
                    ],
                  ))
                : null,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(
              controller: _title,
              label: 'Title',
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.md),
            for (var i = 0; i < _entries.length; i++) ...[
              AppTextField(
                key: ValueKey('ai-knowledge-faq-q-$i'),
                controller: _entries[i].q,
                label: 'Question ${i + 1}',
                hint: 'Do you deliver outside the city?',
                inputFormatters: [LengthLimitingTextInputFormatter(500)],
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: AppSpacing.sm),
              AppTextField(
                key: ValueKey('ai-knowledge-faq-a-$i'),
                controller: _entries[i].a,
                label: 'Answer ${i + 1}',
                hint: 'Yes — insured courier across India in 2-3 days.',
                maxLines: 3,
                inputFormatters: [LengthLimitingTextInputFormatter(4000)],
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton(
                label: 'Add another question',
                icon: Icons.add_rounded,
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                onPressed: _entries.length >= 100 ? null : _add,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UrlSourceSheet extends StatefulWidget {
  const _UrlSourceSheet();

  @override
  State<_UrlSourceSheet> createState() => _UrlSourceSheetState();
}

class _UrlSourceSheetState extends State<_UrlSourceSheet> {
  final _title = TextEditingController();
  final _url = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _url.dispose();
    super.dispose();
  }

  bool get _valid {
    final u = Uri.tryParse(_url.text.trim());
    return u != null && u.scheme == 'https' && u.host.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Add web page',
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: AppButton(
            key: const ValueKey('ai-knowledge-url-save'),
            label: 'Fetch and add',
            icon: Icons.download_rounded,
            fullWidth: true,
            onPressed: _valid
                ? () => Navigator.of(
                    context,
                  ).pop((title: _title.text.trim(), url: _url.text.trim()))
                : null,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(
              key: const ValueKey('ai-knowledge-url'),
              controller: _url,
              label: 'Public https:// page',
              hint: 'https://yourshop.in/pricing',
              icon: Icons.link_rounded,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _title,
              label: 'Title (optional)',
              hint: 'Pricing page',
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Would the agent find it?" — the admin types a customer question and sees which sources
/// (document + passage) the retrieval returns, before going live.
class _KnowledgeTestSheet extends StatefulWidget {
  const _KnowledgeTestSheet({required this.api});

  final AiAgentApi api;

  @override
  State<_KnowledgeTestSheet> createState() => _KnowledgeTestSheetState();
}

class _KnowledgeTestSheetState extends State<_KnowledgeTestSheet> {
  final _query = TextEditingController();
  List<AiKnowledgeHit>? _hits;
  bool _searching = false;
  String? _error;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _query.text.trim();
    if (q.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final hits = await widget.api.knowledgeSearch(q);
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _searching = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _error = _AiKnowledgePanelState._kbError(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _error = 'Could not search the knowledge base.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hits = _hits;
    return AppSideSheetScaffold(
      title: 'Test knowledge',
      onClose: () => Navigator.of(context).pop(),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: AppTextField(
                    key: const ValueKey('ai-knowledge-test-query'),
                    controller: _query,
                    label: 'Ask like a customer',
                    hint: 'What is the deduction for late coming?',
                    icon: Icons.search_rounded,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                AppButton(
                  key: const ValueKey('ai-knowledge-test-run'),
                  label: 'Search',
                  icon: Icons.manage_search_rounded,
                  loading: _searching,
                  onPressed: _searching ? null : _search,
                ),
              ],
            ),
          ),
          Expanded(
            child: _error != null
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                    ),
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        color: AppColors.errorInk,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                : hits == null
                ? const EmptyState(
                    embedded: true,
                    title: 'See what the agent would read',
                    message:
                        'Type a question a customer might ask. The passages below are exactly what the agent receives.',
                  )
                : hits.isEmpty
                ? const EmptyState(
                    embedded: true,
                    title: 'Nothing matched',
                    message:
                        'No source covers that question yet — add the policy, price list or FAQ that answers it.',
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      0,
                      AppSpacing.lg,
                      AppSpacing.lg,
                    ),
                    itemCount: hits.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (context, i) {
                      final h = hits[i];
                      return Container(
                        padding: const EdgeInsets.all(AppSpacing.md),
                        decoration: BoxDecoration(
                          color: colors.surfaceElevated,
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Border.all(color: colors.softBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.description_outlined,
                                  size: 16,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Expanded(
                                  child: Text(
                                    h.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                AppChip(
                                  label: '#${i + 1}',
                                  dense: true,
                                  variant: i == 0
                                      ? AppChipVariant.success
                                      : AppChipVariant.neutral,
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              h.text,
                              maxLines: 6,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Uploads knowledge files straight to the PRIVATE bucket using the presigned PUT (bare http
/// client — the presigned URL carries its own auth). Shared with [AiAgentApi.knowledgeUploadFile].
Future<void> putPresigned(
  String uploadUrl,
  Uint8List bytes,
  String contentType,
) async {
  final put = await http.put(
    Uri.parse(uploadUrl),
    headers: {'Content-Type': contentType},
    body: bytes,
  );
  if (put.statusCode < 200 || put.statusCode >= 300) {
    throw Exception('Upload to storage failed (${put.statusCode}).');
  }
}
