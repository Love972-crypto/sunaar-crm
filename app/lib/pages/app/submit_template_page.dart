import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/custom_field_def.dart';
import '../../models/whatsapp_template.dart';
import '../../services/customer_api.dart';
import '../../services/upload_api.dart';
import '../../services/whatsapp_connect_api.dart';
import '../../services/whatsapp_template_api.dart';
import '../../widgets/app_action_row.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import '../../widgets/whatsapp_message_preview.dart';
import 'app_shell.dart';

/// The page-level header inset — the gutter the page title shares with the
/// composer below it. Carries `context.workforceHeaderPadding`, the shared
/// W4/W5 body contract (`D-401`; Message templates › Submit a template Desktop
/// `533:5445` / DARK `533:5690`). Tests read the inset through this key.
const Key submitTemplateHeaderKey = ValueKey<String>('submit-template-header');

/// What sits under that header — the readiness card, the form sections and the
/// live preview — on `context.workforceBodyPadding`. The header already spent
/// the body's top pad, so this block opens at 0.
const Key submitTemplateBodyKey = ValueKey<String>('submit-template-body');

/// The scroll view itself. Keyed so a test can prove it carries no inset of its
/// own beyond the bottom clearance: the contract gutter lives in the two blocks
/// above, and a second inset here would silently double it.
const Key submitTemplateScrollKey = Key('submit_template_scroll');

/// Compose + submit a WhatsApp template for Meta review (§7.6, Day 73-74; 22-Aug-2026 redesign).
/// Built from the app's own form language — [FormSection] cards, [AppTextField], and
/// [AppSearchableSelect] — with the shared live WhatsApp preview ([WhatsAppMessagePreview]).
///
/// Supports everything Meta's own builder offers: a text / image / video / document / location
/// header, numbered (`{{1}}`) or named (`{{first_name}}`) variables inserted at the cursor, a
/// single header variable, per-variable CRM bindings for auto-fill at send, footer, and up to
/// three buttons including dynamic links (`…/{{1}}`) and OTP copy-code. Stored `pending`;
/// Meta's approve/reject arrives via webhook or a manual sync. Pops `true` so
/// [TemplateManagementPage] refreshes.
class SubmitTemplatePage extends StatefulWidget {
  const SubmitTemplatePage({super.key});

  @override
  State<SubmitTemplatePage> createState() => _SubmitTemplatePageState();
}

/// Live-editable button row backing the composer (own controllers → stable cursor).
class _ButtonDraft {
  _ButtonDraft(this.type);
  WaButtonType type;
  final TextEditingController text = TextEditingController();
  final TextEditingController value = TextEditingController(); // url OR phone
  final TextEditingController urlExample = TextEditingController();

  bool get hasUrlVariable =>
      type == WaButtonType.url &&
      RegExp(r'\{\{\s*1\s*\}\}').hasMatch(value.text);

  WaTemplateButton toModel() => WaTemplateButton(
    type: type,
    text: text.text.trim(),
    url: type == WaButtonType.url ? value.text.trim() : null,
    phoneNumber: type == WaButtonType.phoneNumber ? value.text.trim() : null,
    urlExample: hasUrlVariable ? urlExample.text.trim() : null,
  );

  void dispose() {
    text.dispose();
    value.dispose();
    urlExample.dispose();
  }
}

class _SubmitTemplatePageState extends State<SubmitTemplatePage> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _header = TextEditingController();
  final _body = TextEditingController();
  final _footer = TextEditingController();
  // The named-variable dialog's input; owned here so the closing route never touches a disposed
  // controller (disposed with the page).
  final _variableName = TextEditingController();
  final _buttons = <_ButtonDraft>[];
  String _language = 'en';
  String _category = 'UTILITY';
  bool _submitting = false;
  bool _dirty = false;
  bool _connectionBusy = true;
  bool _attemptedSubmit = false;
  WaConnection? _connection;
  String? _connectionError;
  String? _submissionError;

  // Header: NONE | TEXT | IMAGE | VIDEO | DOCUMENT | LOCATION. TEXT → the _header controller
  // (may hold ONE variable); a media type → _headerMediaUrl (uploaded to R2) + its file name;
  // LOCATION → nothing stored here, the pin is supplied when sending.
  String _headerType = 'NONE';
  String? _headerMediaUrl;
  String? _headerMediaName;
  bool _mediaBusy = false;

  // Variable style Meta offers: numbered {{1}} or named {{first_name}}. Drives what "Insert
  // variable" adds; the text itself is the source of truth (see _parameterFormat).
  String _variableStyle = 'NUMBER';

  static const _headerTypes = [
    AppSearchableItem('NONE', 'No header'),
    AppSearchableItem('TEXT', 'Text'),
    AppSearchableItem('IMAGE', 'Image'),
    AppSearchableItem('VIDEO', 'Video'),
    AppSearchableItem('DOCUMENT', 'Document (PDF)'),
    AppSearchableItem('LOCATION', 'Location'),
  ];

  static const _variableStyles = [
    AppSearchableItem('NUMBER', 'Number — {{1}}, {{2}}'),
    AppSearchableItem('NAME', 'Name — {{first_name}}'),
  ];

  // Suggested names for the named style (one tap inserts).
  static const _suggestedNames = [
    'first_name',
    'name',
    'city',
    'order_id',
    'amount',
    'date',
    'time',
    'otp',
  ];

  // Per-variable binding: key ('1' / 'first_name') → a field key ('name'/'cf:<key>') or
  // '__manual__'. Kept in sync with the variables present in the header + body (_syncBindings).
  final Map<String, String> _bindings = {};
  // The tenant's custom-field definitions (industry fields) — bindable alongside the standard set.
  List<CustomFieldDef> _customFields = const [];

  // Standard customer fields offerable as a binding (value = the key the send resolver reads off
  // the customer; label = what the admin sees). '__manual__' = type at send.
  static const _standardBindFields = [
    AppSearchableItem('__manual__', 'Type when sending'),
    AppSearchableItem('name', 'Customer name'),
    AppSearchableItem('first_name', 'First name'),
    AppSearchableItem('phone', 'Phone'),
    AppSearchableItem('email', 'Email'),
    AppSearchableItem('city', 'City'),
    AppSearchableItem('dob', 'Date of birth'),
    AppSearchableItem('doa', 'Anniversary'),
    AppSearchableItem('gender', 'Gender'),
    AppSearchableItem('marital_status', 'Marital status'),
    AppSearchableItem('lifecycle_stage', 'Stage'),
    AppSearchableItem('temperature', 'Temperature'),
  ];

  // A named key that matches a standard field auto-binds to it (first_name → First name).
  static const _autoBindKeys = {
    'name',
    'first_name',
    'phone',
    'email',
    'city',
    'dob',
    'doa',
    'gender',
    'marital_status',
    'lifecycle_stage',
    'temperature',
  };

  static final _namedKeyRe = RegExp(r'^[a-z][a-z0-9_]*$');

  static const _languages = [
    AppSearchableItem('en', 'English'),
    AppSearchableItem('hi', 'Hindi'),
    AppSearchableItem('ta', 'Tamil'),
    AppSearchableItem('te', 'Telugu'),
    AppSearchableItem('mr', 'Marathi'),
    AppSearchableItem('bn', 'Bengali'),
    AppSearchableItem('gu', 'Gujarati'),
  ];
  static const _categories = [
    AppSearchableItem('MARKETING', 'Marketing'),
    AppSearchableItem('UTILITY', 'Utility'),
    AppSearchableItem('AUTHENTICATION', 'Authentication'),
  ];
  static const _buttonTypes = [
    AppSearchableItem('QUICK_REPLY', 'Quick reply'),
    AppSearchableItem('URL', 'Visit website'),
    AppSearchableItem('PHONE_NUMBER', 'Call phone'),
    AppSearchableItem('COPY_CODE', 'Copy code (OTP)'),
    AppSearchableItem('CATALOG', 'View catalog'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Custom fields remain best-effort; connection readiness is a hard preflight.
      _loadCustomFields();
      _loadConnection();
    });
  }

  Future<void> _loadConnection() async {
    if (!mounted) return;
    setState(() {
      _connectionBusy = true;
      _connectionError = null;
    });
    try {
      final connection = await context.read<WhatsAppConnectApi>().get();
      if (!mounted) return;
      setState(() {
        _connection = connection;
        _connectionBusy = false;
      });
    } on DioException catch (error) {
      if (!mounted) return;
      setState(() {
        _connectionBusy = false;
        _connectionError = _connectionLoadMessage(error);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _connectionBusy = false;
        _connectionError =
            'WhatsApp readiness could not be checked. Retry before submitting.';
      });
    }
  }

  String _connectionLoadMessage(DioException error) {
    if (error.response?.statusCode == 403) {
      return 'Your role cannot view WhatsApp connection settings.';
    }
    if (error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout) {
      return 'The server could not be reached. Check your connection and retry.';
    }
    return 'WhatsApp readiness could not be checked. Retry before submitting.';
  }

  bool get _connectionReady {
    final connection = _connection;
    return connection != null &&
        !connection.notMigrated &&
        connection.connected &&
        connection.accessTokenSet &&
        (connection.phoneNumberId?.trim().isNotEmpty ?? false) &&
        (connection.wabaId?.trim().isNotEmpty ?? false);
  }

  bool get _statusTrackingReady {
    final connection = _connection;
    return connection != null &&
        connection.webhookConfigured &&
        connection.webhookVerifyTokenSet &&
        connection.appSecretSet;
  }

  Future<void> _loadCustomFields() async {
    try {
      final defs = await context.read<CustomerApi>().fetchFieldDefs();
      if (!mounted) return;
      setState(() => _customFields = defs.where((d) => d.isActive).toList());
    } catch (_) {
      /* standard fields still bindable */
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _header.dispose();
    _body.dispose();
    _footer.dispose();
    _variableName.dispose();
    for (final d in _buttons) {
      d.dispose();
    }
    super.dispose();
  }

  void _touch() {
    if (!_dirty) _dirty = true;
    _submissionError = null;
    _syncBindings();
    setState(() {}); // refresh the live preview + counters
  }

  // ---- Variables ------------------------------------------------------------

  bool get _isTextHeader => _headerType == 'TEXT';
  bool get _isMediaHeader =>
      _headerType == 'IMAGE' ||
      _headerType == 'VIDEO' ||
      _headerType == 'DOCUMENT';

  List<String> _bodyKeys() => waTemplateVariables(_body.text);
  List<String> _headerKeys() =>
      _isTextHeader ? waTemplateVariables(_header.text) : const [];

  /// The binding key of the header variable: a positional header {{1}} is a separate Meta
  /// parameter from body {{1}}, so it binds under [waHeaderBindingKey]; a named one keeps its name.
  String? _headerBindingKey() {
    final keys = _headerKeys();
    if (keys.isEmpty) return null;
    return waIsPositionalKey(keys.first) ? waHeaderBindingKey : keys.first;
  }

  /// Every binding key the template carries (header first), de-duplicated.
  List<String> _allKeys() {
    final out = <String>[];
    final header = _headerBindingKey();
    if (header != null) out.add(header);
    for (final k in _bodyKeys()) {
      if (!out.contains(k)) out.add(k);
    }
    return out;
  }

  /// 'POSITIONAL' | 'NAMED' | 'MIXED' | null from the text itself (raw keys, header + body).
  String? _parameterFormat() {
    final keys = <String>{..._headerKeys(), ..._bodyKeys()}.toList();
    if (keys.isEmpty) return null;
    final positional = keys.where(waIsPositionalKey).length;
    if (positional == keys.length) return 'POSITIONAL';
    if (positional == 0) return 'NAMED';
    return 'MIXED';
  }

  /// Keep `_bindings` aligned with the text: drop keys no longer present, default new ones
  /// (named keys that match a standard field bind to it automatically).
  void _syncBindings() {
    final keys = _allKeys().toSet();
    _bindings.removeWhere((k, _) => !keys.contains(k));
    for (final k in keys) {
      _bindings.putIfAbsent(
        k,
        () => _autoBindKeys.contains(k) ? k : '__manual__',
      );
    }
  }

  /// The full binding dropdown: manual + standard fields + the tenant's custom fields (`cf:<key>`).
  List<AppSearchableItem<String>> _bindFieldItems() => [
    ..._standardBindFields,
    for (final f in _customFields) AppSearchableItem('cf:${f.key}', f.label),
  ];

  /// Insert a variable at the cursor of [controller]. Numbered style → the next unused index
  /// in THAT text (header and body number independently, as Meta does); named style → ask
  /// for the name (or pick a suggestion).
  Future<void> _insertVariable(
    TextEditingController controller, {
    required bool header,
  }) async {
    String token;
    if (_variableStyle == 'NUMBER') {
      final existing = waTemplateVariables(
        controller.text,
      ).where(waIsPositionalKey).map((k) => int.tryParse(k) ?? 0).toList();
      final next = existing.isEmpty
          ? 1
          : existing.reduce((a, b) => a > b ? a : b) + 1;
      token = '{{$next}}';
    } else {
      final name = await _askVariableName();
      if (name == null || !mounted) return;
      token = '{{$name}}';
    }
    final text = controller.text;
    final sel = controller.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final needsSpace = start > 0 && text[start - 1].trim().isNotEmpty;
    final insert = '${needsSpace ? ' ' : ''}$token';
    final updated = text.replaceRange(start, end, insert);
    controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
    _touch();
  }

  Future<String?> _askVariableName() {
    final controller = _variableName..clear();
    return showAppFormDialog<String>(
      context,
      child: StatefulBuilder(
        builder: (dialogContext, setDialog) {
          final value = controller.text.trim();
          final valid = _namedKeyRe.hasMatch(value);
          return SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.data_object_rounded,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        'Name this variable',
                        style: TextStyle(
                          color: dialogContext.colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                AppTextField(
                  key: const ValueKey('tpl-variable-name'),
                  controller: controller,
                  label: 'Variable name',
                  hint: 'first_name',
                  icon: Icons.label_outline_rounded,
                  autofocus: true,
                  textCapitalization: TextCapitalization.none,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp('[a-z0-9_]')),
                    LengthLimitingTextInputFormatter(40),
                  ],
                  errorText: value.isNotEmpty && !valid
                      ? 'Start with a letter; lowercase letters, numbers, _ only.'
                      : null,
                  onChanged: (_) => setDialog(() {}),
                  onSubmitted: (_) {
                    if (valid) Navigator.of(dialogContext).pop(value);
                  },
                ),
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    for (final s in _suggestedNames)
                      InkWell(
                        key: ValueKey('tpl-variable-suggestion-$s'),
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        onTap: () => Navigator.of(dialogContext).pop(s),
                        child: AppChip(
                          label: s.replaceAll('_', ' '),
                          variant: AppChipVariant.info,
                          dense: true,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                AppButton(
                  key: const ValueKey('tpl-variable-name-insert'),
                  label: 'Insert',
                  icon: Icons.add_rounded,
                  fullWidth: true,
                  onPressed: valid
                      ? () => Navigator.of(dialogContext).pop(value)
                      : null,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ---- Buttons --------------------------------------------------------------

  WaButtonType _typeFromApi(String? v) => switch (v) {
    'URL' => WaButtonType.url,
    'PHONE_NUMBER' => WaButtonType.phoneNumber,
    'COPY_CODE' => WaButtonType.copyCode,
    'CATALOG' => WaButtonType.catalog,
    _ => WaButtonType.quickReply,
  };

  void _addButton() {
    if (_buttons.length >= 3) return;
    _dirty = true;
    setState(() => _buttons.add(_ButtonDraft(WaButtonType.quickReply)));
  }

  void _removeButton(int i) {
    _dirty = true;
    setState(() {
      final d = _buttons.removeAt(i);
      d.dispose();
    });
  }

  // ---- Navigation guards ----------------------------------------------------

  Future<void> _confirmDiscard() async {
    final result = await showAppConfirm(
      context,
      title: 'Discard template?',
      message: "Your changes won't be saved.",
      confirmLabel: 'Discard',
      cancelLabel: 'Keep editing',
      danger: true,
    );
    if (result.confirmed && mounted) {
      setState(() => _dirty = false);
      // Let PopScope publish canPop=true before requesting the route pop.
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) Navigator.pop(context);
    }
  }

  Future<void> _requestBack() async {
    if (_dirty) {
      await _confirmDiscard();
      return;
    }
    if (mounted) await Navigator.maybePop(context);
  }

  // ---- Validation -----------------------------------------------------------

  String? _validateName(String? value) {
    final name = value?.trim() ?? '';
    if (name.isEmpty) return 'Template name is required.';
    if (!RegExp(r'^[a-z0-9_]+$').hasMatch(name)) {
      return 'Use lowercase letters, numbers, and underscores only.';
    }
    return null;
  }

  String? _variableTextError(String text, {required bool header}) {
    final keys = waTemplateVariables(text);
    if (keys.isEmpty) return null;
    if (header && keys.length > 1) return 'A header can hold one variable.';
    final positional = keys.where(waIsPositionalKey).toList();
    if (positional.isNotEmpty && positional.length != keys.length) {
      return 'Use one style only: numbers like {{1}} or names like {{first_name}}.';
    }
    if (positional.isNotEmpty) {
      for (var expected = 1; expected <= positional.length; expected++) {
        if (!positional.contains('$expected')) {
          return 'Number variables in order: {{1}}, {{2}}, and so on.';
        }
      }
    } else {
      for (final k in keys) {
        if (!_namedKeyRe.hasMatch(k)) {
          return 'Variable names use lowercase letters, numbers and _ (e.g. {{first_name}}).';
        }
      }
    }
    return null;
  }

  String? _validateBody(String? value) {
    final body = value?.trim() ?? '';
    if (body.isEmpty) return 'Message body is required.';
    final own = _variableTextError(body, header: false);
    if (own != null) return own;
    if (_parameterFormat() == 'MIXED') {
      return 'Header and body must use the same variable style.';
    }
    return null;
  }

  String? _validateHeaderText(String? value) {
    if (!_isTextHeader) return null;
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Header text is required for a text header.';
    return _variableTextError(text, header: true);
  }

  String? _validateButtonText(_ButtonDraft draft, String? value) {
    if (draft.type == WaButtonType.copyCode) return null;
    if (value?.trim().isEmpty ?? true) return 'Button text is required.';
    return null;
  }

  String? _validateButtonValue(_ButtonDraft draft, String? value) {
    final input = value?.trim() ?? '';
    if (draft.type == WaButtonType.url) {
      if (input.isEmpty) return 'Website link is required.';
      final hasVar = input.contains('{{');
      if (hasVar && !RegExp(r'\{\{\s*1\s*\}\}$').hasMatch(input)) {
        return 'A dynamic link ends with {{1}} — e.g. https://shop.in/track/{{1}}';
      }
      final probe = input.replaceAll(RegExp(r'\{\{\s*1\s*\}\}$'), 'x');
      final uri = Uri.tryParse(probe);
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        return 'Enter a complete https:// link.';
      }
    }
    if (draft.type == WaButtonType.phoneNumber) {
      if (input.isEmpty) return 'Phone number is required.';
      if (!RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(input)) {
        return 'Use international format, for example +919876543210.';
      }
    }
    return null;
  }

  String? _validateUrlExample(_ButtonDraft draft, String? value) {
    if (!draft.hasUrlVariable) return null;
    final input = value?.trim() ?? '';
    if (input.isEmpty) return 'Add a full sample link for Meta to review.';
    final uri = Uri.tryParse(input);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return 'Enter a complete https:// link.';
    }
    return null;
  }

  String? get _mediaValidationMessage {
    if (!_isMediaHeader || (_headerMediaUrl?.isNotEmpty ?? false)) return null;
    final label = _headerType == 'IMAGE'
        ? 'image'
        : (_headerType == 'VIDEO' ? 'video' : 'PDF');
    return 'Upload the header $label before submitting.';
  }

  // ---- Submit ---------------------------------------------------------------

  Future<void> _submit() async {
    if (_submitting) return;
    _syncBindings();
    setState(() {
      _attemptedSubmit = true;
      _submissionError = null;
    });
    if (!_connectionReady) {
      setState(() {
        _submissionError =
            'WhatsApp is no longer ready. Recheck the connection before submitting.';
      });
      return;
    }
    final formValid = _formKey.currentState?.validate() ?? false;
    if (!formValid || _mediaValidationMessage != null) {
      setState(() {
        _submissionError = 'Review the highlighted fields before submitting.';
      });
      return;
    }
    final name = _name.text.trim();
    final body = _body.text.trim();
    final buttons = _buttons.map((draft) => draft.toModel()).toList();
    setState(() => _submitting = true);
    try {
      await context.read<WhatsAppTemplateApi>().submit(
        name: name,
        language: _language,
        category: _category,
        body: body,
        headerText: _isTextHeader ? _header.text : null,
        headerType: _headerType,
        headerMediaUrl: _isMediaHeader ? _headerMediaUrl : null,
        footerText: _footer.text,
        buttons: buttons,
        variableMap: _bindings.isEmpty ? null : Map.of(_bindings),
      );
      if (!mounted) return;
      _dirty = false;
      setState(() => _submitting = false);
      AppSnack.success(context, 'Template submitted. Status: Pending review.');
      Navigator.pop(context, true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _submissionError = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _submissionError =
            'The template could not be submitted. Check the connection and try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final detail = data is Map ? data['detail']?.toString() : null;
    return switch (code) {
      'template_exists' =>
        'A template with that name + language already exists.',
      'whatsapp_not_configured' =>
        "WhatsApp isn't set up for your account yet.",
      'not_migrated' => "WhatsApp templates aren't enabled yet.",
      'components_not_migrated' =>
        'Header, footer and buttons aren’t enabled yet (a pending update).',
      'header_media_not_migrated' =>
        'Media headers aren’t enabled yet (a pending update).',
      'parameter_format_not_migrated' =>
        'Named variables and location headers aren’t enabled yet (a pending update).',
      'header_media_required' => 'Upload the header media before submitting.',
      'invalid_media_url' =>
        'That media couldn’t be verified — re-upload and try again.',
      'unsupported_media_type' => 'Use an image, a PDF, or an MP4 video.',
      'storage_unconfigured' =>
        'Media storage isn’t set up yet. Add the R2 public bucket in the backend.',
      'forbidden' => 'You don’t have permission to upload media.',
      'template_variable_format_mixed' =>
        'Use one variable style only — numbers like {{1}} or names like {{first_name}}.',
      'template_variable_name_invalid' =>
        'Variable names use lowercase letters, numbers and underscores.',
      'header_variable_limit' => 'A header can hold one variable.',
      'url_button_variable_position' => 'A dynamic link must end with {{1}}.',
      'template_media_upload_failed' =>
        'Meta could not accept the header media${detail != null && detail.isNotEmpty ? ': $detail' : ''}.',
      'template_language_deleting' =>
        'Meta is still deleting this template language. Use a new template name, or wait up to 4 weeks before reusing it.',
      'template_category_invalid' =>
        'Meta rejected this category. Select MARKETING and submit again.',
      'bsp_submit_failed' => _friendlyMetaSubmitError(detail),
      'invalid_body' => 'Please check the fields and try again.',
      _ => 'Could not submit the template.',
    };
  }

  String _friendlyMetaSubmitError(String? detail) {
    final d = detail ?? '';
    final lower = d.toLowerCase();
    if (lower.contains('message template category is invalid') ||
        lower.contains('use marketing as the category')) {
      return 'Meta rejected this category. Select MARKETING and submit again. '
          'If this same name/language was deleted or recategorised, Meta may lock category changes for up to 4 weeks.';
    }
    if (lower.contains('template') && lower.contains('being deleted')) {
      return 'Meta is still deleting an existing template with this name/language. '
          'Use a new template name or wait before submitting again.';
    }
    return 'Meta rejected the submission${d.isNotEmpty ? ': $d' : ''}.';
  }

  // ---- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmDiscard();
      },
      child: AppShell(
        activeNav: 'crm-settings',
        pageVisualId: 'crm-whatsapp-templates',
        child: LayoutBuilder(
          builder: (context, constraints) {
            final keyboardInset = MediaQuery.of(context).viewInsets.bottom;
            // Page gutter: the shared W4/W5 body contract (`D-401`) —
            // `context.workforceHeaderPadding` above,
            // `context.workforceBodyPadding` below, so the page title and every
            // form section start at the same x. The scroll view used to spend
            // one unbanded scale token on the left, the top and the right at
            // EVERY width: 24 on a 390px phone where the house convention is
            // 16, and 24 on a 1280px desktop where the frame asks for 28. It
            // now carries nothing but the bottom clearance (the old inset's
            // extra room under the composer, plus the software keyboard), so
            // the only horizontal inset on this page is the contract's. The
            // bottom the user sees is that clearance plus the body block's own
            // padY: 104 on the wide bands, exactly what it was, and 96 on a
            // phone, where the contract's padY is 16 rather than 24.
            //
            // This screen has a desktop frame and a dark twin and NO tablet or
            // mobile frame. The 600-1023 band takes the contract's tablet
            // number (28, which equals the desktop one) and the 320-599 row is
            // the house convention every other adopted body uses — not a frame
            // measurement.
            return ListView(
              key: submitTemplateScrollKey,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(bottom: 80 + keyboardInset),
              children: [
                Padding(
                  key: submitTemplateHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: _headerRow(),
                ),
                Padding(
                  key: submitTemplateBodyKey,
                  padding: context.workforceBodyPadding,
                  // The composer bands its two-column layout on the width it
                  // actually gets, not on the page width before the gutter —
                  // otherwise the preview column and the editing column are
                  // measured against 56px this block never hands them.
                  child: _bodyBlock(
                    constraints.maxWidth - context.workforceGutterX * 2,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// The one block under the page header: readiness preflight first, then the
  /// composer. [innerWidth] is the width inside the page gutter.
  Widget _bodyBlock(double innerWidth) {
    if (_connectionBusy) {
      return const SizedBox(
        height: 420,
        child: BrandLoadingView(message: 'Checking WhatsApp readiness...'),
      );
    }
    if (_connectionError != null) {
      return SizedBox(
        height: 420,
        child: AppErrorState(
          title: 'Could not check WhatsApp readiness',
          message: _connectionError!,
          onRetry: _loadConnection,
          scrollable: false,
        ),
      );
    }
    if (!_connectionReady) return _blockedConnectionSection();
    return _composer(innerWidth);
  }

  Widget _headerRow() => PageHeaderRow(
    title: Text(
      'Create WhatsApp template',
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
        label: 'Back to templates',
        icon: Icons.arrow_back_rounded,
        variant: AppButtonVariant.tertiary,
        forceIconOnly: context.isCompact,
        onPressed: _requestBack,
      ),
    ],
  );

  Widget _blockedConnectionSection() {
    final migrationMissing = _connection?.notMigrated == true;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: FormSection(
          title: migrationMissing
              ? 'WhatsApp templates are not enabled'
              : 'Connect WhatsApp before creating a template',
          icon: Icons.link_off_rounded,
          children: [
            Text(
              migrationMissing
                  ? 'This workspace still needs the WhatsApp template setup completed by an administrator.'
                  : 'A Cloud API connection with an access token, phone-number ID, and WABA ID is required.',
              style: TextStyle(
                color: context.colors.textSecondary,
                height: 1.45,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            AppActionRow(
              items: [
                AppActionItem(
                  key: const ValueKey('tpl-open-whatsapp-setup'),
                  label: 'Open WhatsApp setup',
                  icon: Icons.settings_outlined,
                  variant: AppButtonVariant.primary,
                  onPressed: () => context.go('/app/settings/whatsapp-connect'),
                ),
                AppActionItem(
                  key: const ValueKey('tpl-recheck-connection'),
                  label: 'Recheck connection',
                  icon: Icons.refresh_rounded,
                  onPressed: _loadConnection,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _composer(double width) {
    final wide = width >= 980;
    final editing = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _detailsSection(),
        const SizedBox(height: AppSpacing.lg),
        _messageSection(),
        if (_allKeys().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          _variablesSection(),
        ],
        const SizedBox(height: AppSpacing.lg),
        _buttonsSection(),
        const SizedBox(height: AppSpacing.lg),
        _submitSection(),
      ],
    );
    return Form(
      key: _formKey,
      autovalidateMode: _attemptedSubmit
          ? AutovalidateMode.onUserInteraction
          : AutovalidateMode.disabled,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _readinessSection(),
          const SizedBox(height: AppSpacing.lg),
          if (wide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: editing,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xl),
                SizedBox(width: 392, child: _previewSection()),
              ],
            )
          else
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _detailsSection(),
                    const SizedBox(height: AppSpacing.lg),
                    _messageSection(),
                    const SizedBox(height: AppSpacing.lg),
                    _previewSection(),
                    if (_allKeys().isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.lg),
                      _variablesSection(),
                    ],
                    const SizedBox(height: AppSpacing.lg),
                    _buttonsSection(),
                    const SizedBox(height: AppSpacing.lg),
                    _submitSection(),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _readinessSection() => FormSection(
    title: 'WhatsApp readiness',
    icon: _statusTrackingReady
        ? Icons.check_circle_outline_rounded
        : Icons.warning_amber_rounded,
    children: [
      _hint(
        _statusTrackingReady
            ? 'Connected. Submitted templates show as Pending review until Meta responds.'
            : 'You can submit now, but webhook verification or the app secret is incomplete — approval updates may not arrive automatically.',
      ),
      const SizedBox(height: AppSpacing.md),
      AppActionRow(
        items: [
          AppActionItem(
            key: const ValueKey('tpl-recheck-connection'),
            label: 'Recheck connection',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.tertiary,
            onPressed: _loadConnection,
          ),
          if (!_statusTrackingReady)
            AppActionItem(
              key: const ValueKey('tpl-open-whatsapp-setup'),
              label: 'Open WhatsApp setup',
              icon: Icons.settings_outlined,
              onPressed: () => context.go('/app/settings/whatsapp-connect'),
            ),
        ],
      ),
    ],
  );

  // ---- Form sections --------------------------------------------------------

  Widget _detailsSection() {
    return FormSection(
      title: 'Template details',
      icon: Icons.badge_outlined,
      children: [
        AppTextField(
          controller: _name,
          label: 'Template name',
          hint: 'order_ready — lowercase letters, numbers, underscores',
          icon: Icons.tag_rounded,
          textCapitalization: TextCapitalization.none,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp('[a-z0-9_]')),
            LengthLimitingTextInputFormatter(512),
          ],
          validator: _validateName,
          onChanged: (_) => _touch(),
        ),
        const SizedBox(height: AppSpacing.lg),
        LayoutBuilder(
          builder: (context, cc) {
            final lang = AppSearchableSelect<String>(
              value: _language,
              label: 'Language',
              icon: Icons.language_outlined,
              items: _languages,
              onChanged: (v) {
                _dirty = true;
                setState(() => _language = v ?? 'en');
              },
            );
            final cat = AppSearchableSelect<String>(
              value: _category,
              label: 'Category',
              icon: Icons.category_outlined,
              items: _categories,
              onChanged: (v) {
                _dirty = true;
                setState(() => _category = v ?? 'UTILITY');
              },
            );
            if (cc.maxWidth < 380) {
              return Column(
                children: [
                  lang,
                  const SizedBox(height: AppSpacing.lg),
                  cat,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: lang),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: cat),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _messageSection() {
    return FormSection(
      title: 'Message',
      icon: Icons.chat_bubble_outline_rounded,
      children: [
        _headerBlock(),
        const SizedBox(height: AppSpacing.lg),
        _variableToolbar(),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          key: const Key('tpl_body'),
          controller: _body,
          label: 'Message body',
          hint: _variableStyle == 'NUMBER'
              ? 'Hi {{1}}, your order {{2}} is ready.'
              : 'Hi {{first_name}}, your order {{order_id}} is ready.',
          maxLines: 6,
          alignLabelWithHint: true,
          inputFormatters: [LengthLimitingTextInputFormatter(1024)],
          validator: _validateBody,
          onChanged: (_) => _touch(),
        ),
        const SizedBox(height: AppSpacing.sm),
        _bodyMetaRow(),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _footer,
          label: 'Footer (optional)',
          hint: 'Reply STOP to opt out',
          icon: Icons.short_text_rounded,
          inputFormatters: [LengthLimitingTextInputFormatter(60)],
          onChanged: (_) => _touch(),
        ),
      ],
    );
  }

  /// Variable style + "Insert variable" for the body — the same control Meta's builder shows.
  Widget _variableToolbar() {
    return LayoutBuilder(
      builder: (context, cc) {
        final style = AppSearchableSelect<String>(
          key: const ValueKey('tpl-variable-style'),
          value: _variableStyle,
          label: 'Variable type',
          icon: Icons.data_object_rounded,
          items: _variableStyles,
          onChanged: (v) {
            _dirty = true;
            setState(() => _variableStyle = v ?? 'NUMBER');
          },
        );
        final insert = AppButton(
          key: const ValueKey('tpl-insert-body-variable'),
          label: 'Insert variable',
          icon: Icons.add_circle_outline_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: () => _insertVariable(_body, header: false),
        );
        if (cc.maxWidth < 440) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              style,
              const SizedBox(height: AppSpacing.sm),
              Align(alignment: Alignment.centerLeft, child: insert),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: style),
            const SizedBox(width: AppSpacing.md),
            insert,
          ],
        );
      },
    );
  }

  /// Character count + detected-variable chips under the body.
  Widget _bodyMetaRow() {
    final colors = context.colors;
    final keys = _bodyKeys();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: keys.isEmpty
              ? Text(
                  'No variables yet',
                  style: TextStyle(
                    color: colors.textTertiary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                )
              : Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    for (final k in keys)
                      AppChip(
                        label: waIsPositionalKey(k) ? '{{$k}}' : k,
                        variant: AppChipVariant.info,
                        icon: Icons.data_object_rounded,
                        dense: true,
                      ),
                  ],
                ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          '${_body.text.characters.length}/1024',
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  /// Header chooser: None / Text / Image / Video / Document / Location. Text shows a title field
  /// (with its own Insert variable); a media type shows an upload control; Location explains the
  /// pin arrives when sending. Only one header kind exists at a time (Meta's rule).
  Widget _headerBlock() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSearchableSelect<String>(
          key: const ValueKey('tpl-header-type'),
          value: _headerType,
          label: 'Header',
          icon: Icons.title_rounded,
          items: _headerTypes,
          onChanged: (v) {
            _dirty = true;
            setState(() {
              _headerType = v ?? 'NONE';
              if (_headerType != 'TEXT') _header.clear();
              if (!_isMediaHeader) {
                _headerMediaUrl = null;
                _headerMediaName = null;
              }
              _syncBindings();
            });
          },
        ),
        if (_isTextHeader) ...[
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('tpl-header-text'),
            controller: _header,
            label: 'Header text',
            hint: _variableStyle == 'NUMBER'
                ? 'Order {{1}} update'
                : 'Hello {{first_name}}',
            icon: Icons.title_rounded,
            inputFormatters: [LengthLimitingTextInputFormatter(60)],
            validator: _validateHeaderText,
            suffixIcon: IconButton(
              key: const ValueKey('tpl-insert-header-variable'),
              tooltip: 'Insert variable',
              onPressed: _headerKeys().isEmpty
                  ? () => _insertVariable(_header, header: true)
                  : null,
              icon: const Icon(Icons.add_circle_outline_rounded, size: 20),
            ),
            onChanged: (_) => _touch(),
          ),
        ],
        if (_isMediaHeader) ...[
          const SizedBox(height: AppSpacing.md),
          _mediaUploadControl(),
        ],
        if (_headerType == 'LOCATION') ...[
          const SizedBox(height: AppSpacing.md),
          _hint(
            'The map pin (coordinates, place name, address) is added each time this template is sent.',
          ),
        ],
      ],
    );
  }

  IconData _mediaTypeIcon() => switch (_headerType) {
    'IMAGE' => Icons.image_outlined,
    'VIDEO' => Icons.videocam_outlined,
    _ => Icons.description_outlined,
  };

  Widget _mediaUploadControl() {
    final colors = context.colors;
    final has = _headerMediaUrl != null;
    final label = _headerType == 'IMAGE'
        ? 'image'
        : (_headerType == 'VIDEO' ? 'video' : 'PDF');
    final hint = _headerType == 'IMAGE'
        ? 'PNG or JPG · up to 16 MB'
        : (_headerType == 'VIDEO' ? 'MP4 · up to 16 MB' : 'PDF · up to 16 MB');
    final description = Text(
      has
          ? (_headerMediaName ?? 'Uploaded')
          : 'Media sample — the $label Meta reviews and customers see by default.',
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: has ? colors.textPrimary : colors.textSecondary,
        fontSize: 13,
        height: 1.3,
        fontWeight: has ? FontWeight.w600 : FontWeight.w400,
      ),
    );
    final uploadButton = AppButton(
      key: const ValueKey('tpl-upload-media'),
      label: has ? 'Change' : 'Upload',
      icon: Icons.upload_outlined,
      variant: AppButtonVariant.secondary,
      keepLabelOnMobile: true,
      fullWidth: context.isCompact,
      loading: _mediaBusy,
      onPressed: _mediaBusy ? null : _pickHeaderMedia,
    );
    return Container(
      key: const ValueKey('tpl-media-sample'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: has
              ? AppColors.primary.withValues(alpha: 0.30)
              : colors.softBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                has ? Icons.check_circle_rounded : _mediaTypeIcon(),
                size: 20,
                color: has ? AppColors.primary : colors.textSecondary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: description),
              if (!context.isCompact) ...[
                const SizedBox(width: AppSpacing.sm),
                uploadButton,
              ],
            ],
          ),
          if (context.isCompact) ...[
            const SizedBox(height: AppSpacing.sm),
            uploadButton,
          ],
          const SizedBox(height: AppSpacing.xs),
          Text(
            hint,
            style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
          ),
          if (_attemptedSubmit && _mediaValidationMessage != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _mediaValidationMessage!,
              key: const Key('template_media_error'),
              style: const TextStyle(
                color: AppColors.error,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _pickHeaderMedia() async {
    if (_mediaBusy) return;
    final api = context.read<UploadApi>();
    setState(() => _mediaBusy = true);
    try {
      final picked = await pickTemplateMedia();
      if (picked == null) return; // cancelled
      if (picked.kind != _headerType) {
        if (mounted) {
          AppSnack.warning(
            context,
            'Pick a ${_headerType.toLowerCase()} file for this header.',
          );
        }
        return;
      }
      final url = await api.uploadTemplateMedia(picked);
      if (!mounted) return;
      _dirty = true;
      setState(() {
        _headerMediaUrl = url;
        _headerMediaName = picked.name;
      });
    } on MediaPickError catch (e) {
      if (mounted) AppSnack.warning(context, e.message);
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _errMsg(e));
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not upload the media. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _mediaBusy = false);
    }
  }

  /// One row per variable (header first) — bind it to a contact field so it auto-fills when
  /// sending, or leave it "Type when sending".
  Widget _variablesSection() {
    final keys = _allKeys();
    final items = _bindFieldItems();
    final headerKey = _headerBindingKey();
    return FormSection(
      title: 'Variables',
      icon: Icons.auto_awesome_rounded,
      children: [
        _hint(
          'Bound variables fill from the contact automatically; the rest are typed when sending.',
        ),
        const SizedBox(height: AppSpacing.md),
        for (var k = 0; k < keys.length; k++) ...[
          if (k > 0) const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            key: ValueKey('tpl-binding-${keys[k]}'),
            value: _bindings[keys[k]] ?? '__manual__',
            label: keys[k] == waHeaderBindingKey
                ? 'Fill header {{${_headerKeys().first}}} from'
                : waIsPositionalKey(keys[k])
                ? 'Fill {{${keys[k]}}} from'
                : 'Fill ${keys[k]}${keys[k] == headerKey ? ' (header + body)' : ''} from',
            icon: Icons.link_rounded,
            items: items,
            onChanged: (v) {
              _dirty = true;
              setState(() => _bindings[keys[k]] = v ?? '__manual__');
            },
          ),
        ],
      ],
    );
  }

  Widget _buttonsSection() {
    return FormSection(
      title: 'Buttons',
      subtitle: '${_buttons.length} of 3 added',
      icon: Icons.smart_button_outlined,
      children: [
        if (_category == 'AUTHENTICATION')
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _hint(
              'Add a "Copy code (OTP)" button so customers can copy their code.',
            ),
          ),
        for (int i = 0; i < _buttons.length; i++) ...[
          _buttonCard(i),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_buttons.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: Text(
              'No buttons yet — quick reply, website link, call, copy code or catalog.',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ),
        if (_buttons.length < 3)
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: 'Add button',
              icon: Icons.add_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              onPressed: _addButton,
            ),
          ),
      ],
    );
  }

  Widget _buttonCard(int i) {
    final colors = context.colors;
    final d = _buttons[i];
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
              Text(
                'Button ${i + 1}',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.3,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Remove button',
                visualDensity: VisualDensity.compact,
                onPressed: () => _removeButton(i),
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          AppSearchableSelect<String>(
            value: d.type.apiValue,
            label: 'Type',
            icon: Icons.smart_button_outlined,
            items: _buttonTypes,
            onChanged: (v) {
              final nt = _typeFromApi(v);
              if (nt == d.type) return;
              _dirty = true;
              setState(() {
                d.type = nt;
                // Label + url/phone are type-specific — reset them on a real type change.
                d.text.clear();
                d.value.clear();
                d.urlExample.clear();
              });
            },
          ),
          if (d.type == WaButtonType.copyCode)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(
                'WhatsApp shows a fixed "Copy code" button; the code is typed when sending.',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            )
          else ...[
            const SizedBox(height: AppSpacing.sm),
            AppTextField(
              controller: d.text,
              label: 'Button text',
              hint: d.type == WaButtonType.url
                  ? 'Visit website'
                  : d.type == WaButtonType.catalog
                  ? 'View catalog'
                  : 'Yes, confirm',
              inputFormatters: [LengthLimitingTextInputFormatter(25)],
              validator: (value) => _validateButtonText(d, value),
              onChanged: (_) => _touch(),
            ),
            if (d.type == WaButtonType.url) ...[
              const SizedBox(height: AppSpacing.sm),
              AppTextField(
                controller: d.value,
                label: 'Website link',
                hint:
                    'https://shop.in/track/{{1}} — end with {{1}} for a dynamic link',
                icon: Icons.link_rounded,
                keyboardType: TextInputType.url,
                validator: (value) => _validateButtonValue(d, value),
                onChanged: (_) => _touch(),
              ),
              if (d.hasUrlVariable) ...[
                const SizedBox(height: AppSpacing.sm),
                AppTextField(
                  key: ValueKey('tpl-button-$i-url-example'),
                  controller: d.urlExample,
                  label: 'Sample link for Meta review',
                  hint: 'https://shop.in/track/ORD-10421',
                  icon: Icons.fact_check_outlined,
                  keyboardType: TextInputType.url,
                  validator: (value) => _validateUrlExample(d, value),
                  onChanged: (_) => _touch(),
                ),
              ],
            ],
            if (d.type == WaButtonType.phoneNumber) ...[
              const SizedBox(height: AppSpacing.sm),
              AppTextField(
                controller: d.value,
                label: 'Phone number',
                hint: '+919876543210',
                icon: Icons.call_outlined,
                keyboardType: TextInputType.phone,
                validator: (value) => _validateButtonValue(d, value),
                onChanged: (_) => _touch(),
              ),
            ],
            if (d.type == WaButtonType.catalog)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  'Opens your business’s WhatsApp catalogue. Connect a catalogue in Meta Commerce Manager first.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _submitSection() => FormSection(
    title: 'Review and submit',
    icon: Icons.fact_check_outlined,
    children: [
      if (_submissionError != null) ...[
        Semantics(
          liveRegion: true,
          child: Text(
            _submissionError!,
            key: const Key('template_submission_error'),
            style: const TextStyle(
              color: AppColors.error,
              fontWeight: FontWeight.w700,
              height: 1.4,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
      ],
      AppButton(
        label: _submitting ? 'Submitting…' : 'Submit for review',
        icon: Icons.send_rounded,
        fullWidth: true,
        loading: _submitting,
        onPressed: _submitting ? null : _submit,
      ),
    ],
  );

  Widget _hint(String text) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.sm,
    ),
    decoration: BoxDecoration(
      color: AppColors.primary.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border.all(color: AppColors.primary.withValues(alpha: 0.12)),
    ),
    child: Row(
      children: [
        const Icon(
          Icons.info_outline_rounded,
          size: 15,
          color: AppColors.primary,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ),
      ],
    ),
  );

  // ---- Live WhatsApp preview ------------------------------------------------

  Widget _previewSection() {
    final buttons = _buttons.map((d) => d.toModel()).toList();
    return FormSection(
      title: 'Live preview',
      icon: Icons.smartphone_outlined,
      children: [
        WhatsAppMessagePreview(
          headerType: _headerType == 'NONE' ? null : _headerType,
          headerText: _isTextHeader ? _header.text : null,
          headerMediaUrl: _headerMediaUrl,
          headerMediaName: _headerMediaName,
          body: _body.text,
          footerText: _footer.text,
          buttons: buttons,
        ),
      ],
    );
  }
}
