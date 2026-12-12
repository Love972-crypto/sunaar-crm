import 'dart:async';
import 'dart:convert';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:xml/xml.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/customer.dart';
import '../../models/whatsapp_broadcast.dart';
import '../../models/whatsapp_template.dart';
import '../../services/customer_api.dart';
import '../../services/whatsapp_broadcast_api.dart';
import '../../services/whatsapp_connect_api.dart';
import '../../services/whatsapp_template_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart' show showAttendanceDateRangeDialog;
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/whatsapp_campaign_widgets.dart';
import 'app_shell.dart';

/// The page body's own box, so a test can read the band gutter it was
/// given rather than its position on screen (`D-395`).
const Key broadcastsBodyKey = ValueKey<String>('broadcastsbody-body');

class WhatsAppBroadcastPage extends StatefulWidget {
  const WhatsAppBroadcastPage({super.key});

  @override
  State<WhatsAppBroadcastPage> createState() => _WhatsAppBroadcastPageState();
}

class _WhatsAppBroadcastPageState extends State<WhatsAppBroadcastPage> {
  final _search = TextEditingController();
  final _historySearchController = TextEditingController();
  final _uploadedNumbers = TextEditingController();
  final _campaignName = TextEditingController();
  final _historyTableController = PagedListController();
  final Set<String> _selected = {};

  List<WhatsAppTemplate> _templates = const [];
  List<Customer> _customers = const [];
  List<WhatsAppBroadcastJob> _jobs = const [];
  List<WhatsAppBroadcastTemplateOption> _historyTemplateOptions = const [];
  WhatsAppBroadcastMetrics _metrics = WhatsAppBroadcastMetrics.empty();
  WaConnection? _connection;
  WhatsAppTemplate? _template;
  Timer? _jobTimer;
  Timer? _customerSearchDebounce;
  Timer? _historySearchDebounce;
  String _stage = 'all';
  String _audienceSource = 'crm';
  String _messageType = 'transactional';
  String _historySearch = '';
  String? _historyTemplate;
  String? _historyStatus;
  String? _requestedTemplateId;
  String? _newJobId;
  late DateTime _fromDate;
  late DateTime _toDate;
  int _step = 0;
  WhatsAppAudiencePreflight? _preflight;
  bool _preflightLoading = false;
  int _preflightSeq = 0;
  int _customerPage = 1;
  int _customerTotal = 0;
  int _historyPage = 1;
  int _historyTotal = 0;
  int _historyRequestGeneration = 0;
  bool _customerHasMore = false;
  bool _loading = true;
  bool _loadingCustomers = false;
  bool _loadingMoreCustomers = false;
  bool _loadingMoreJobs = false;
  bool _creating = false;
  bool _exporting = false;
  bool _importingRecipients = false;
  bool _uploadConsent = false;
  String? _uploadFileName;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _fromDate = DateTime(now.year, now.month, 1);
    _toDate = DateTime(now.year, now.month, now.day);
    _load();
    _jobTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _loadJobs(silent: true),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_requestedTemplateId != null) return;
    try {
      _requestedTemplateId = GoRouterState.of(
        context,
      ).uri.queryParameters['template'];
    } on GoError {
      // Widget tests and embedders may host this page without GoRouter.
    }
  }

  @override
  void dispose() {
    _jobTimer?.cancel();
    _customerSearchDebounce?.cancel();
    _historySearchDebounce?.cancel();
    _search.dispose();
    _historySearchController.dispose();
    _uploadedNumbers.dispose();
    _campaignName.dispose();
    _historyTableController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final broadcastApi = context.read<WhatsAppBroadcastApi>();
      final historyGeneration = ++_historyRequestGeneration;
      final results = await Future.wait([
        context.read<WhatsAppTemplateApi>().list(),
        context.read<CustomerApi>().list(limit: 50),
        broadcastApi.listPage(
          limit: 50,
          from: _fromDate,
          to: _toDate,
          search: _historySearch,
          template: _historyTemplate,
          status: _historyStatus,
        ),
        broadcastApi.filterOptions(),
        broadcastApi.metrics(from: _fromDate, to: _toDate),
        _loadConnectionOrNull(),
      ]);
      if (!mounted) return;
      final templates = (results[0] as List<WhatsAppTemplate>)
          .where((t) => t.status == WaTemplateStatus.approved)
          .toList();
      final customerPage = results[1] as CustomerPage;
      final requested = _requestedTemplateId;
      final requestedTemplate = requested == null
          ? null
          : templates.where((t) => t.id == requested).firstOrNull;
      setState(() {
        _templates = templates;
        _template = templates.isEmpty
            ? null
            : (requestedTemplate ?? _template ?? templates.first);
        _messageType = _inferredMessageType(_template);
        _customers = customerPage.items;
        _customerPage = customerPage.page;
        _customerTotal = customerPage.total;
        _customerHasMore = customerPage.hasMore;
        final history = results[2] as WhatsAppBroadcastJobPage;
        if (historyGeneration == _historyRequestGeneration) {
          _jobs = history.items;
          _historyPage = history.page;
          _historyTotal = history.total;
        }
        _historyTemplateOptions =
            results[3] as List<WhatsAppBroadcastTemplateOption>;
        _metrics = results[4] as WhatsAppBroadcastMetrics;
        _connection = results[5] as WaConnection?;
        _loading = false;
      });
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
        _error = 'Could not load WhatsApp campaigns.';
      });
    }
  }

  Future<WaConnection?> _loadConnectionOrNull() async {
    try {
      return await context.read<WhatsAppConnectApi>().get();
    } catch (_) {
      // Campaign history and draft recovery must remain available when the
      // connection status probe is temporarily unavailable. Launch stays
      // disabled and the backend performs the authoritative preflight.
      return null;
    }
  }

  Future<void> _loadCustomers({bool append = false}) async {
    if (_loadingCustomers || _loadingMoreCustomers) return;
    setState(() {
      if (append) {
        _loadingMoreCustomers = true;
      } else {
        _loadingCustomers = true;
      }
    });
    try {
      final page = await context.read<CustomerApi>().list(
        stage: _stage == 'all' ? null : _stage,
        search: _search.text.trim().isEmpty ? null : _search.text.trim(),
        page: append ? _customerPage + 1 : 1,
        limit: 50,
      );
      if (!mounted) return;
      setState(() {
        if (append) {
          final ids = _customers.map((c) => c.id).toSet();
          _customers = [
            ..._customers,
            for (final customer in page.items)
              if (!ids.contains(customer.id)) customer,
          ];
        } else {
          _customers = page.items;
        }
        _customerPage = page.page;
        _customerTotal = page.total;
        _customerHasMore = page.hasMore;
        _loadingCustomers = false;
        _loadingMoreCustomers = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingCustomers = false;
        _loadingMoreCustomers = false;
      });
      AppSnack.error(context, 'Could not load leads.');
    }
  }

  Future<void> _loadMoreCustomers() => _loadCustomers(append: true);

  Future<void> _loadJobs({bool silent = false}) async {
    try {
      final api = context.read<WhatsAppBroadcastApi>();
      final preserveExpandedHistory = silent && _historyPage > 1;
      final historyGeneration = preserveExpandedHistory
          ? _historyRequestGeneration
          : ++_historyRequestGeneration;
      final results = await Future.wait([
        preserveExpandedHistory
            ? Future<WhatsAppBroadcastJobPage?>.value(null)
            : api.listPage(
                limit: 50,
                from: _fromDate,
                to: _toDate,
                search: _historySearch,
                template: _historyTemplate,
                status: _historyStatus,
              ),
        api.metrics(from: _fromDate, to: _toDate),
        silent
            ? Future<List<WhatsAppBroadcastTemplateOption>?>.value(null)
            : api.filterOptions(),
      ]);
      if (!mounted) return;
      setState(() {
        final history = results[0] as WhatsAppBroadcastJobPage?;
        if (history != null && historyGeneration == _historyRequestGeneration) {
          _jobs = history.items;
          _historyPage = history.page;
          _historyTotal = history.total;
          _loadingMoreJobs = false;
        }
        _metrics = results[1] as WhatsAppBroadcastMetrics;
        final options = results[2] as List<WhatsAppBroadcastTemplateOption>?;
        if (options != null) _historyTemplateOptions = options;
      });
      _historyTableController.refresh();
    } catch (_) {
      if (!silent && mounted) {
        AppSnack.error(context, 'Could not refresh campaigns.');
      }
    }
  }

  Future<void> _loadMoreJobs() async {
    if (_loadingMoreJobs || _jobs.length >= _historyTotal) return;
    final generation = _historyRequestGeneration;
    setState(() => _loadingMoreJobs = true);
    try {
      final history = await context.read<WhatsAppBroadcastApi>().listPage(
        page: _historyPage + 1,
        limit: 50,
        from: _fromDate,
        to: _toDate,
        search: _historySearch,
        template: _historyTemplate,
        status: _historyStatus,
      );
      if (!mounted || generation != _historyRequestGeneration) return;
      setState(() {
        final known = _jobs.map((job) => job.id).toSet();
        _jobs = [..._jobs, ...history.items.where((job) => known.add(job.id))];
        _historyPage = history.page;
        _historyTotal = history.total;
        _loadingMoreJobs = false;
      });
    } catch (_) {
      if (!mounted || generation != _historyRequestGeneration) return;
      setState(() => _loadingMoreJobs = false);
      AppSnack.error(context, 'Could not load more campaign history.');
    }
  }

  Future<void> _reloadHistoryList() async {
    final generation = ++_historyRequestGeneration;
    if (mounted) setState(() => _loadingMoreJobs = false);
    try {
      final history = await context.read<WhatsAppBroadcastApi>().listPage(
        page: 1,
        limit: 50,
        from: _fromDate,
        to: _toDate,
        search: _historySearch,
        template: _historyTemplate,
        status: _historyStatus,
      );
      if (!mounted || generation != _historyRequestGeneration) return;
      setState(() {
        _jobs = history.items;
        _historyPage = history.page;
        _historyTotal = history.total;
      });
    } catch (_) {
      if (!mounted || generation != _historyRequestGeneration) return;
      AppSnack.error(context, 'Could not refresh campaign history.');
    }
  }

  void _reloadCompactHistory() {
    if (context.useDataTable) {
      // Invalidate an in-flight timer refresh so its previous desktop scope
      // cannot briefly overwrite the exact total for the new table query.
      _historyRequestGeneration += 1;
      return;
    }
    unawaited(_reloadHistoryList());
  }

  void _onHistorySearchChanged(String value) {
    _historySearchDebounce?.cancel();
    _historySearchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final next = value.trim();
      if (next == _historySearch) return;
      setState(() => _historySearch = next);
      _reloadCompactHistory();
    });
  }

  void _setHistoryTemplate(String? value) {
    if (value == _historyTemplate) return;
    setState(() => _historyTemplate = value);
    _reloadCompactHistory();
  }

  void _setHistoryStatus(String? value) {
    if (value == _historyStatus) return;
    setState(() => _historyStatus = value);
    _reloadCompactHistory();
  }

  bool get _historyHasOptionalConstraints =>
      _historySearch.isNotEmpty ||
      _historyTemplate != null ||
      _historyStatus != null;

  void _clearHistorySearchAndFilters() {
    if (!_historyHasOptionalConstraints &&
        _historySearchController.text.isEmpty) {
      return;
    }
    _historySearchDebounce?.cancel();
    _historySearchController.clear();
    setState(() {
      _historySearch = '';
      _historyTemplate = null;
      _historyStatus = null;
    });
    _reloadCompactHistory();
  }

  Future<void> _pickRange() async {
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      initialRange: DateTimeRange(start: _fromDate, end: _toDate),
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime.now(),
      title: 'Campaign report range',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _fromDate = _dateOnly(picked.start);
      _toDate = _dateOnly(picked.end);
    });
    await _loadJobs();
  }

  List<FilterSpec> _historyFilterSpecs() => [
    FilterSpec(
      label: 'Template',
      allLabel: 'All templates',
      icon: Icons.description_outlined,
      value: _historyTemplate,
      options: [
        for (final option in _historyTemplateOptions)
          AppSearchableItem<String?>(option.value, option.label),
      ],
      onChanged: _setHistoryTemplate,
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.rule_rounded,
      value: _historyStatus,
      options: const [
        AppSearchableItem<String?>('queued', 'Queued'),
        AppSearchableItem<String?>('running', 'Sending'),
        AppSearchableItem<String?>('completed', 'Processing complete'),
        AppSearchableItem<String?>('failed', 'Processing failed'),
        AppSearchableItem<String?>('cancelled', 'Cancelled'),
      ],
      onChanged: _setHistoryStatus,
    ),
    _historyDateFilterSpec(),
  ];

  FilterSpec _historyDateFilterSpec() => FilterSpec(
    label: 'Created',
    allLabel: _rangeLabel,
    icon: Icons.date_range_rounded,
    value: 'current',
    clearable: false,
    options: [
      AppSearchableItem<String?>('current', _rangeLabel),
      const AppSearchableItem<String?>('today', 'Today'),
      const AppSearchableItem<String?>('last7', 'Last 7 days'),
      const AppSearchableItem<String?>('last30', 'Last 30 days'),
      const AppSearchableItem<String?>('choose', 'Choose another range...'),
    ],
    onChanged: _applyHistoryDateFilter,
  );

  Future<void> _applyHistoryDateFilter(String? value) async {
    if (value == null || value == 'current') return;
    if (value == 'choose') {
      await _pickRange();
      return;
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = switch (value) {
      'today' => today,
      'last7' => today.subtract(const Duration(days: 6)),
      'last30' => today.subtract(const Duration(days: 29)),
      _ => _fromDate,
    };
    setState(() {
      _fromDate = start;
      _toDate = today;
    });
    await _loadJobs();
  }

  Future<void> _exportCsv() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await context.read<WhatsAppBroadcastApi>().exportCsv(
        from: _fromDate,
        to: _toDate,
        search: _historySearch,
        template: _historyTemplate,
        status: _historyStatus,
      );
      await saveBytes(
        name: 'whatsapp-campaigns-${_ymd(_fromDate)}-to-${_ymd(_toDate)}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        'Campaign report downloaded.',
        title: 'Downloaded',
      );
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not download report.');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _create() async {
    final template = _template;
    if (_creating) return;
    if (template == null) {
      AppSnack.warning(context, 'No approved template selected.');
      return;
    }
    final uploaded = _parseUploadedRecipients();
    if (_selected.isEmpty && uploaded.isEmpty) {
      AppSnack.warning(context, 'Select leads or add uploaded numbers.');
      return;
    }
    if (uploaded.isNotEmpty && !_uploadConsent) {
      AppSnack.warning(
        context,
        'Confirm WhatsApp consent before launching this campaign.',
      );
      return;
    }
    setState(() => _creating = true);
    try {
      final job = await context.read<WhatsAppBroadcastApi>().create(
        templateId: template.id,
        messageType: _messageType,
        campaignName: _campaignName.text,
        customerIds: _selected.toList(),
        uploadedRecipients: uploaded,
        confirmConsent: _uploadConsent,
      );
      if (!mounted) return;
      setState(() {
        _selected.clear();
        _uploadedNumbers.clear();
        _campaignName.clear();
        _uploadConsent = false;
        _uploadFileName = null;
        _creating = false;
        _newJobId = job.id;
        _step = 3;
      });
      AppSnack.success(context, 'Campaign queued.', title: 'Queued');
      await _loadJobs();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      AppSnack.error(context, _err(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _creating = false);
      AppSnack.error(context, 'Could not queue campaign.');
    }
  }

  Future<void> _cancelJob(WhatsAppBroadcastJob job) async {
    try {
      await context.read<WhatsAppBroadcastApi>().cancel(job.id);
      if (!mounted) return;
      AppSnack.success(context, 'Campaign cancelled.', title: 'Cancelled');
      await _loadJobs();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not cancel this campaign.');
    }
  }

  Future<void> _deleteJob(WhatsAppBroadcastJob job) async {
    final api = context.read<WhatsAppBroadcastApi>();
    final confirmation = await showAppConfirm(
      context,
      title: 'Delete campaign?',
      message:
          '"${job.displayName}" will be removed from your campaign history. '
          'The messages already sent are kept in the conversations. This cannot be undone.',
      confirmLabel: 'Delete',
      danger: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmation.confirmed) return;
    try {
      await api.delete(job.id);
      if (!mounted) return;
      AppSnack.success(context, 'Campaign deleted.', title: 'Deleted');
      await _loadJobs();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not delete this campaign.');
    }
  }

  Future<void> _downloadRecipientTemplate() async {
    final rows = const [
      ['phone', 'name'],
      ['919876543210', 'Ravi Kumar'],
      ['919123456789', 'Priya Sharma'],
    ];
    final csv = rows.map((row) => row.map(_csvCell).join(',')).join('\n');
    await saveBytes(
      name: 'whatsapp-recipient-template',
      bytes: Uint8List.fromList(utf8.encode(csv)),
      ext: 'csv',
      mime: 'text/csv',
    );
    if (!mounted) return;
    AppSnack.success(
      context,
      'Template downloaded. Fill phone and name, then upload it here.',
      title: 'Downloaded',
    );
  }

  Future<void> _pickRecipientFile() async {
    if (_importingRecipients) return;
    const group = XTypeGroup(
      label: 'Recipient files',
      extensions: ['csv', 'xlsx'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return;
    setState(() => _importingRecipients = true);
    try {
      final bytes = await file.readAsBytes();
      final name = file.name;
      final rows = name.toLowerCase().endsWith('.xlsx')
          ? _parseXlsxRecipients(bytes)
          : _parseCsvRecipients(utf8.decode(bytes, allowMalformed: true));
      if (rows.isEmpty) {
        throw const FormatException('No recipients found.');
      }
      final existing = _parseUploadedRecipients();
      final merged = _mergeRecipients([...existing, ...rows]);
      if (!mounted) return;
      setState(() {
        _uploadedNumbers.text = _recipientsToText(merged);
        _uploadFileName = name;
        _importingRecipients = false;
      });
      AppSnack.success(
        context,
        '${rows.length} recipients imported.',
        title: 'Uploaded',
      );
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() => _importingRecipients = false);
      AppSnack.error(context, e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _importingRecipients = false);
      AppSnack.error(context, 'Could not read this file.');
    }
  }

  List<WhatsAppUploadedRecipient> _parseUploadedRecipients() {
    return _recipientsFromTable(
      _parseCsvTable(_uploadedNumbers.text.replaceAll(';', '\n')),
    );
  }

  List<WhatsAppUploadedRecipient> _parseCsvRecipients(String text) {
    final table = _parseCsvTable(text);
    return _recipientsFromTable(table);
  }

  List<WhatsAppUploadedRecipient> _parseXlsxRecipients(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final sheet = archive.findFile('xl/worksheets/sheet1.xml');
    if (sheet == null) {
      throw const FormatException('Excel file has no first sheet.');
    }
    final shared = _xlsxSharedStrings(archive);
    final doc = XmlDocument.parse(_archiveText(sheet));
    final table = <List<String>>[];
    for (final row in doc.findAllElements('row', namespaceUri: '*')) {
      final values = <int, String>{};
      var maxIndex = -1;
      for (final cell in row.findElements('c', namespaceUri: '*')) {
        final ref = cell.getAttribute('r') ?? '';
        final index = _columnIndex(ref);
        if (index < 0) continue;
        maxIndex = index > maxIndex ? index : maxIndex;
        values[index] = _xlsxCellValue(cell, shared);
      }
      if (maxIndex < 0) continue;
      table.add(List.generate(maxIndex + 1, (i) => values[i] ?? ''));
    }
    return _recipientsFromTable(table);
  }

  List<String> _xlsxSharedStrings(Archive archive) {
    final file = archive.findFile('xl/sharedStrings.xml');
    if (file == null) return const [];
    final doc = XmlDocument.parse(_archiveText(file));
    return doc
        .findAllElements('si', namespaceUri: '*')
        .map(
          (si) => si
              .findAllElements('t', namespaceUri: '*')
              .map((t) => t.innerText)
              .join(),
        )
        .toList();
  }

  String _xlsxCellValue(XmlElement cell, List<String> shared) {
    final type = cell.getAttribute('t');
    if (type == 'inlineStr') {
      return cell
          .findAllElements('t', namespaceUri: '*')
          .map((t) => t.innerText)
          .join()
          .trim();
    }
    final raw = cell
        .findElements('v', namespaceUri: '*')
        .firstOrNull
        ?.innerText;
    if (raw == null) return '';
    if (type == 's') {
      final index = int.tryParse(raw.trim());
      if (index == null || index < 0 || index >= shared.length) return '';
      return shared[index].trim();
    }
    return raw.trim();
  }

  List<WhatsAppUploadedRecipient> _recipientsFromTable(
    List<List<String>> table,
  ) {
    final rows = table
        .where((row) => row.any((cell) => cell.trim().isNotEmpty))
        .toList();
    if (rows.isEmpty) return const [];

    final first = rows.first.map((c) => c.trim().toLowerCase()).toList();
    final hasHeader = first.any(
      (c) => {
        'phone',
        'mobile',
        'number',
        'phone_e164',
        'whatsapp',
        'whatsapp_number',
      }.contains(c),
    );
    final phoneIndex = hasHeader
        ? first.indexWhere(
            (c) => {
              'phone',
              'mobile',
              'number',
              'phone_e164',
              'whatsapp',
              'whatsapp_number',
            }.contains(c),
          )
        : 0;
    final nameIndex = hasHeader
        ? first.indexWhere(
            (c) => {'name', 'customer_name', 'full_name'}.contains(c),
          )
        : 1;

    final body = hasHeader ? rows.skip(1) : rows;
    final recipients = <WhatsAppUploadedRecipient>[];
    for (final row in body) {
      if (phoneIndex < 0 || phoneIndex >= row.length) continue;
      final phone = row[phoneIndex].trim();
      if (phone.isEmpty) continue;
      final name = nameIndex >= 0 && nameIndex < row.length
          ? row[nameIndex].trim()
          : '';
      recipients.add(
        WhatsAppUploadedRecipient(
          phone: phone,
          name: name.isEmpty ? null : name,
        ),
      );
    }
    return _mergeRecipients(recipients);
  }

  List<List<String>> _parseCsvTable(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;

    void finishCell() {
      row.add(cell.toString().trim());
      cell.clear();
    }

    void finishRow() {
      finishCell();
      if (row.any((value) => value.isNotEmpty)) rows.add(row);
      row = <String>[];
    }

    for (var i = 0; i < text.length; i += 1) {
      final ch = text[i];
      if (ch == '"') {
        if (quoted && i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i += 1;
        } else {
          quoted = !quoted;
        }
      } else if ((ch == ',' || ch == '\t') && !quoted) {
        finishCell();
      } else if ((ch == '\n' || ch == '\r') && !quoted) {
        if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') {
          i += 1;
        }
        finishRow();
      } else {
        cell.write(ch);
      }
    }
    if (cell.isNotEmpty || row.isNotEmpty) finishRow();
    return rows;
  }

  List<WhatsAppUploadedRecipient> _mergeRecipients(
    List<WhatsAppUploadedRecipient> rows,
  ) {
    final seen = <String>{};
    final merged = <WhatsAppUploadedRecipient>[];
    for (final row in rows) {
      final key = row.phone.replaceAll(RegExp(r'\D'), '');
      if (key.isEmpty || seen.contains(key)) continue;
      seen.add(key);
      merged.add(row);
    }
    return merged;
  }

  String _recipientsToText(List<WhatsAppUploadedRecipient> rows) {
    return rows
        .map((row) {
          final name = row.name?.trim() ?? '';
          return name.isEmpty ? row.phone : '${row.phone}, $name';
        })
        .join('\n');
  }

  String _err(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final detail = data is Map ? data['detail']?.toString() : null;
    final message = data is Map ? data['message']?.toString() : null;
    if (code == 'not_migrated') return 'Bulk send tables are not migrated yet.';
    if (code == 'template_not_approved') {
      return 'This template is not approved yet.';
    }
    if (code == 'template_variables_not_mapped') {
      return 'Map template variables first: ${detail ?? ''}'.trim();
    }
    if (code == 'template_category_message_type_mismatch') {
      return detail ?? 'Template category and message type do not match.';
    }
    if (code == 'recipients_required') {
      return 'Select leads or upload numbers before launching.';
    }
    if (code == 'too_many_recipients') {
      return 'Maximum 500 recipients allowed in one campaign.';
    }
    if (code == 'invalid_uploaded_recipients') {
      return 'Some uploaded numbers are invalid.';
    }
    if (code == 'consent_required') {
      return 'Consent confirmation is required for these recipients.';
    }
    if (code == 'plan_limit_reached') {
      return 'Your lead limit is reached. Upgrade or remove a few uploaded numbers.';
    }
    if (code == 'no_customers') {
      return 'No active leads were found for this send.';
    }
    if (code == 'too_many_requests') {
      return 'Too many launch attempts. Please wait a minute and try again.';
    }
    if (code == 'forbidden') return 'Only admins can use WhatsApp campaigns.';
    if (code == 'internal_error' && message != null && message.isNotEmpty) {
      return 'Campaign failed before queueing: $message';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend.';
    }
    return detail ?? message ?? 'Could not queue campaign.';
  }

  String _inferredMessageType(WhatsAppTemplate? t) =>
      t?.category.toUpperCase() == 'MARKETING' ? 'promo' : 'transactional';

  bool get _allVisibleSelected =>
      _customers.isNotEmpty &&
      _customers.every((c) => _selected.contains(c.id));

  void _toggleAllVisible() {
    setState(() {
      if (_allVisibleSelected) {
        for (final c in _customers) {
          _selected.remove(c.id);
        }
      } else {
        final remaining = 500 - _selected.length;
        for (final c
            in _customers
                .where((customer) => !_selected.contains(customer.id))
                .take(remaining)) {
          _selected.add(c.id);
        }
      }
    });
    if (_selected.length == 500 && !_allVisibleSelected) {
      AppSnack.warning(context, 'A campaign can include up to 500 recipients.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final compactFilters = _step == 0 && _audienceSource == 'crm'
        ? _filterSpecs()
        : _step == 3
        ? _historyFilterSpecs()
        : const <FilterSpec>[];
    return AppShell(
      activeNav: 'whatsapp-broadcasts',
      floatingActionButton:
          context.useCompactDataFilters &&
              !_loading &&
              _error == null &&
              compactFilters.isNotEmpty
          ? FilterFab(
              filters: compactFilters,
              onClearAll: _step == 0
                  ? _clearFilters
                  : _historyHasOptionalConstraints
                  ? _clearHistorySearchAndFilters
                  : null,
              heroTag: 'whatsapp-broadcasts-filter-fab',
            )
          : null,
      // On a phone the lead Stage filter lives behind a floating Filters button
      // instead of stacking inline in the campaign form. Inline on desktop.
      child: _workspaceBody(),
      // Standard page chrome: a FIXED header (PageHeaderRow at pageHeaderPadding,
      // like Call report) above the scrolling body — not a card inside the scroll.
    );
  }

  Widget _workspaceBody() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading campaigns...');
    }
    if (_error != null) {
      return AppErrorState(
        title: 'Could not load WhatsApp campaigns',
        message: _error!,
        onRetry: _load,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 1120;
          return ListView(
            key: broadcastsBodyKey,
            physics: const AlwaysScrollableScrollPhysics(),
            // `58:677` pads 28/24, `66:1581` pads 20/24 with **92** reserved
            // below for the filter FAB and `600:19091` pads 16/14 with **80**.
            // The flat 112 was larger than any of the three.
            padding: EdgeInsets.fromLTRB(
              _gutterX,
              _padY,
              _gutterX,
              switch (_band) {
                'mobile' => AnvComponentGeometry.workBroadcastFabMobile,
                'tablet' => AnvComponentGeometry.workBroadcastFabTablet,
                _ => _padY,
              },
            ),
            children: [
              _workspaceHeader(),
              const SizedBox(height: AppSpacing.lg),
              WhatsAppCampaignOutcomeSummary(metrics: _metrics),
              const SizedBox(height: AppSpacing.lg),
              WhatsAppCampaignStepStrip(
                items: [
                  WhatsAppCampaignStepItem(
                    label: 'Audience',
                    icon: Icons.groups_2_outlined,
                    summary: _audienceSummary,
                  ),
                  WhatsAppCampaignStepItem(
                    label: 'Template',
                    icon: Icons.article_outlined,
                    summary: _templateSummary,
                  ),
                  WhatsAppCampaignStepItem(
                    label: 'Review',
                    icon: Icons.fact_check_outlined,
                    summary: _reviewSummary,
                  ),
                  WhatsAppCampaignStepItem(
                    label: 'History',
                    icon: Icons.analytics_outlined,
                    summary: _metrics.totalJobs == 1
                        ? '1 campaign'
                        : '${_metrics.totalJobs} campaigns',
                  ),
                ],
                currentIndex: _step,
                onChanged: _goToStep,
              ),
              const SizedBox(height: AppSpacing.lg),
              if (wide && _step < 3)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 7, child: _workspaceActiveStep()),
                    const SizedBox(width: AppSpacing.lg),
                    Expanded(flex: 5, child: _historyWorkspace(preview: true)),
                  ],
                )
              else
                _workspaceActiveStep(),
            ],
          );
        },
      ),
    );
  }

  // What each step currently holds — read by the progress rail, so the workspace never makes an
  // admin open a step to remember what is in it.
  String get _audienceSummary {
    final total = _selected.length + _parseUploadedRecipients().length;
    if (total == 0) return 'Nobody chosen yet';
    return total == 1 ? '1 recipient' : '$total recipients';
  }

  String get _templateSummary {
    final template = _template;
    if (template == null) return 'Not chosen yet';
    final type = _messageType == 'promo' ? 'Marketing' : 'Utility';
    return '${template.name} · $type';
  }

  String get _reviewSummary {
    final total = _selected.length + _parseUploadedRecipients().length;
    if (_connection?.connected != true) return 'WhatsApp not connected';
    if (total == 0) return 'Waiting for an audience';
    if (_template == null) return 'Waiting for a template';
    final pf = _preflight;
    if (pf != null && _messageType == 'promo' && pf.neverEngaged > 0) {
      return '${pf.neverEngaged} may not receive it';
    }
    return 'Ready to launch';
  }

  String get _band => anvBandFor(MediaQuery.sizeOf(context).width).name;

  /// The Work zone's house gutter — 28 / 20 / 16. Lead inbox, Customer 360,
  /// Sales overview, Pipeline and all four of this decision's surfaces carry
  /// it; only the Team registries (24 at tablet) and Employees (20 at desktop)
  /// genuinely differ (`D-395`).
  double get _gutterX => switch (_band) {
    'mobile' => AnvComponentGeometry.workPadXMobile,
    'tablet' => AnvComponentGeometry.workPadXTablet,
    _ => AnvComponentGeometry.workPadXDesktop,
  };

  double get _padY => _band == 'mobile'
      ? AnvComponentGeometry.workPadYMobile
      : AnvComponentGeometry.workPadYDesktop;

  Widget _workspaceHeader() {
    final title = Text(
      'WhatsApp campaigns',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: context.colors.textPrimary,
        fontSize: context.pageTitleSize,
        fontWeight: FontWeight.w800,
      ),
    );
    return PageHeaderRow(
      title: title,
      actions: [
        AppButton(
          label: 'Page guide',
          icon: Icons.help_outline_rounded,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: context.isCompact,
          onPressed: () => showWhatsAppCampaignGuide(context),
        ),
        if (_step != 3)
          AppButton(
            label: _rangeLabel,
            icon: Icons.date_range_rounded,
            variant: AppButtonVariant.secondary,
            forceIconOnly: context.isCompact,
            onPressed: _pickRange,
          ),
        if (!(_step == 3 && context.useDataTable)) ...[
          AppButton(
            label: _exporting ? 'Preparing...' : 'Download report',
            icon: Icons.download_rounded,
            variant: AppButtonVariant.secondary,
            loading: _exporting,
            forceIconOnly: context.isCompact,
            onPressed: _exporting ? null : _exportCsv,
          ),
          AppButton(
            label: 'Refresh',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: _loadJobs,
          ),
        ],
      ],
    );
  }

  Widget _workspaceActiveStep() => switch (_step) {
    0 => _audienceStep(),
    1 => _templateStep(),
    2 => _reviewStep(),
    _ => _historyWorkspace(),
  };

  Widget _audienceStep() {
    final uploadedCount = _parseUploadedRecipients().length;
    return FormSection(
      title: 'Choose audience',
      icon: Icons.groups_2_outlined,
      children: [
        AppSearchableSelect<String>(
          value: _audienceSource,
          label: 'Audience source',
          icon: Icons.source_outlined,
          items: [
            AppSearchableItem(
              'crm',
              'CRM leads (${_selected.length} selected)',
              searchText: 'crm leads customers',
            ),
            AppSearchableItem(
              'upload',
              'Upload numbers ($uploadedCount ready)',
              searchText: 'csv xlsx upload numbers',
            ),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _audienceSource = value);
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        if (_audienceSource == 'crm')
          _crmAudiencePicker()
        else
          _uploadAudience(),
        const SizedBox(height: AppSpacing.lg),
        _stepActions(
          primaryLabel: 'Continue to template',
          primaryIcon: Icons.arrow_forward_rounded,
          primaryEnabled: _selected.isNotEmpty || uploadedCount > 0,
          onPrimary: () => _goToStep(1),
        ),
      ],
    );
  }

  Widget _crmAudiencePicker() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilterToolbar(
          searchController: _search,
          searchHint: 'Search leads by name or phone...',
          onSearchChanged: (_) {
            _customerSearchDebounce?.cancel();
            _customerSearchDebounce = Timer(
              const Duration(milliseconds: 350),
              _loadCustomers,
            );
          },
          filters: _filterSpecs(),
          onClearAll: _clearFilters,
          externalCompactFilterTrigger: true,
          actions: [
            AppButton(
              label: 'Refresh leads',
              icon: Icons.refresh_rounded,
              variant: AppButtonVariant.secondary,
              loading: _loadingCustomers,
              forceIconOnly: true,
              onPressed: _loadingCustomers ? null : _loadCustomers,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Material(
          clipBehavior: Clip.antiAlias,
          color: context.colors.surfaceMuted,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(color: context.colors.softBorder),
          ),
          child: Column(
            children: [
              ListTile(
                dense: true,
                leading: Checkbox(
                  value: _allVisibleSelected,
                  onChanged: (_) => _toggleAllVisible(),
                ),
                title: Text(
                  '${_selected.length} selected',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                subtitle: Text(
                  '${_customers.length} loaded of $_customerTotal matching leads',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
                trailing: const AppChip(label: 'Max 500', dense: true),
                onTap: _toggleAllVisible,
              ),
              Divider(height: 1, color: context.colors.softBorder),
              if (_loadingCustomers && _customers.isEmpty)
                const SizedBox(
                  height: 180,
                  child: BrandLoadingView(message: 'Loading leads...'),
                )
              else if (_customers.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(AppSpacing.xl),
                  child: EmptyState(
                    title: 'No matching leads',
                    message: 'Change the search or stage filter.',
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _customers.length + (_customerHasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == _customers.length) {
                        return Padding(
                          padding: const EdgeInsets.all(AppSpacing.sm),
                          child: AppButton(
                            label: _loadingMoreCustomers
                                ? 'Loading more...'
                                : 'Load more leads',
                            icon: Icons.expand_more_rounded,
                            variant: AppButtonVariant.tertiary,
                            fullWidth: true,
                            loading: _loadingMoreCustomers,
                            onPressed: _loadingMoreCustomers
                                ? null
                                : _loadMoreCustomers,
                          ),
                        );
                      }
                      return _workspaceCustomerRow(_customers[index]);
                    },
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _workspaceCustomerRow(Customer customer) {
    final selected = _selected.contains(customer.id);
    return CheckboxListTile(
      value: selected,
      controlAffinity: ListTileControlAffinity.leading,
      dense: true,
      onChanged: (value) {
        if (value == true && _selected.length >= 500) {
          AppSnack.warning(
            context,
            'A campaign can include up to 500 recipients.',
          );
          return;
        }
        setState(() {
          if (value == true) {
            _selected.add(customer.id);
          } else {
            _selected.remove(customer.id);
          }
        });
      },
      title: Text(
        customer.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.colors.textPrimary,
          fontWeight: FontWeight.w700,
        ),
      ),
      subtitle: Text(
        [customer.phone, customer.city]
            .where((value) => value != null && value.trim().isNotEmpty)
            .join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: context.colors.textSecondary, fontSize: 11.5),
      ),
    );
  }

  Widget _uploadAudience() {
    final uploaded = _parseUploadedRecipients();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            AppButton(
              label: 'Download upload template',
              icon: Icons.download_rounded,
              variant: AppButtonVariant.secondary,
              onPressed: _downloadRecipientTemplate,
            ),
            AppButton(
              label: _importingRecipients ? 'Uploading...' : 'Upload CSV/XLSX',
              icon: Icons.upload_file_rounded,
              variant: AppButtonVariant.secondary,
              loading: _importingRecipients,
              onPressed: _importingRecipients ? null : _pickRecipientFile,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _uploadedNumbers,
          label: 'Phone numbers',
          hint: 'One row per recipient: phone or phone, name',
          icon: Icons.upload_file_rounded,
          maxLines: 7,
          alignLabelWithHint: true,
          onChanged: (_) => setState(() {}),
        ),
        if (_uploadFileName != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: AppChip(
              label: _uploadFileName!,
              variant: AppChipVariant.success,
              icon: Icons.check_circle_rounded,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        CheckboxListTile(
          value: _uploadConsent,
          onChanged: (value) => setState(() => _uploadConsent = value == true),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(
            'I have recorded WhatsApp consent for these uploaded recipients',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            '${uploaded.length} valid unique numbers ready',
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 11.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _templateStep() {
    if (_templates.isEmpty) {
      return FormSection(
        title: 'Choose template',
        icon: Icons.article_outlined,
        children: [
          EmptyState(
            title: 'No approved templates',
            message:
                'Create a template and wait for Meta approval before launching a campaign.',
            actionLabel: 'Open templates',
            onAction: () => context.go('/app/settings/whatsapp-templates'),
          ),
          const SizedBox(height: AppSpacing.md),
          _stepActions(
            primaryLabel: 'Continue to review',
            primaryIcon: Icons.arrow_forward_rounded,
            primaryEnabled: false,
            onPrimary: () {},
            onBack: () => _goToStep(0),
          ),
        ],
      );
    }
    final template = _template!;
    return FormSection(
      title: 'Choose template',
      icon: Icons.article_outlined,
      children: [
        AppSearchableSelect<String>(
          value: template.id,
          label: 'Approved template',
          icon: Icons.article_outlined,
          searchHint: 'Search approved templates...',
          items: [
            for (final item in _templates)
              AppSearchableItem(
                item.id,
                '${item.name} (${item.language.toUpperCase()})',
                searchText: '${item.category} ${item.language} ${item.body}',
              ),
          ],
          onChanged: (id) {
            final picked = _templates
                .where((item) => item.id == id)
                .firstOrNull;
            if (picked == null) return;
            setState(() {
              _template = picked;
              _messageType = _inferredMessageType(picked);
            });
          },
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _campaignName,
          label: 'Campaign name',
          hint: 'Optional internal name',
          icon: Icons.label_outline_rounded,
          textInputAction: TextInputAction.next,
          inputFormatters: [LengthLimitingTextInputFormatter(120)],
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: context.colors.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: context.colors.softBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  AppChip(
                    label: template.category,
                    variant: AppChipVariant.info,
                    icon: Icons.sell_outlined,
                  ),
                  AppChip(
                    label: template.language.toUpperCase(),
                    icon: Icons.language_rounded,
                  ),
                  AppChip(
                    label: _messageType == 'promo'
                        ? 'Marketing'
                        : 'Utility/Auth',
                    variant: AppChipVariant.success,
                    icon: Icons.verified_outlined,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                template.body,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 13.5,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        _stepActions(
          primaryLabel: 'Continue to review',
          primaryIcon: Icons.arrow_forward_rounded,
          primaryEnabled: true,
          onPrimary: () => _goToStep(2),
          onBack: () => _goToStep(0),
        ),
      ],
    );
  }

  Widget _reviewStep() {
    final template = _template;
    final uploaded = _parseUploadedRecipients();
    final total = _selected.length + uploaded.length;
    final connected = _connection?.connected == true;
    final ready =
        connected &&
        template != null &&
        total > 0 &&
        (uploaded.isEmpty || _uploadConsent);
    return FormSection(
      title: 'Review and launch',
      icon: Icons.fact_check_outlined,
      children: [
        _connectionReview(connected),
        const SizedBox(height: AppSpacing.md),
        _deliveryOutlook(total),
        const SizedBox(height: AppSpacing.md),
        _reviewRow('Audience', '$total recipients', Icons.groups_2_outlined),
        _reviewRow('CRM leads', '${_selected.length}', Icons.contacts_outlined),
        _reviewRow(
          'Uploaded numbers',
          '${uploaded.length}',
          Icons.upload_file_rounded,
        ),
        _reviewRow(
          'Template',
          template?.name ?? 'Not selected',
          Icons.article_outlined,
        ),
        _reviewRow(
          'Message type',
          _messageType == 'promo' ? 'Marketing' : 'Utility/Auth',
          Icons.verified_outlined,
        ),
        if (uploaded.isNotEmpty && !_uploadConsent) ...[
          const SizedBox(height: AppSpacing.sm),
          _notice(
            Icons.privacy_tip_outlined,
            'Confirm recorded WhatsApp consent for uploaded recipients before launch.',
            AppColors.warning,
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        _stepActions(
          primaryLabel: _creating ? 'Queueing campaign...' : 'Launch campaign',
          primaryIcon: Icons.rocket_launch_outlined,
          primaryEnabled: ready && !_creating,
          primaryLoading: _creating,
          onPrimary: _create,
          onBack: () => _goToStep(1),
        ),
      ],
    );
  }

  /// What Meta is likely to do with this audience. Marketing templates are quietly dropped for
  /// people who have not been messaging the business (error 131049) — this is where an admin should
  /// find that out, not in the failure report afterwards.
  Widget _deliveryOutlook(int total) {
    final colors = context.colors;
    final pf = _preflight;
    final marketing = _messageType == 'promo';
    if (total == 0) return const SizedBox.shrink();
    if (_preflightLoading && pf == null) {
      return Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.softBorder),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              'Checking how this audience is likely to receive it...',
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
          ],
        ),
      );
    }
    if (pf == null) return const SizedBox.shrink();

    final risky = marketing && pf.neverEngaged > 0;
    final accent = risky ? AppColors.warning : AppColors.success;
    return Container(
      key: const ValueKey('wa-campaign-outlook'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: accent.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                risky ? Icons.warning_amber_rounded : Icons.verified_outlined,
                size: 17,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  risky
                      ? 'Meta may not deliver this to everyone'
                      : 'This audience is in good shape',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              AppChip(
                label: '${pf.engaged} messaged you',
                icon: Icons.forum_outlined,
                variant: AppChipVariant.success,
                dense: true,
              ),
              if (pf.neverEngaged > 0)
                AppChip(
                  label: '${pf.neverEngaged} never messaged you',
                  icon: Icons.person_off_outlined,
                  variant: marketing
                      ? AppChipVariant.warning
                      : AppChipVariant.neutral,
                  dense: true,
                ),
              if (pf.windowOpen > 0)
                AppChip(
                  label: '${pf.windowOpen} inside the 24-hour window',
                  icon: Icons.schedule_rounded,
                  variant: AppChipVariant.info,
                  dense: true,
                ),
              if (pf.optedOut > 0)
                AppChip(
                  label: '${pf.optedOut} without consent — will be skipped',
                  icon: Icons.block_outlined,
                  variant: AppChipVariant.danger,
                  dense: true,
                ),
              if (pf.doNotContact > 0)
                AppChip(
                  label: '${pf.doNotContact} on do-not-contact',
                  icon: Icons.do_not_disturb_on_outlined,
                  variant: AppChipVariant.danger,
                  dense: true,
                ),
            ],
          ),
          if (risky) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Meta drops marketing templates for people who have not been messaging you '
              '(failure code 131049) — the campaign still counts as sent. Ask them to write to you '
              'once, or send this as a Utility template, which is not limited this way.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _connectionReview(bool connected) {
    final color = connected ? AppColors.success : AppColors.warning;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        children: [
          Icon(
            connected ? Icons.cloud_done_outlined : Icons.link_off_rounded,
            color: color,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              connected
                  ? 'WhatsApp connection is ready. The server will re-check it before queueing.'
                  : 'WhatsApp is not connected. Connect it before launching.',
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (!connected)
            AppButton(
              label: 'Connect',
              icon: Icons.link_rounded,
              variant: AppButtonVariant.secondary,
              onPressed: () => context.go('/app/settings/whatsapp-connect'),
            ),
        ],
      ),
    );
  }

  Widget _reviewRow(String label, String value, IconData icon) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
    child: Row(
      children: [
        Icon(icon, size: 18, color: context.colors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    ),
  );

  /// One door into every step change: entering Review asks the server what this audience looks like
  /// to Meta (nothing is sent — it is a read-only count).
  void _goToStep(int index) {
    setState(() => _step = index);
    if (index == 2) _loadPreflight();
  }

  Future<void> _loadPreflight() async {
    final ids = _selected.toList();
    final uploaded = _parseUploadedRecipients();
    if (ids.isEmpty && uploaded.isEmpty) {
      setState(() {
        _preflight = null;
        _preflightLoading = false;
      });
      return;
    }
    final seq = ++_preflightSeq;
    setState(() => _preflightLoading = true);
    try {
      final result = await context.read<WhatsAppBroadcastApi>().preflight(
        messageType: _messageType,
        customerIds: ids,
        uploadedRecipients: uploaded,
      );
      if (!mounted || seq != _preflightSeq) return;
      setState(() {
        _preflight = result;
        _preflightLoading = false;
      });
    } catch (_) {
      if (!mounted || seq != _preflightSeq) return;
      // A missing outlook must never block a launch — the compliance gates still run server-side.
      setState(() {
        _preflight = null;
        _preflightLoading = false;
      });
    }
  }

  Widget _stepActions({
    required String primaryLabel,
    required IconData primaryIcon,
    required bool primaryEnabled,
    required VoidCallback onPrimary,
    VoidCallback? onBack,
    bool primaryLoading = false,
  }) {
    return Row(
      children: [
        if (onBack != null) ...[
          Expanded(
            child: AppButton(
              label: 'Back',
              icon: Icons.arrow_back_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              onPressed: onBack,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
        ],
        Expanded(
          flex: 2,
          child: AppButton(
            label: primaryLabel,
            icon: primaryIcon,
            fullWidth: true,
            keepLabelOnMobile: true,
            loading: primaryLoading,
            onPressed: primaryEnabled ? onPrimary : null,
          ),
        ),
      ],
    );
  }

  Widget _historyWorkspace({bool preview = false}) {
    if (!preview && context.useDataTable) return _historyTable();
    final jobs = preview ? _jobs.take(3).toList() : _jobs;
    final campaignCount = preview ? _metrics.totalJobs : _historyTotal;
    return FormSection(
      title: preview ? 'Recent campaign outcomes' : 'Campaign history',
      icon: Icons.analytics_outlined,
      children: [
        Row(
          children: [
            Expanded(
              child: Tooltip(
                message: _rangeLabel,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AppChip(
                    label: _rangeLabel,
                    icon: Icons.date_range_rounded,
                    dense: true,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '$campaignCount campaigns',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        if (!preview) ...[
          const SizedBox(height: AppSpacing.md),
          FilterToolbar(
            searchController: _historySearchController,
            searchHint: 'Search campaigns',
            onSearchChanged: _onHistorySearchChanged,
            filters: _historyFilterSpecs(),
            onClearAll: _historyHasOptionalConstraints
                ? _clearHistorySearchAndFilters
                : null,
            externalCompactFilterTrigger: true,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        if (jobs.isEmpty)
          EmptyState(
            title: _historyHasOptionalConstraints
                ? 'No matching campaigns'
                : 'No campaigns in this range',
            message: _historyHasOptionalConstraints
                ? 'No campaigns match the current search and filters.'
                : 'Change the date range or prepare a new campaign.',
            actionLabel: preview
                ? 'Prepare campaign'
                : _historyHasOptionalConstraints
                ? 'Clear search and filters'
                : null,
            onAction: preview
                ? () => setState(() => _step = 0)
                : _historyHasOptionalConstraints
                ? _clearHistorySearchAndFilters
                : null,
          )
        else ...[
          for (final job in jobs) ...[
            WhatsAppCampaignHistoryCard(
              job: job,
              highlighted: job.id == _newJobId,
              onOpen: () => showWhatsAppCampaignReport(context, job: job),
              onCancel: () => _cancelJob(job),
              onDelete: () => _deleteJob(job),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ],
        if (preview && _jobs.length > 3)
          AppButton(
            label: 'View all campaign history',
            icon: Icons.arrow_forward_rounded,
            variant: AppButtonVariant.tertiary,
            fullWidth: true,
            onPressed: () => setState(() => _step = 3),
          ),
        if (!preview && _jobs.length < _historyTotal)
          AppButton(
            label: 'Load more campaigns (${_jobs.length} of $_historyTotal)',
            icon: Icons.expand_more_rounded,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            loading: _loadingMoreJobs,
            onPressed: _loadingMoreJobs ? null : _loadMoreJobs,
          ),
      ],
    );
  }

  Widget _historyTable() {
    final filters = _historyFilterSpecs();
    return AppPagedDataTable<WhatsAppBroadcastJob>(
      padding: EdgeInsets.zero,
      controller: _historyTableController,
      refreshKey:
          '$_historySearch|${_historyTemplate ?? ''}|${_historyStatus ?? ''}|'
          '${_ymd(_fromDate)}|${_ymd(_toDate)}',
      naturalHeight: true,
      minTableWidth: 1680,
      fetch: (page, limit) async {
        final result = await context.read<WhatsAppBroadcastApi>().listPage(
          page: page,
          limit: limit,
          from: _fromDate,
          to: _toDate,
          search: _historySearch,
          template: _historyTemplate,
          status: _historyStatus,
        );
        return PagedResult<WhatsAppBroadcastJob>(result.items, result.total);
      },
      onTotalChanged: (total) {
        if (mounted && total != _historyTotal) {
          setState(() => _historyTotal = total);
        }
      },
      controlBand: FilterToolbar(
        searchController: _historySearchController,
        searchHint: 'Search campaigns',
        onSearchChanged: _onHistorySearchChanged,
        filters: filters,
        onClearAll: _historyHasOptionalConstraints
            ? _clearHistorySearchAndFilters
            : null,
        externalCompactFilterTrigger: true,
        actions: [
          AppChip(
            label: '$_historyTotal campaigns',
            icon: Icons.campaign_outlined,
            dense: true,
          ),
          AppButton(
            label: _exporting ? 'Preparing...' : 'Download report',
            icon: Icons.download_rounded,
            variant: AppButtonVariant.secondary,
            loading: _exporting,
            onPressed: _exporting ? null : _exportCsv,
          ),
          AppButton(
            label: 'Refresh',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: _loadJobs,
          ),
        ],
      ),
      columns: const [
        DataColumn(label: Text('CAMPAIGN')),
        DataColumn(label: Text('TEMPLATE')),
        DataColumn(label: Text('STATUS')),
        DataColumn(label: Text('RECIPIENTS'), numeric: true),
        DataColumn(label: Text('ACCEPTED'), numeric: true),
        DataColumn(label: Text('DELIVERED'), numeric: true),
        DataColumn(label: Text('READ'), numeric: true),
        DataColumn(label: Text('AWAITING'), numeric: true),
        DataColumn(label: Text('FAILED'), numeric: true),
        DataColumn(label: Text('BLOCKED'), numeric: true),
        DataColumn(label: Text('CREATED')),
        DataColumn(label: Text('ACTION')),
      ],
      columnFilters: {1: filters[0], 2: filters[1], 10: filters[2]},
      cellsBuilder: (context, job, _) {
        final visual = _campaignTableStatus(job.status);
        return [
          DataCell(
            Text(job.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          DataCell(
            Text(
              job.templateName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          DataCell(
            AppChip(
              label: visual.$1,
              variant: visual.$2,
              icon: visual.$3,
              dense: true,
            ),
          ),
          _numericCell(job.totalCount),
          _numericCell(job.sentCount),
          _numericCell(job.deliveredCount),
          _numericCell(job.readCount),
          _numericCell(job.unknownCount),
          _numericCell(job.failedCount),
          _numericCell(job.blockedCount),
          DataCell(Text(formatDateTime(job.createdAt))),
          DataCell(_campaignTableActions(job)),
        ];
      },
      emptyBuilder: (_) => EmptyState(
        embedded: true,
        title: _historyHasOptionalConstraints
            ? 'No matching campaigns'
            : 'No campaigns in this range',
        message: _historyHasOptionalConstraints
            ? 'No campaigns match the current search and filters.'
            : 'Change the date range or prepare a new campaign.',
        actionLabel: _historyHasOptionalConstraints
            ? 'Clear search and filters'
            : null,
        onAction: _historyHasOptionalConstraints
            ? _clearHistorySearchAndFilters
            : null,
      ),
    );
  }

  DataCell _numericCell(int value) =>
      DataCell(Align(alignment: Alignment.centerRight, child: Text('$value')));

  Widget _campaignTableActions(WhatsAppBroadcastJob job) {
    final running = job.status == 'queued' || job.status == 'running';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'View recipient report',
          onPressed: () => showWhatsAppCampaignReport(context, job: job),
          icon: const Icon(Icons.visibility_outlined, size: 19),
        ),
        if (running)
          IconButton(
            tooltip: 'Cancel campaign',
            onPressed: () => _cancelJob(job),
            icon: const Icon(Icons.cancel_outlined, size: 19),
          ),
        IconButton(
          tooltip: 'Delete campaign',
          onPressed: () => _deleteJob(job),
          icon: const Icon(Icons.delete_outline_rounded, size: 19),
        ),
      ],
    );
  }

  (String, AppChipVariant, IconData) _campaignTableStatus(String status) =>
      switch (status) {
        'completed' => (
          'Processing complete',
          AppChipVariant.success,
          Icons.check_circle_outline_rounded,
        ),
        'failed' => (
          'Processing failed',
          AppChipVariant.danger,
          Icons.error_outline_rounded,
        ),
        'cancelled' => (
          'Cancelled',
          AppChipVariant.neutral,
          Icons.cancel_outlined,
        ),
        'running' => ('Sending', AppChipVariant.info, Icons.autorenew_rounded),
        _ => ('Queued', AppChipVariant.warning, Icons.schedule_rounded),
      };

  /// The lead Stage filter as a [FilterSpec] for the mobile [FilterFab],
  /// mirroring the inline Stage dropdown in [_leadFilters] (same value semantics
  /// and reload behaviour — 'all' maps to the no-filter null option).
  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Stage',
      allLabel: 'All',
      icon: Icons.filter_list_rounded,
      value: _stage == 'all' ? null : _stage,
      options: const [
        AppSearchableItem<String?>('lead', 'Lead'),
        AppSearchableItem<String?>('opportunity', 'Opportunity'),
        AppSearchableItem<String?>('customer', 'Customer'),
        AppSearchableItem<String?>('won', 'Won'),
        AppSearchableItem<String?>('lost', 'Lost'),
      ],
      onChanged: (v) {
        setState(() => _stage = v ?? 'all');
        _loadCustomers();
      },
    ),
  ];

  void _clearFilters() {
    if (_stage == 'all') return;
    setState(() => _stage = 'all');
    _loadCustomers();
  }

  Widget _notice(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Canonical dd-MMM-yyyy range/date via the shared helpers.
  String get _rangeLabel => formatDateRange(_fromDate, _toDate);

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _archiveText(ArchiveFile file) =>
      utf8.decode(file.readBytes() ?? const []);

  static int _columnIndex(String ref) {
    final letters = RegExp(r'^[A-Za-z]+').stringMatch(ref);
    if (letters == null || letters.isEmpty) return -1;
    var value = 0;
    for (final code in letters.toUpperCase().codeUnits) {
      value = (value * 26) + (code - 64);
    }
    return value - 1;
  }

  static String _csvCell(String value) {
    if (!RegExp(r'[",\n\r]').hasMatch(value)) return value;
    return '"${value.replaceAll('"', '""')}"';
  }
}
