/// A lead / customer row as returned by `GET /v1/customers` (the `LIST_COLS`
/// projection in src/routes/customers.js). In Anvatrix a "lead" is simply a
/// customer at `lifecycle_stage = 'lead'`. Only list-relevant fields modelled.
class Customer {
  final String id;
  final String name;
  final String? phone;
  final String? email;
  final String lifecycleStage; // lead · opportunity · customer · won · lost
  final String? temperature; // cold · warm · hot
  final String? city;
  final List<String> tags;
  final int? score; // rule-based lead score (0–100) — from customers.score_computed (D166)
  final Map<String, dynamic>? scoreBreakdown; // per-component points behind [score] (D166)
  final DateTime? nextFollowUpAt;
  final DateTime? lastContactedAt;
  final DateTime? createdAt;
  final DateTime? stageEnteredAt; // when it entered its current stage (Day-19 aging)
  final String? notes; // only present on the detail endpoint

  // Personal (Day-14 follow-up). dob/doa are DATE columns (no time); gender is free
  // text (client constrains the set); maritalStatus is the marital_status enum.
  final String? gender;
  final DateTime? dob;
  final DateTime? doa; // anniversary
  final String? maritalStatus; // single | married | divorced | widowed | unknown

  /// Industry custom-field VALUES (key → value), present on the detail endpoint
  /// (`GET /v1/customers/:id`). Empty on list rows and for non-template tenants.
  final Map<String, dynamic> customFields;

  /// Lead source — the latest `customer_sources.source` (e.g. `fb_lead_ads`, `website_form`,
  /// `whatsapp_inbound`). Returned on both the list + detail endpoints. Null for legacy rows.
  final String? source;

  /// The assigned agent's display name (joined server-side). Null = unassigned.
  final String? assignedAgentName;

  const Customer({
    required this.id,
    required this.name,
    this.phone,
    this.email,
    this.lifecycleStage = 'lead',
    this.temperature,
    this.city,
    this.tags = const [],
    this.score,
    this.scoreBreakdown,
    this.nextFollowUpAt,
    this.lastContactedAt,
    this.createdAt,
    this.stageEnteredAt,
    this.notes,
    this.gender,
    this.dob,
    this.doa,
    this.maritalStatus,
    this.customFields = const {},
    this.source,
    this.assignedAgentName,
  });

  /// True for a captured Facebook Lead Ads lead (source = `fb_lead_ads`).
  bool get isFacebookLead => source == 'fb_lead_ads';

  /// True for a lead synced in from a connected Google Sheet (source = `google_sheets`, Day 116).
  bool get isGoogleSheetsLead => source == 'google_sheets';

  /// A short human label for the lead source chip, or null when there's nothing to show.
  String? get sourceLabel => switch (source) {
    'fb_lead_ads' => 'Facebook',
    'facebook_message' => 'Facebook Messenger',
    'instagram_dm' => 'Instagram',
    'web_form' => 'Website', // the value leadIngest actually writes (was mis-keyed as 'website_form')
    'whatsapp_inbound' => 'WhatsApp',
    'google_sheets' => 'Sheets',
    'webhook' => 'Webhook',
    _ => null,
  };

  /// True only when the rule-based lead score is MEANINGFUL (>0). An unscored lead
  /// (the D166 sweeper hasn't run yet) reads 0, so surfacing "0" on every card is
  /// misleading noise — the score chip/stat hides until a real score exists.
  bool get hasScore => score != null && score! > 0;

  /// Plain-language reasons behind [score] for the "Why this score?" UI, highest first.
  /// Built from score_breakdown.components ({source, recency, calls, stage}). Empty if absent.
  List<MapEntry<String, int>> get scoreReasons {
    final comp = scoreBreakdown?['components'];
    if (comp is! Map) return const [];
    final rows = <MapEntry<String, int>>[];
    void add(String key, String label) {
      final v = comp[key];
      if (v is Map && v['points'] is num) {
        rows.add(MapEntry(label, (v['points'] as num).round()));
      }
    }
    add('source', 'Source');
    add('recency', 'Recent contact');
    add('calls', 'Call activity');
    add('callDepth', 'Call talk-time');
    add('waReplies', 'WhatsApp replies');
    add('stage', 'Pipeline stage');
    rows.sort((a, b) => b.value.compareTo(a.value));
    return rows;
  }

  factory Customer.fromJson(Map<String, dynamic> j) {
    return Customer(
      // TOLERANT parsing throughout: node-pg serialises NUMERIC/BIGINT as a STRING, and a
      // create RETURNING c.* can hand back a field as a type a bare `as` cast rejects — a
      // single throw here crashed the WHOLE parse and surfaced as a FALSE "could not save the
      // lead" even though the row was created (201). So never bare-cast a value that could vary.
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      phone: j['phone_e164']?.toString(),
      email: j['email']?.toString(),
      lifecycleStage: (j['lifecycle_stage'] ?? 'lead').toString(),
      temperature: j['temperature']?.toString(),
      city: j['city']?.toString(),
      tags: j['tags'] is List
          ? (j['tags'] as List).map((e) => e.toString()).toList()
          : const [],
      score: _int(j['score_computed']),
      scoreBreakdown: j['score_breakdown'] is Map
          ? Map<String, dynamic>.from(j['score_breakdown'] as Map)
          : null,
      nextFollowUpAt: _date(j['next_follow_up_at']),
      lastContactedAt: _date(j['last_contacted_at']),
      createdAt: _date(j['created_at']),
      stageEnteredAt: _date(j['stage_entered_at']),
      notes: j['notes']?.toString(),
      gender: j['gender']?.toString(),
      dob: _dateOnly(j['dob']),
      doa: _dateOnly(j['doa']),
      maritalStatus: j['marital_status']?.toString(),
      customFields: j['custom_fields'] is Map
          ? (j['custom_fields'] as Map).cast<String, dynamic>()
          : const {},
      source: j['source']?.toString(),
      assignedAgentName: j['assigned_agent_name']?.toString(),
    );
  }

  // Tolerant int parse — int, num, or a NUMERIC/BIGINT STRING (node-pg) → int, else null.
  // A bare `as num` on a String throws and takes the whole fromJson down with it.
  static int? _int(Object? o) {
    if (o == null) return null;
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return num.tryParse(o)?.toInt();
    return null;
  }

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  /// Parse a DATE column (dob/doa) as a timezone-STABLE LOCAL calendar date from
  /// its leading `YYYY-MM-DD`, ignoring any time/zone the server appended. A pg
  /// DATE serialised from an IST host comes back as e.g. `1990-04-06T18:30:00Z`
  /// (UTC midnight-shifted); parsing it as an instant would show the day before.
  /// Taking only the date prefix keeps the displayed day == the stored day on any
  /// client/server offset, and matches what ymdString() re-sends.
  static DateTime? _dateOnly(Object? raw) {
    if (raw is! String || raw.length < 10) return null;
    final y = int.tryParse(raw.substring(0, 4));
    final m = int.tryParse(raw.substring(5, 7));
    final d = int.tryParse(raw.substring(8, 10));
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }
}
