/// A WhatsApp message template (§7.6, Day 73-74; named variables / location / media samples
/// 22-Aug-2026). Mirrors a `/v1/whatsapp/templates` row.
enum WaTemplateStatus { pending, approved, rejected, paused, disabled, unknown }

extension WaTemplateStatusX on WaTemplateStatus {
  String get label => switch (this) {
    WaTemplateStatus.pending => 'Pending review',
    WaTemplateStatus.approved => 'Approved',
    WaTemplateStatus.rejected => 'Rejected',
    WaTemplateStatus.paused => 'Paused',
    WaTemplateStatus.disabled => 'Disabled',
    WaTemplateStatus.unknown => 'Unknown',
  };
}

WaTemplateStatus _statusFrom(String? s) => switch (s) {
  'pending' => WaTemplateStatus.pending,
  'approved' => WaTemplateStatus.approved,
  'rejected' => WaTemplateStatus.rejected,
  'paused' => WaTemplateStatus.paused,
  'disabled' => WaTemplateStatus.disabled,
  _ => WaTemplateStatus.unknown,
};

/// A template button. WhatsApp allows quick-replies, URL/phone call-to-actions, and the
/// AUTHENTICATION one-time-code copy button.
enum WaButtonType { quickReply, url, phoneNumber, copyCode, catalog, unknown }

extension WaButtonTypeX on WaButtonType {
  /// The string the backend's zod `buttonSchema` expects / returns.
  String get apiValue => switch (this) {
    WaButtonType.url => 'URL',
    WaButtonType.phoneNumber => 'PHONE_NUMBER',
    WaButtonType.copyCode => 'COPY_CODE',
    WaButtonType.catalog => 'CATALOG',
    WaButtonType.quickReply || WaButtonType.unknown => 'QUICK_REPLY',
  };

  String get label => switch (this) {
    WaButtonType.url => 'Visit website',
    WaButtonType.phoneNumber => 'Call phone',
    WaButtonType.copyCode => 'Copy code (OTP)',
    WaButtonType.catalog => 'View catalog',
    WaButtonType.quickReply || WaButtonType.unknown => 'Quick reply',
  };
}

WaButtonType _btnTypeFrom(String? s) => switch (s) {
  'URL' => WaButtonType.url,
  'PHONE_NUMBER' => WaButtonType.phoneNumber,
  'COPY_CODE' => WaButtonType.copyCode,
  'CATALOG' => WaButtonType.catalog,
  'QUICK_REPLY' => WaButtonType.quickReply,
  _ => WaButtonType.unknown,
};

/// Matches `{{1}}` and `{{first_name}}` alike.
final RegExp waTemplateVariableRe = RegExp(r'\{\{\s*([A-Za-z0-9_]+)\s*\}\}');

/// Matches the single `{{1}}` a dynamic URL button may end with.
final RegExp _urlVariableRe = RegExp(r'\{\{\s*1\s*\}\}');

bool waIsPositionalKey(String key) => RegExp(r'^\d+$').hasMatch(key);

/// Ordered, de-duplicated variable keys in [text] — `['1','2']` for numbered templates, the
/// names in first-appearance order for named ones (same parser as the backend).
List<String> waTemplateVariables(String? text) {
  final keys = <String>[];
  final seen = <String>{};
  for (final m in waTemplateVariableRe.allMatches(text ?? '')) {
    final key = m.group(1)!;
    if (seen.add(key)) keys.add(key);
  }
  if (keys.every(waIsPositionalKey)) {
    // Numeric order without int.parse (a pathological 40-digit "{{n}}" must not throw mid-keystroke).
    String strip(String k) => k.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    keys.sort((a, b) {
      final la = strip(a);
      final lb = strip(b);
      return la.length != lb.length
          ? la.length.compareTo(lb.length)
          : la.compareTo(lb);
    });
  }
  return keys;
}

/// The variable_map key under which a POSITIONAL text-header `{{1}}` is bound — it is a separate
/// Meta parameter from body `{{1}}`, so it never shares the body's binding. Named header variables
/// keep their own name (a header and body `{{first_name}}` are legitimately one value).
const String waHeaderBindingKey = 'header';

/// Substitute `{{key}}` in [text] with [values]; an unfilled key keeps its placeholder so a
/// preview shows what is still missing.
String waFillTemplate(String? text, Map<String, String> values) =>
    (text ?? '').replaceAllMapped(waTemplateVariableRe, (m) {
      final v = values[m.group(1)!];
      return (v == null || v.trim().isEmpty) ? m.group(0)! : v;
    });

class WaTemplateButton {
  const WaTemplateButton({
    required this.type,
    this.text = '',
    this.url,
    this.phoneNumber,
    this.urlExample,
  });

  final WaButtonType type;
  final String text; // empty for COPY_CODE (Meta supplies "Copy code")
  final String? url;
  final String? phoneNumber;

  /// For a dynamic link (`…/{{1}}`): the full sample URL Meta reviews.
  final String? urlExample;

  /// A URL button whose link ends in `{{1}}` — the suffix is supplied at send time.
  bool get hasUrlVariable =>
      type == WaButtonType.url && _urlVariableRe.hasMatch(url ?? '');

  factory WaTemplateButton.fromJson(Map<String, dynamic> j) => WaTemplateButton(
    type: _btnTypeFrom(j['type']?.toString()),
    text: (j['text'] ?? '').toString(),
    url: j['url']?.toString(),
    phoneNumber: j['phone_number']?.toString(),
    urlExample: (j['url_example']?.toString().isNotEmpty ?? false)
        ? j['url_example'].toString()
        : null,
  );

  /// The request shape the backend's `buttonSchema` accepts.
  Map<String, dynamic> toApi() => switch (type) {
    WaButtonType.url => {
      'type': 'URL',
      'text': text,
      'url': url ?? '',
      if (hasUrlVariable && (urlExample?.trim().isNotEmpty ?? false))
        'url_example': urlExample!.trim(),
    },
    WaButtonType.phoneNumber => {
      'type': 'PHONE_NUMBER',
      'text': text,
      'phone_number': phoneNumber ?? '',
    },
    WaButtonType.copyCode => {'type': 'COPY_CODE'},
    WaButtonType.catalog => {'type': 'CATALOG', 'text': text},
    WaButtonType.quickReply ||
    WaButtonType.unknown => {'type': 'QUICK_REPLY', 'text': text},
  };

  /// What the button shows in the WhatsApp UI (the copy-code button has fixed text).
  String get displayText => type == WaButtonType.copyCode
      ? 'Copy code'
      : (text.isEmpty ? type.label : text);

  WaTemplateButton copyWith({
    WaButtonType? type,
    String? text,
    String? url,
    String? phoneNumber,
    String? urlExample,
  }) => WaTemplateButton(
    type: type ?? this.type,
    text: text ?? this.text,
    url: url ?? this.url,
    phoneNumber: phoneNumber ?? this.phoneNumber,
    urlExample: urlExample ?? this.urlExample,
  );
}

/// A send-time button input the sender must fill: a dynamic-link suffix or an OTP copy code.
class WaTemplateButtonInput {
  const WaTemplateButtonInput({
    required this.index,
    required this.kind,
    required this.text,
    this.url,
  });

  final int index;
  final String kind; // url | copy_code
  final String text;
  final String? url;

  bool get isUrl => kind == 'url';
}

/// A map pin for a LOCATION-header template send.
class WaSendLocation {
  const WaSendLocation({
    required this.latitude,
    required this.longitude,
    this.name,
    this.address,
  });

  final double latitude;
  final double longitude;
  final String? name;
  final String? address;

  Map<String, dynamic> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
    if (name != null && name!.trim().isNotEmpty) 'name': name!.trim(),
    if (address != null && address!.trim().isNotEmpty)
      'address': address!.trim(),
  };
}

class WhatsAppTemplate {
  const WhatsAppTemplate({
    required this.id,
    required this.name,
    required this.language,
    required this.category,
    required this.body,
    required this.status,
    this.headerText,
    this.headerType,
    this.headerMediaUrl,
    this.footerText,
    this.buttons = const [],
    this.variableMap,
    this.parameterFormat,
    this.qualityRating,
    this.rejectionReason,
    this.metaTemplateId,
    this.submittedVia,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String language;
  final String category; // MARKETING | UTILITY | AUTHENTICATION
  final String body;
  final WaTemplateStatus status;
  final String? headerText; // TEXT header (null = none); may hold ONE variable
  final String?
  headerType; // TEXT | IMAGE | VIDEO | DOCUMENT | LOCATION (null = no header)
  final String?
  headerMediaUrl; // public R2 URL for an IMAGE/VIDEO/DOCUMENT header [Slice B]
  final String? footerText;
  final List<WaTemplateButton> buttons;

  /// Per-variable binding: variable key (`'1'`, `'2'` or `'first_name'`) → a CRM field
  /// ('name'…), custom field (`cf:<key>`), or '__manual__'. Null = no bindings (manual at send).
  final Map<String, String>? variableMap;

  /// POSITIONAL (`{{1}}`) or NAMED (`{{first_name}}`); derived from the text when absent.
  final String? parameterFormat;
  final String? qualityRating; // HIGH | MEDIUM | LOW (null until Meta reports)
  final String? rejectionReason;
  final String? metaTemplateId;
  final String? submittedVia;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  // ---- Send-time shape ------------------------------------------------------

  /// Ordered body variable keys.
  List<String> get bodyVariables => waTemplateVariables(body);

  /// The one variable a TEXT header may carry (null when none).
  String? get headerVariable {
    if (headerType != null && headerType != 'TEXT') return null;
    final keys = waTemplateVariables(headerText);
    return keys.isEmpty ? null : keys.first;
  }

  /// The binding / fill key for the header variable: [waHeaderBindingKey] when positional, else
  /// the variable's own name. Null when the header has no variable.
  String? get headerFillKey {
    final v = headerVariable;
    if (v == null) return null;
    return waIsPositionalKey(v) ? waHeaderBindingKey : v;
  }

  bool get isNamed =>
      parameterFormat == 'NAMED' ||
      bodyVariables.any((k) => !waIsPositionalKey(k)) ||
      (headerVariable != null && !waIsPositionalKey(headerVariable!));

  bool get hasMediaHeader =>
      headerType == 'IMAGE' ||
      headerType == 'VIDEO' ||
      headerType == 'DOCUMENT';

  bool get hasLocationHeader => headerType == 'LOCATION';

  /// Buttons the sender fills per message (dynamic link suffix, OTP copy code).
  List<WaTemplateButtonInput> get buttonInputs => [
    for (var i = 0; i < buttons.length; i++)
      if (buttons[i].hasUrlVariable)
        WaTemplateButtonInput(
          index: i,
          kind: 'url',
          text: buttons[i].text,
          url: buttons[i].url,
        )
      else if (buttons[i].type == WaButtonType.copyCode)
        WaTemplateButtonInput(index: i, kind: 'copy_code', text: 'Copy code'),
  ];

  /// True when sending needs ANY input beyond picking the template.
  bool get needsSendInput =>
      bodyVariables.isNotEmpty ||
      headerVariable != null ||
      hasLocationHeader ||
      (hasMediaHeader && headerMediaUrl == null) ||
      buttonInputs.isNotEmpty;

  /// Human label for the header kind (chips, details).
  String? get headerKindLabel => switch (headerType) {
    'TEXT' => 'Text header',
    'IMAGE' => 'Image header',
    'VIDEO' => 'Video header',
    'DOCUMENT' => 'Document header',
    'LOCATION' => 'Location header',
    _ => null,
  };

  factory WhatsAppTemplate.fromJson(Map<String, dynamic> j) => WhatsAppTemplate(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    language: (j['language'] ?? '').toString(),
    category: (j['category'] ?? '').toString(),
    body: (j['body'] ?? '').toString(),
    status: _statusFrom(j['status']?.toString()),
    headerText: (j['header_text']?.toString().isNotEmpty ?? false)
        ? j['header_text'].toString()
        : null,
    headerType: (j['header_type']?.toString().isNotEmpty ?? false)
        ? j['header_type'].toString()
        : null,
    headerMediaUrl: (j['header_media_url']?.toString().isNotEmpty ?? false)
        ? j['header_media_url'].toString()
        : null,
    footerText: (j['footer_text']?.toString().isNotEmpty ?? false)
        ? j['footer_text'].toString()
        : null,
    buttons: ((j['buttons'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => WaTemplateButton.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    variableMap: _varMapFrom(j['variable_map']),
    parameterFormat: (j['parameter_format']?.toString().isNotEmpty ?? false)
        ? j['parameter_format'].toString()
        : null,
    qualityRating: j['quality_rating']?.toString(),
    rejectionReason: j['rejection_reason']?.toString(),
    metaTemplateId: j['meta_template_id']?.toString(),
    submittedVia: j['submitted_via']?.toString(),
    createdAt: _date(j['created_at']),
    updatedAt: _date(j['updated_at']),
  );

  static DateTime? _date(Object? raw) => raw is String && raw.isNotEmpty
      ? DateTime.tryParse(raw)?.toLocal()
      : null;

  /// Parse the stored `{"1":"name","first_name":"first_name"}` JSON object into a string-keyed
  /// map. Tolerant: empty values are skipped; an empty/absent map → null.
  static Map<String, String>? _varMapFrom(dynamic v) {
    if (v is! Map) return null;
    final out = <String, String>{};
    v.forEach((k, val) {
      final key = k.toString().trim();
      final value = val?.toString().trim() ?? '';
      if (key.isNotEmpty && value.isNotEmpty) out[key] = value;
    });
    return out.isEmpty ? null : out;
  }
}
