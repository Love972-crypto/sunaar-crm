import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/whatsapp_template.dart';
import '../services/upload_api.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'form_section.dart';
import 'whatsapp_message_preview.dart';

/// Everything a sender supplied for one template message.
class WaTemplateSendInput {
  const WaTemplateSendInput({
    this.bodyValues = const {},
    this.headerValue,
    this.headerMediaUrl,
    this.headerMediaName,
    this.location,
    this.buttonValues = const {},
  });

  /// Variable key → value (keys are `'1'`,`'2'` or the named keys).
  final Map<String, String> bodyValues;
  final String? headerValue;
  final String? headerMediaUrl; // null = the template's own media
  final String? headerMediaName;
  final WaSendLocation? location;
  final Map<int, String> buttonValues;

  /// Ordered positional values for a numbered template (null for named ones).
  List<String>? positionalParams(WhatsAppTemplate t) {
    if (t.isNamed) return null;
    return [for (final k in t.bodyVariables) bodyValues[k] ?? ''];
  }

  Map<String, String>? namedParams(WhatsAppTemplate t) => t.isNamed
      ? {for (final k in t.bodyVariables) k: bodyValues[k] ?? ''}
      : null;

  List<String?>? buttonParams(WhatsAppTemplate t) {
    if (t.buttonInputs.isEmpty) return null;
    final count = t.buttons.length;
    return [for (var i = 0; i < count; i++) buttonValues[i]];
  }

  /// All values the preview/thread substitution needs (body + header variable).
  Map<String, String> previewValues(WhatsAppTemplate t) => {
    ...bodyValues,
    if (t.headerVariable != null && headerValue != null)
      t.headerVariable!: headerValue!,
  };
}

/// Opens the send-time fill sheet for [template]: body/header variables (pre-filled from
/// [prefill], the contact's bound fields), a media change for media headers, the map pin for
/// a LOCATION header, and per-button inputs (dynamic link suffix / OTP code) — with a live
/// WhatsApp preview. Returns null when dismissed.
Future<WaTemplateSendInput?> showWhatsAppTemplateFillSheet(
  BuildContext context, {
  required WhatsAppTemplate template,
  Map<String, String> prefill = const {},
}) => showAppSideSheet<WaTemplateSendInput>(
  context,
  child: _TemplateFillSheet(template: template, prefill: prefill),
);

class _TemplateFillSheet extends StatefulWidget {
  const _TemplateFillSheet({required this.template, required this.prefill});

  final WhatsAppTemplate template;
  final Map<String, String> prefill;

  @override
  State<_TemplateFillSheet> createState() => _TemplateFillSheetState();
}

class _TemplateFillSheetState extends State<_TemplateFillSheet> {
  late final Map<String, TextEditingController> _values;
  late final Map<int, TextEditingController> _buttonValues;
  final _lat = TextEditingController();
  final _lng = TextEditingController();
  final _locName = TextEditingController();
  final _locAddress = TextEditingController();
  late final Set<String> _autoFilled;
  String? _mediaUrl;
  String? _mediaName;
  bool _mediaBusy = false;
  bool _locating = false;
  bool _attempted = false;
  String _prevLat = '';

  WhatsAppTemplate get t => widget.template;

  /// Fill keys: the header's own key first (`header` for a positional {{1}}), then the body's.
  List<String> get _variableKeys => [
    if (t.headerFillKey != null) t.headerFillKey!,
    for (final k in t.bodyVariables)
      if (k != t.headerFillKey) k,
  ];

  Map<String, String> get _headerPreviewValues {
    final key = t.headerFillKey;
    final raw = t.headerVariable;
    if (key == null || raw == null) return const {};
    final v = _values[key]?.text.trim() ?? '';
    return v.isEmpty ? const {} : {raw: v};
  }

  @override
  void initState() {
    super.initState();
    _values = {
      for (final k in _variableKeys)
        k: TextEditingController(text: (widget.prefill[k] ?? '').trim()),
    };
    _autoFilled = {
      for (final k in _variableKeys)
        if ((widget.prefill[k] ?? '').trim().isNotEmpty) k,
    };
    _buttonValues = {
      for (final b in t.buttonInputs) b.index: TextEditingController(),
    };
    _mediaUrl = t.headerMediaUrl;
  }

  @override
  void dispose() {
    for (final c in _values.values) {
      c.dispose();
    }
    for (final c in _buttonValues.values) {
      c.dispose();
    }
    _lat.dispose();
    _lng.dispose();
    _locName.dispose();
    _locAddress.dispose();
    super.dispose();
  }

  Map<String, String> get _filled => {
    for (final e in _values.entries)
      if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
  };

  WaSendLocation? get _location {
    final lat = double.tryParse(_lat.text.trim());
    final lng = double.tryParse(_lng.text.trim());
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    // Meta's location header needs all four: coordinates, place name and address.
    if (_locName.text.trim().isEmpty || _locAddress.text.trim().isEmpty) {
      return null;
    }
    return WaSendLocation(
      latitude: lat,
      longitude: lng,
      name: _locName.text.trim(),
      address: _locAddress.text.trim(),
    );
  }

  bool get _pinValid {
    final lat = double.tryParse(_lat.text.trim());
    final lng = double.tryParse(_lng.text.trim());
    return lat != null &&
        lng != null &&
        lat >= -90 &&
        lat <= 90 &&
        lng >= -180 &&
        lng <= 180;
  }

  bool get _complete {
    if (_variableKeys.any((k) => _values[k]!.text.trim().isEmpty)) return false;
    if (t.hasLocationHeader && _location == null) return false;
    if (t.hasMediaHeader && (_mediaUrl ?? '').isEmpty) return false;
    if (t.buttonInputs.any(
      (b) => _buttonValues[b.index]!.text.trim().isEmpty,
    )) {
      return false;
    }
    return true;
  }

  String _labelFor(String key) {
    if (key == waHeaderBindingKey) {
      return 'Header value for {{${t.headerVariable}}}';
    }
    if (waIsPositionalKey(key)) return 'Value for {{$key}}';
    final words = key.replaceAll('_', ' ');
    return '${words[0].toUpperCase()}${words.substring(1)}';
  }

  Future<void> _changeMedia() async {
    if (_mediaBusy) return;
    final api = context.read<UploadApi>();
    setState(() => _mediaBusy = true);
    try {
      final picked = await pickTemplateMedia();
      if (picked == null) return;
      if (picked.kind != t.headerType) {
        if (mounted) {
          AppSnack.warning(
            context,
            'Pick a ${t.headerType!.toLowerCase()} file for this header.',
          );
        }
        return;
      }
      // Senders upload under their own purpose (template_media presign is admin-only).
      final url = await api.uploadTemplateMedia(
        picked,
        purpose: 'template_send_media',
      );
      if (!mounted) return;
      setState(() {
        _mediaUrl = url;
        _mediaName = picked.name;
      });
    } on MediaPickError catch (e) {
      if (mounted) AppSnack.warning(context, e.message);
    } on DioException {
      if (mounted) AppSnack.error(context, 'Could not upload the file.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not upload the file.');
    } finally {
      if (mounted) setState(() => _mediaBusy = false);
    }
  }

  void _resetMedia() => setState(() {
    _mediaUrl = t.headerMediaUrl;
    _mediaName = null;
  });

  Future<void> _useMyLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) {
          AppSnack.warning(
            context,
            'Location permission is off — type the coordinates instead.',
          );
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      if (!mounted) return;
      setState(() {
        _lat.text = pos.latitude.toStringAsFixed(6);
        _lng.text = pos.longitude.toStringAsFixed(6);
      });
    } catch (_) {
      if (mounted) {
        AppSnack.warning(
          context,
          'Could not read your location — type the coordinates instead.',
        );
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// Accepts a pasted "26.9124, 75.7873" pair in the latitude field — only on a paste (a
  /// multi-character change), never while digits are typed one by one.
  void _onLatChanged(String v) {
    final pasted = (v.length - _prevLat.length).abs() > 1;
    _prevLat = v;
    final parts = v.split(',');
    if (pasted &&
        parts.length == 2 &&
        double.tryParse(parts[0].trim()) != null &&
        double.tryParse(parts[1].trim()) != null) {
      _lat.text = parts[0].trim();
      _lng.text = parts[1].trim();
      _lat.selection = TextSelection.collapsed(offset: _lat.text.length);
    }
    setState(() {});
  }

  void _send() {
    setState(() => _attempted = true);
    if (!_complete) {
      AppSnack.warning(context, 'Fill the highlighted fields before sending.');
      return;
    }
    final header = t.headerFillKey;
    final body = {for (final k in t.bodyVariables) k: _values[k]!.text.trim()};
    Navigator.of(context).pop(
      WaTemplateSendInput(
        bodyValues: body,
        headerValue: header == null ? null : _values[header]!.text.trim(),
        headerMediaUrl: _mediaUrl == t.headerMediaUrl ? null : _mediaUrl,
        headerMediaName: _mediaName,
        location: t.hasLocationHeader ? _location : null,
        buttonValues: {
          for (final e in _buttonValues.entries)
            if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final filled = _filled;
    return AppSideSheetScaffold(
      title: 'Send “${t.name}”',
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: AppButton(
            key: const ValueKey('template-fill-send'),
            label: 'Send',
            icon: Icons.send_rounded,
            fullWidth: true,
            onPressed: _send,
          ),
        ),
      ),
      // One scroll view (not a lazy list): every input is mounted, so validation, the live
      // preview and tests see the whole form regardless of viewport height.
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            WhatsAppMessagePreview(
              body: t.body,
              headerType: t.headerType,
              headerText: t.headerText,
              headerMediaUrl: _mediaUrl,
              headerMediaName: _mediaName,
              footerText: t.footerText,
              buttons: t.buttons,
              values: filled,
              headerValues: _headerPreviewValues,
              locationName: _locName.text,
              locationAddress: _locAddress.text,
              buttonValues: {
                for (final e in _buttonValues.entries)
                  if (e.value.text.trim().isNotEmpty)
                    e.key: e.value.text.trim(),
              },
            ),
            if (_variableKeys.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Message values',
                icon: Icons.data_object_rounded,
                embedded: true,
                children: [
                  for (final k in _variableKeys) ...[
                    AppTextField(
                      key: ValueKey('template-fill-$k'),
                      controller: _values[k]!,
                      label: _labelFor(k),
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(
                          k == t.headerFillKey ? 60 : 1024,
                        ),
                      ],
                      suffixIcon: _autoFilled.contains(k)
                          ? const Tooltip(
                              message: 'Auto-filled from contact',
                              child: Icon(
                                Icons.auto_awesome_rounded,
                                size: 17,
                                color: AppColors.primary,
                              ),
                            )
                          : null,
                      errorText: _attempted && _values[k]!.text.trim().isEmpty
                          ? 'Required'
                          : null,
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                ],
              ),
            ],
            if (t.hasMediaHeader) ...[
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: t.headerKindLabel ?? 'Media',
                icon: switch (t.headerType) {
                  'VIDEO' => Icons.videocam_outlined,
                  'DOCUMENT' => Icons.description_outlined,
                  _ => Icons.image_outlined,
                },
                embedded: true,
                children: [
                  Row(
                    children: [
                      Icon(
                        (_mediaUrl ?? '').isEmpty
                            ? Icons.warning_amber_rounded
                            : _mediaUrl == t.headerMediaUrl
                            ? Icons.bookmark_added_outlined
                            : Icons.check_circle_rounded,
                        size: 20,
                        color: (_mediaUrl ?? '').isEmpty
                            ? AppColors.warning
                            : AppColors.primary,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          (_mediaUrl ?? '').isEmpty
                              ? 'No media on this template — upload one'
                              : _mediaUrl == t.headerMediaUrl
                              ? 'Template media'
                              : (_mediaName ?? 'New file'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      if (_mediaUrl != t.headerMediaUrl)
                        AppButton(
                          label: 'Use template media',
                          icon: Icons.undo_rounded,
                          variant: AppButtonVariant.tertiary,
                          forceIconOnly: true,
                          onPressed: _resetMedia,
                        ),
                      AppButton(
                        key: const ValueKey('template-fill-change-media'),
                        label: (_mediaUrl ?? '').isEmpty ? 'Upload' : 'Change',
                        icon: Icons.upload_outlined,
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        loading: _mediaBusy,
                        onPressed: _mediaBusy ? null : _changeMedia,
                      ),
                    ],
                  ),
                  if (_attempted && (_mediaUrl ?? '').isEmpty) ...[
                    const SizedBox(height: AppSpacing.xs),
                    const Text(
                      'Upload the header media before sending.',
                      style: TextStyle(
                        color: AppColors.error,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ],
            if (t.hasLocationHeader) ...[
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Location pin',
                icon: Icons.location_on_outlined,
                embedded: true,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: AppTextField(
                          key: const ValueKey('template-fill-lat'),
                          controller: _lat,
                          label: 'Latitude',
                          hint: '26.9124 or “26.9124, 75.7873”',
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                            signed: true,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9.,\- ]'),
                            ),
                          ],
                          errorText: _attempted && !_pinValid
                              ? 'Enter a valid pin'
                              : null,
                          onChanged: _onLatChanged,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: AppTextField(
                          key: const ValueKey('template-fill-lng'),
                          controller: _lng,
                          label: 'Longitude',
                          hint: '75.7873',
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                            signed: true,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9.\-]'),
                            ),
                          ],
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AppButton(
                      key: const ValueKey('template-fill-my-location'),
                      label: 'Use my location',
                      icon: Icons.my_location_rounded,
                      variant: AppButtonVariant.secondary,
                      keepLabelOnMobile: true,
                      loading: _locating,
                      onPressed: _locating ? null : _useMyLocation,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    key: const ValueKey('template-fill-loc-name'),
                    controller: _locName,
                    label: 'Place name',
                    hint: 'Anvatrix office',
                    inputFormatters: [LengthLimitingTextInputFormatter(200)],
                    errorText: _attempted && _locName.text.trim().isEmpty
                        ? 'Required'
                        : null,
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    key: const ValueKey('template-fill-loc-address'),
                    controller: _locAddress,
                    label: 'Address',
                    hint: 'MI Road, Jaipur',
                    inputFormatters: [LengthLimitingTextInputFormatter(300)],
                    errorText: _attempted && _locAddress.text.trim().isEmpty
                        ? 'Required'
                        : null,
                    onChanged: (_) => setState(() {}),
                  ),
                ],
              ),
            ],
            if (t.buttonInputs.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Buttons',
                icon: Icons.smart_button_outlined,
                embedded: true,
                children: [
                  for (final b in t.buttonInputs) ...[
                    AppTextField(
                      key: ValueKey('template-fill-button-${b.index}'),
                      controller: _buttonValues[b.index]!,
                      label: b.isUrl
                          ? '${b.text} — link ending'
                          : 'Code to copy',
                      hint: b.isUrl ? 'ORD-10421' : '482913',
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(b.isUrl ? 512 : 15),
                      ],
                      errorText:
                          _attempted &&
                              _buttonValues[b.index]!.text.trim().isEmpty
                          ? 'Required'
                          : null,
                      onChanged: (_) => setState(() {}),
                    ),
                    if (b.isUrl && b.url != null) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        b.url!.replaceAll(
                          RegExp(r'\{\{\s*1\s*\}\}'),
                          _buttonValues[b.index]!.text.trim().isEmpty
                              ? '…'
                              : _buttonValues[b.index]!.text.trim(),
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.md),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
