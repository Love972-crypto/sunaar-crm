import 'package:dio/dio.dart';

import 'api_client.dart';
import '../models/customer.dart';
import '../models/lead_conversion.dart';
import '../models/stage_event.dart';
import '../models/task.dart';
import '../models/custom_field_def.dart';
import '../models/comm_message.dart';
import '../models/whatsapp_template.dart';

/// Personal fields (dob/doa/marital_status) persist on the backend only after the
/// additive zod-schema patch in `backend/src/routes/customers.js` is deployed
/// (see the Day-14 follow-up plan). `gender` already works on both create + edit.
///
/// Until that patch ships, sending dob/doa on a PATCH (or marital_status on either
/// path) would 400 `invalid_body` (patchSchema is `.strict()`). So we GATE those
/// sends behind this one flag. Flip it to `true` the moment Vipin deploys the
/// backend patch — no other code change needed.
///
///   • false → gender sent (create+edit); dob/doa sent on CREATE only;
///             marital/dob/doa NOT sent on PATCH (edit won't 400).
///   • true  → all four fields sent on both create and edit.
///
/// Set to `true` now that the backend patch (createSchema marital_status +
/// passthrough; patchSchema dob/doa/marital_status) is in `customers.js`. Vipin
/// must restart the backend for it to take effect.
const bool kPersonalFieldsBackendReady = true;

/// Format a [DateTime] as a date-only `YYYY-MM-DD` string for the backend's DATE
/// columns (dob/doa). NEVER use `toIso8601String()` — its `T00:00:00.000` fails
/// the backend `ISO_DATE` regex, and a `.toUtc()` could shift the calendar day.
String ymdString(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// List-aware compare of two custom_fields maps (values are primitives, strings,
/// or string lists for multi_select) — so an edit that didn't touch the industry
/// fields doesn't send a needless `custom_fields` patch.
bool _customFieldsChanged(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (a.length != b.length) return true;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key)) return true;
    final va = entry.value, vb = b[entry.key];
    if (va is List && vb is List) {
      if (va.length != vb.length) return true;
      for (var i = 0; i < va.length; i++) {
        if (va[i] != vb[i]) return true;
      }
    } else if (va != vb) {
      return true;
    }
  }
  return false;
}

/// One page of a `GET /v1/customers` response: the rows plus the paging meta the
/// backend returns (`{data, page, limit, total}`).
class CustomerPage {
  const CustomerPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });

  final List<Customer> items;
  final int page;
  final int limit;
  final int total;

  /// True when there are more rows beyond the current page.
  bool get hasMore => page * limit < total;
}

/// One honest option exposed by the Lead Inbox filter catalog. Values are the
/// exact server predicates; labels are presentation-ready for people/cities.
class LeadInboxFilterOption {
  const LeadInboxFilterOption({required this.value, required this.label});

  final String value;
  final String label;

  factory LeadInboxFilterOption.fromJson(Map<dynamic, dynamic> raw) {
    final value = '${raw['value'] ?? ''}'.trim();
    final label = '${raw['label'] ?? value}'.trim();
    return LeadInboxFilterOption(
      value: value,
      label: label.isEmpty ? value : label,
    );
  }
}

/// One CRM user in the lead book: what they are carrying, what they picked up today, and whether
/// they are on duty. Feeds the Distribute sheet (both "take from" and "give to").
class LeadAssignmentAgent {
  const LeadAssignmentAgent({
    required this.id,
    required this.name,
    this.branch = '',
    this.role = '',
    this.receivesLeads = true,
    this.leads = 0,
    this.leadsToday = 0,
    this.onDuty = false,
  });

  final String id;
  final String name;
  final String branch;

  /// super_admin = the workspace owner: listed, but never chosen by default.
  final String role;

  /// OFF = never handed a NEW lead (manager / accounts / owner).
  final bool receivesLeads;
  final int leads;
  final int leadsToday;
  final bool onDuty;

  factory LeadAssignmentAgent.fromJson(Map<String, dynamic> j) {
    int n(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
    return LeadAssignmentAgent(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      branch: (j['branch'] ?? '').toString(),
      role: (j['role'] ?? '').toString(),
      receivesLeads: j['receives_leads'] != false,
      leads: n(j['leads']),
      leadsToday: n(j['leads_today']),
      onDuty: j['on_duty'] == true,
    );
  }
}

/// The whole book: every CRM user plus the pile nobody owns.
class LeadAssignmentSummary {
  const LeadAssignmentSummary({this.agents = const [], this.unassigned = 0});

  final List<LeadAssignmentAgent> agents;
  final int unassigned;

  factory LeadAssignmentSummary.fromJson(Map<String, dynamic> j) =>
      LeadAssignmentSummary(
        agents: ((j['agents'] as List?) ?? const [])
            .whereType<Map>()
            .map(
              (e) => LeadAssignmentAgent.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList(),
        unassigned: (j['unassigned'] as num?)?.toInt() ?? 0,
      );
}

/// What a distribution actually did, per person.
class LeadDistributionResult {
  const LeadDistributionResult({
    this.assigned = 0,
    this.skipped = 0,
    this.perAgent = const {},
  });

  final int assigned;
  final int skipped;

  /// name → how many leads they received.
  final Map<String, int> perAgent;

  factory LeadDistributionResult.fromJson(Map<String, dynamic> j) {
    final per = <String, int>{};
    for (final row
        in ((j['per_agent'] as List?) ?? const []).whereType<Map>()) {
      final name = (row['name'] ?? '').toString();
      if (name.isEmpty) continue;
      per[name] = (row['count'] as num?)?.toInt() ?? 0;
    }
    return LeadDistributionResult(
      assigned: (j['assigned'] as num?)?.toInt() ?? 0,
      skipped: (j['skipped'] as num?)?.toInt() ?? 0,
      perAgent: per,
    );
  }
}

/// Complete, role-scoped option set for Lead Inbox header filters. This comes
/// from the server rather than the visible 50-row page, so a valid city/source/
/// assignee never disappears merely because it lives on another page.
class LeadInboxFilterOptions {
  const LeadInboxFilterOptions({
    this.sources = const [],
    this.assignees = const [],
    this.cities = const [],
    this.hasUnassigned = false,
  });

  final List<LeadInboxFilterOption> sources;
  final List<LeadInboxFilterOption> assignees;
  final List<LeadInboxFilterOption> cities;
  final bool hasUnassigned;

  factory LeadInboxFilterOptions.fromJson(Map<dynamic, dynamic> raw) {
    List<LeadInboxFilterOption> options(String key) =>
        ((raw[key] as List?) ?? const [])
            .whereType<Map>()
            .map(LeadInboxFilterOption.fromJson)
            .where((option) => option.value.isNotEmpty)
            .toList(growable: false);

    return LeadInboxFilterOptions(
      sources: options('sources'),
      assignees: options('assignees'),
      cities: options('cities'),
      hasUnassigned: raw['has_unassigned'] == true,
    );
  }
}

/// A dialed number that resolved to an existing lead/customer
/// (`POST /v1/customers/lookup-phones`). Drives the call-logs "existing lead" badge.
class LeadPhoneMatch {
  const LeadPhoneMatch({
    required this.id,
    required this.name,
    required this.lifecycleStage,
  });

  final String id;
  final String name;
  final String lifecycleStage;

  factory LeadPhoneMatch.fromJson(Map<dynamic, dynamic> raw) => LeadPhoneMatch(
    id: '${raw['id'] ?? ''}',
    name: '${raw['name'] ?? ''}',
    lifecycleStage: '${raw['lifecycle_stage'] ?? 'lead'}',
  );
}

/// Typed wrapper over the customer (lead) endpoints. All I/O flows through
/// [ApiClient], so the bearer-token + 401→refresh interceptor applies.
class CustomerApi {
  CustomerApi(this._client);

  final ApiClient _client;

  /// `GET /v1/customers?stage=&assigned_to=&search=&page=&limit=` (RLS-scoped).
  Future<CustomerPage> list({
    String? stage,
    String? assignedTo,
    String? search,
    DateTime? createdFrom, // Day-19 filter: leads added on/after this date
    DateTime?
    createdTo, // Day-19 filter: leads added on/before this date (custom range)
    String? source, // Day-19 filter: lead source
    String?
    sort, // D166/D167: 'recent' (default) | 'score' (hottest lead first)
    int page = 1,
    int limit = 25,
  }) async {
    final res = await _client.dio.get(
      '/v1/customers',
      queryParameters: {
        'stage': ?stage,
        'assigned_to': ?assignedTo,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (createdFrom != null) 'created_from': ymdString(createdFrom),
        if (createdTo != null) 'created_to': ymdString(createdTo),
        if (source != null && source.isNotEmpty) 'source': source,
        if (sort != null && sort.isNotEmpty) 'sort': sort,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => Customer.fromJson(e as Map<String, dynamic>))
        .toList();
    return CustomerPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// Lead Inbox's exact server-paged query. It stays separate from [list] so
  /// pipeline callers retain their historical-source semantics while the Inbox
  /// Source funnel matches the latest source visibly rendered in each row.
  Future<CustomerPage> listInbox({
    String? stage,
    String? assignedTo,
    String? search,
    String? city,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
    // Per-column identity funnels (contains-match, applied server-side).
    String? name,
    String? phone,
    String? email,
    // 21-Dec-2026: 'never_called' | 'not_connected' — the open leads behind a CRM dashboard's
    // "not connected" numbers.
    String? callState,
    String? sort,
    int page = 1,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/customers',
      queryParameters: {
        'stage': ?stage,
        'assigned_to': ?assignedTo,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (city != null && city.trim().isNotEmpty) 'city': city.trim(),
        if (createdFrom != null) 'created_from': ymdString(createdFrom),
        if (createdTo != null) 'created_to': ymdString(createdTo),
        if (source != null && source.isNotEmpty) 'inbox_source': source,
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
        'call_state': ?callState,
        if (sort != null && sort.isNotEmpty) 'sort': sort,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => Customer.fromJson(e as Map<String, dynamic>))
        .toList();
    return CustomerPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// Full role-scoped option catalog for the Lead Inbox table/card filters.
  /// The lead book: every CRM user with what they hold, plus the unassigned pile. Admin only.
  Future<LeadAssignmentSummary> assignmentSummary() async {
    final res = await _client.dio.get('/v1/customers/assignment-summary');
    final data = res.data;
    return LeadAssignmentSummary.fromJson(
      data is Map<String, dynamic> ? data : const <String, dynamic>{},
    );
  }

  /// Hand a batch of leads to one person, or spread it across several so the team ends up level.
  /// Name the leads with [customerIds], or describe them with [fromAgentId] / [fromUnassigned].
  Future<LeadDistributionResult> distributeLeads({
    required List<String> agentIds,
    List<String> customerIds = const [],
    String? fromAgentId,
    bool fromUnassigned = false,
    // The still-unowned leads one import run brought in.
    String? importRunId,
    // Share THIS batch equally between the chosen people instead of levelling the whole book.
    bool splitEvenly = false,
    int limit = 500,
  }) async {
    final res = await _client.dio.post(
      '/v1/customers/bulk-assign',
      data: {
        'agent_ids': agentIds,
        if (customerIds.isNotEmpty) 'customer_ids': customerIds,
        'from_agent_id': ?fromAgentId,
        if (fromUnassigned) 'from_unassigned': true,
        'import_run_id': ?importRunId,
        if (splitEvenly) 'split_evenly': true,
        'limit': limit,
      },
    );
    final data = res.data;
    return LeadDistributionResult.fromJson(
      data is Map<String, dynamic> ? data : const <String, dynamic>{},
    );
  }

  /// How many leads sit in each lifecycle stage FOR THE CURRENT VIEW.
  ///
  /// Takes the SAME narrowing arguments as [listInbox] on purpose: the numbers on the Lead Inbox
  /// stage tabs have to answer "how many rows would this tab show right now", so they must obey the
  /// live search, funnels, date window and role scope. `stage` is deliberately NOT sent — the
  /// server returns every bucket for one identical population.
  Future<Map<String, int>> leadStageCounts({
    String? assignedTo,
    String? search,
    String? city,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
    String? name,
    String? phone,
    String? email,
    String? callState,
  }) async {
    final res = await _client.dio.get(
      '/v1/customers/stage-counts',
      queryParameters: {
        'assigned_to': ?assignedTo,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (city != null && city.trim().isNotEmpty) 'city': city.trim(),
        if (createdFrom != null) 'created_from': ymdString(createdFrom),
        if (createdTo != null) 'created_to': ymdString(createdTo),
        if (source != null && source.isNotEmpty) 'inbox_source': source,
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
        'call_state': ?callState,
      },
    );
    final data = res.data;
    final raw = data is Map<String, dynamic> ? data['counts'] : null;
    if (raw is! Map) return const <String, int>{};
    return {
      for (final entry in raw.entries)
        entry.key.toString(): (entry.value as num?)?.toInt() ?? 0,
    };
  }

  Future<LeadInboxFilterOptions> fetchLeadInboxFilterOptions() async {
    final res = await _client.dio.get('/v1/customers/filter-options');
    return LeadInboxFilterOptions.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/customers/lookup-phones` — given raw dialed numbers (e.g. from the
  /// device call log), return which ones are ALREADY a lead/customer in this tenant.
  /// The result is keyed by the EXACT input string (look up by `call.number`); an
  /// absent key means an unknown number. Drives the call-logs "existing lead" badge
  /// vs the "Add as lead" action. Best-effort: a flag is non-critical, so any error
  /// resolves to an empty map rather than breaking the call list.
  Future<Map<String, LeadPhoneMatch>> lookupPhones(
    Iterable<String> phones,
  ) async {
    final list = phones
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (list.isEmpty) return const {};
    try {
      final res = await _client.dio.post(
        '/v1/customers/lookup-phones',
        data: {'phones': list},
      );
      final raw = (res.data as Map<String, dynamic>)['matches'];
      if (raw is! Map) return const {};
      final out = <String, LeadPhoneMatch>{};
      raw.forEach((key, value) {
        if (value is Map) out['$key'] = LeadPhoneMatch.fromJson(value);
      });
      return out;
    } on DioException {
      return const {};
    }
  }

  /// `POST /v1/customers` — create a lead. The server normalizes the phone,
  /// runs dedup, and may MERGE into an existing record (then [CreateResult.deduped]
  /// is true). Pass an [idempotencyKey] so a double-tap can't create two leads.
  Future<CreateResult> create({
    required String name,
    String? phone,
    String? email,
    String? city,
    String stage = 'lead',
    String? temperature,
    String? source,
    String? notes,
    String? gender,
    DateTime? dob,
    DateTime? doa,
    String? maritalStatus,
    Map<String, dynamic>? customFields,
    String? idempotencyKey,
    // Admin tier only: hand the new lead straight to this person (null = the server's default).
    String? assignedAgentId,
  }) async {
    final res = await _client.dio.post(
      '/v1/customers',
      data: {
        'name': name.trim(),
        if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
        if (city != null && city.trim().isNotEmpty) 'city': city.trim(),
        'lifecycle_stage': stage,
        'temperature': ?temperature,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        // gender + dob/doa persist on CREATE today; marital_status only once the
        // backend patch ships (gated). dob/doa MUST be date-only strings.
        if (gender != null && gender.isNotEmpty) 'gender': gender,
        if (dob != null) 'dob': ymdString(dob),
        if (doa != null) 'doa': ymdString(doa),
        if (kPersonalFieldsBackendReady &&
            maritalStatus != null &&
            maritalStatus.isNotEmpty)
          'marital_status': maritalStatus,
        if (source != null && source.isNotEmpty) 'source': {'source': source},
        if (customFields != null && customFields.isNotEmpty)
          'custom_fields': customFields,
        if (assignedAgentId != null && assignedAgentId.isNotEmpty)
          'assigned_agent_id': assignedAgentId,
      },
      options: idempotencyKey == null
          ? null
          : Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
    final data = res.data as Map<String, dynamic>;
    return CreateResult(
      customer: Customer.fromJson(data['customer'] as Map<String, dynamic>),
      deduped: data['deduped'] == true,
      dedupWarning: data['dedup_warning'] != null,
    );
  }

  /// `PATCH /v1/customers/:id` — update an existing lead. Sends ONLY the fields
  /// that actually changed vs [original] (so a concurrent edit to an untouched
  /// field isn't clobbered, and we never send an empty patch). Empty strings
  /// clear nullable columns. Returns the updated row, or [original] unchanged
  /// when nothing differs (no network call).
  Future<Customer> update(
    String id, {
    required Customer original,
    required String name,
    String? phone,
    String? email,
    String? city,
    required String stage,
    String? temperature,
    String? notes,
    String? gender,
    DateTime? dob,
    DateTime? doa,
    String? maritalStatus,
    Map<String, dynamic>? customFields,
  }) async {
    String? orNull(String? v) =>
        (v == null || v.trim().isEmpty) ? null : v.trim();
    // Diff dates by their date-only string, NEVER by DateTime == (a server-parsed
    // dob is local-midnight; an instant compare yields spurious diffs).
    String? dOnly(DateTime? d) => d == null ? null : ymdString(d);

    final body = <String, dynamic>{};
    if (name.trim() != original.name.trim()) body['name'] = name.trim();
    if (orNull(phone) != orNull(original.phone)) body['phone'] = orNull(phone);
    if (orNull(email) != orNull(original.email)) body['email'] = orNull(email);
    if (orNull(city) != orNull(original.city)) body['city'] = orNull(city);
    if (stage != original.lifecycleStage) body['lifecycle_stage'] = stage;
    if (temperature != original.temperature) body['temperature'] = temperature;
    if (orNull(notes) != orNull(original.notes)) body['notes'] = orNull(notes);
    // gender is PATCH-accepted today. dob/doa/marital_status only once the backend
    // patch ships (patchSchema is `.strict()`), so gate them to avoid a 400.
    if (orNull(gender) != orNull(original.gender)) {
      body['gender'] = orNull(gender);
    }
    if (kPersonalFieldsBackendReady) {
      if (dOnly(dob) != dOnly(original.dob)) body['dob'] = dOnly(dob);
      if (dOnly(doa) != dOnly(original.doa)) body['doa'] = dOnly(doa);
      if (orNull(maritalStatus) != orNull(original.maritalStatus)) {
        body['marital_status'] = orNull(maritalStatus);
      }
    }

    // Industry custom fields: send the full map only if it actually changed.
    if (customFields != null &&
        _customFieldsChanged(customFields, original.customFields)) {
      body['custom_fields'] = customFields;
    }

    // Nothing changed → skip the round-trip (backend would 400 'empty_patch').
    if (body.isEmpty) return original;

    final res = await _client.dio.patch('/v1/customers/$id', data: body);
    final data = res.data as Map<String, dynamic>;
    return Customer.fromJson(data['customer'] as Map<String, dynamic>);
  }

  /// Move a lead to a new lifecycle stage (pipeline drag-drop). Uses
  /// `PATCH /v1/customers/:id` with just `lifecycle_stage` — the same
  /// whitelisted column the edit form uses, so it's race-safe and RLS-scoped.
  /// (The richer `POST /:id/stage` endpoint targets configurable pipeline_stage
  /// UUIDs, which aren't seeded yet — lifecycle_stage is the V1 source of truth.)
  /// A BACKWARD lifecycle move (or any move to/from 'lost') requires a [reason]
  /// — the backend returns 400 `stage_change_reason_required` otherwise. Forward
  /// moves need none. Pass [reason] (sent as `stage_change_reason`) for those cases.
  Future<Customer> moveStage(String id, String stage, {String? reason}) async {
    final res = await _client.dio.patch(
      '/v1/customers/$id',
      data: {
        'lifecycle_stage': stage,
        if (reason != null && reason.trim().isNotEmpty)
          'stage_change_reason': reason.trim(),
      },
    );
    final data = res.data as Map<String, dynamic>;
    return Customer.fromJson(data['customer'] as Map<String, dynamic>);
  }

  /// `GET /v1/customers/:id` — the 360° profile: full row + its tasks + stage
  /// history (communications arrive in Phase 2).
  Future<CustomerDetail> getDetail(String id) async {
    final res = await _client.dio.get('/v1/customers/$id');
    final data = res.data as Map<String, dynamic>;
    return CustomerDetail(
      customer: Customer.fromJson(data['customer'] as Map<String, dynamic>),
      tasks: ((data['tasks'] as List?) ?? const [])
          .map((e) => Task.fromJson(e as Map<String, dynamic>))
          .toList(),
      history: ((data['stage_transitions'] as List?) ?? const [])
          .map((e) => StageEvent.fromJson(e as Map<String, dynamic>))
          .toList(),
      whatsappWindow: data['whatsapp_window'] is Map<String, dynamic>
          ? WhatsappWindow.fromJson(
              data['whatsapp_window'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  /// `GET /v1/customers/field-defs` — the industry custom-field SCHEMA for this
  /// tenant (resolved from its `industry`). Empty for a non-template tenant.
  Future<List<CustomFieldDef>> fetchFieldDefs() async {
    final res = await _client.dio.get('/v1/customers/field-defs');
    final data = res.data as Map<String, dynamic>;
    return ((data['fields'] as List?) ?? const [])
        .map((e) => CustomFieldDef.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `GET /v1/customers/:id/consent` — the 7 channel booleans + do_not_contact merged with the
  /// latest per-channel audit row (timestamp + source). Scope-gated server-side. [Day 78 T1]
  Future<CustomerConsent> fetchConsent(String id) async {
    final res = await _client.dio.get('/v1/customers/$id/consent');
    return CustomerConsent.fromJson(res.data as Map<String, dynamic>);
  }

  /// `PATCH /v1/customers/:id/consent` — the SINGLE consent write path. [channel] is one of the
  /// 7 channels or 'do_not_contact'; [granted] is the PERMISSIVE direction (true = opted-in /
  /// contactable). The backend 403s a grant by a non-admin (`consent_grant_requires_admin`) and
  /// twin-writes the boolean + consent_status + audit. [idempotencyKey] guards a double-tap.
  /// Throws [DioException] (the page maps 403 → "admins only"). [Day 78 T1/T4]
  Future<void> patchConsent(
    String id, {
    required String channel,
    required bool granted,
    String? source,
    String? idempotencyKey,
  }) async {
    await _client.dio.patch(
      '/v1/customers/$id/consent',
      data: {'channel': channel, 'granted': granted, 'source': ?source},
      options: idempotencyKey == null
          ? null
          : Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
  }

  /// Convenience: fetch ALL leads in one [stage] for the pipeline board (a
  /// single column). Paginates internally up to [cap] so a column shows a
  /// realistic set without unbounded memory. Returns (items, total).
  Future<({List<Customer> items, int total})> listStage(
    String stage, {
    int cap = 100,
    String? assignedTo, // Day-19 pipeline filters (forwarded to list)
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
  }) async {
    const pageSize = 50;
    final items = <Customer>[];
    var page = 1;
    var total = 0;
    while (items.length < cap) {
      final res = await list(
        stage: stage,
        assignedTo: assignedTo,
        createdFrom: createdFrom,
        createdTo: createdTo,
        source: source,
        page: page,
        limit: pageSize,
      );
      total = res.total;
      items.addAll(res.items);
      if (!res.hasMore || res.items.isEmpty) break;
      page++;
    }
    return (items: items.take(cap).toList(), total: total);
  }

  /// `GET /v1/customers/:id/conversions` — the Won lead's Conversion Details (oldest first), the
  /// showroom list for the form, and whether the form may open (only for a Won lead).
  Future<LeadConversions> getConversions(String customerId) async {
    final res = await _client.dio.get('/v1/customers/$customerId/conversions');
    return LeadConversions.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  /// `POST /v1/customers/:id/conversions` — record one conversion ("Record another purchase"
  /// simply calls this again). The server sums the amounts and rolls up the lead's deal value.
  Future<LeadConversion> addConversion(
    String customerId,
    NewLeadConversion conversion, {
    String? idempotencyKey,
  }) async {
    final res = await _client.dio.post(
      '/v1/customers/$customerId/conversions',
      data: conversion.toJson(),
      options: idempotencyKey == null
          ? null
          : Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
    return LeadConversion.fromJson(
      Map<String, dynamic>.from((res.data as Map)['conversion'] as Map),
    );
  }

  /// `POST /v1/customers/:id/conversions/:conversionId/cancel` — owner/admin takes a typed-in
  /// entry off (kept as history, no longer counted). A bill that came from the showroom billing
  /// is taken off on the Showroom bills screen instead.
  Future<void> cancelConversion(
    String customerId,
    String conversionId, {
    required String reason,
  }) async {
    await _client.dio.post(
      '/v1/customers/$customerId/conversions/$conversionId/cancel',
      data: {'reason': reason},
    );
  }

  /// `POST /v1/customers/:id/tasks` — add a follow-up task to a customer.
  Future<void> addTask(
    String customerId, {
    required String title,
    String? type,
    DateTime? dueAt,
    String? idempotencyKey,
  }) async {
    await _client.dio.post(
      '/v1/customers/$customerId/tasks',
      data: {
        'title': title.trim(),
        'type': ?type,
        if (dueAt != null) 'due_at': dueAt.toUtc().toIso8601String(),
      },
      options: idempotencyKey == null
          ? null
          : Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
  }

  /// `GET /v1/customers/:id/messages` — the WhatsApp conversation thread (newest first),
  /// keyset-paginated, plus the live 24h service window. Scope-gated server-side (an agent
  /// who can't see the customer gets a 404). [§7.6 Day 76]
  Future<CommThreadPage> fetchMessages(
    String customerId, {
    String? before,
    String? beforeId,
  }) async {
    final res = await _client.dio.get(
      '/v1/customers/$customerId/messages',
      queryParameters: {'before': ?before, 'before_id': ?beforeId},
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['messages'] as List?) ?? const [];
    final cursor = data['next_cursor'];
    return CommThreadPage(
      messages: raw
          .map((e) => CommMessage.fromJson(e as Map<String, dynamic>))
          .toList(),
      hasMore: data['has_more'] == true,
      nextCursor: cursor is Map<String, dynamic>
          ? (
              before: cursor['before'].toString(),
              beforeId: cursor['before_id'].toString(),
            )
          : null,
      window: data['whatsapp_window'] is Map<String, dynamic>
          ? WhatsappWindow.fromJson(
              data['whatsapp_window'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  /// `POST /v1/customers/:id/messages` — a free-form text send (only allowed inside the 24h
  /// window; the backend gate decides). Throws [WhatsAppSendException] on a blocked / failed send.
  Future<CommMessage> sendText(
    String customerId, {
    required String text,
    String messageType = 'transactional',
    String? idempotencyKey,
  }) => _send(customerId, {
    'messageType': messageType,
    'text': text,
  }, idempotencyKey);

  /// `POST /v1/customers/:id/messages` — an approved-template send (bypasses the 24h window).
  /// The backend hard-blocks a non-approved template. Throws [WhatsAppSendException] on failure.
  Future<CommMessage> sendTemplate(
    String customerId, {
    required String templateName,
    required String language,
    String messageType = 'transactional',
    List<String>?
    params, // ordered values for the template's {{1}}, {{2}}, … (Slice A2)
    Map<String, String>?
    namedParams, // values keyed by {{name}} (NAMED templates)
    String? headerParam, // the one text-header variable
    String? headerMediaUrl, // per-send media override (own R2 upload)
    WaSendLocation? headerLocation, // LOCATION-header pin
    List<String?>?
    buttonParams, // by button index: dynamic-link suffix / OTP code
    String? idempotencyKey,
  }) => _send(customerId, {
    'messageType': messageType,
    'templateName': templateName,
    'language': language,
    if (params != null && params.isNotEmpty) 'params': params,
    if (namedParams != null && namedParams.isNotEmpty)
      'namedParams': namedParams,
    if (headerParam != null && headerParam.trim().isNotEmpty)
      'headerParam': headerParam.trim(),
    if (headerMediaUrl != null && headerMediaUrl.isNotEmpty)
      'headerMediaUrl': headerMediaUrl,
    if (headerLocation != null) 'headerLocation': headerLocation.toJson(),
    if (buttonParams != null && buttonParams.any((v) => v != null))
      'buttonParams': buttonParams,
  }, idempotencyKey);

  Future<CommMessage> _send(
    String customerId,
    Map<String, dynamic> body,
    String? idempotencyKey,
  ) async {
    try {
      final res = await _client.dio.post(
        '/v1/customers/$customerId/messages',
        data: body,
        options: idempotencyKey == null
            ? null
            : Options(headers: {'Idempotency-Key': idempotencyKey}),
      );
      final data = res.data as Map<String, dynamic>;
      final m = (data['message'] as Map<String, dynamic>?) ?? const {};
      // The send route returns {message:{status, external_id, provider, template_name}} — not a full
      // row. Build a local outbound CommMessage so the thread shows it immediately (status='sent').
      // Synthesize a local id when the BSP returned no wamid, so two locally-appended rows never
      // collapse to the same '' key (a later refresh replaces them with the real server rows).
      final localId =
          (m['external_id'] ?? 'local-${DateTime.now().microsecondsSinceEpoch}')
              .toString();
      return CommMessage.fromJson({
        'id': localId,
        'direction': 'outbound',
        'status': (m['status'] ?? 'sent').toString(),
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'content': body['text'],
        'external_id': m['external_id'],
      });
    } on DioException catch (e) {
      throw _sendError(e);
    }
  }

  WhatsAppSendException _sendError(DioException e) {
    final data = e.response?.data;
    final code = e.response?.statusCode ?? 0;
    // Day 79: a 429 (sendLimiter) is a TRANSIENT rate-limit, not a permanent failure — give it its
    // own kind so the banner says "wait and retry" rather than the generic "NOT delivered". (The
    // api_client interceptor also shows a global cooldown toast; this is the in-context banner half.)
    if (code == 429) {
      return const WhatsAppSendException(
        'rate_limited',
        reason: 'too_many_requests',
      );
    }
    if (data is Map) {
      final err = data['error']?.toString();
      if (err == 'send_blocked') {
        return WhatsAppSendException(
          'blocked',
          reason: data['reason']?.toString(),
          detail: data['detail']?.toString(),
        );
      }
      if (err == 'send_failed') {
        return WhatsAppSendException(
          'failed',
          detail: data['detail']?.toString(),
        );
      }
      if (err == 'whatsapp_not_configured') {
        return const WhatsAppSendException('not_configured');
      }
      if (err == 'template_not_approved' || err == 'template_not_found') {
        return WhatsAppSendException(
          'failed',
          reason: err,
          detail: data['detail']?.toString(),
        );
      }
      if (err != null) return WhatsAppSendException('failed', reason: err);
    }
    if (code == 404) return const WhatsAppSendException('not_found');
    return const WhatsAppSendException('unknown');
  }
}

/// Result of creating a lead: the row, plus whether the server merged it into an
/// existing customer instead of inserting a brand-new one.
class CreateResult {
  const CreateResult({
    required this.customer,
    required this.deduped,
    this.dedupWarning = false,
  });
  final Customer customer;
  final bool deduped;

  /// The backend flagged a SOFT/review dedup match (e.g. the same email as an
  /// existing lead) — the lead WAS created, but the user should double-check it
  /// isn't a duplicate. Previously the backend's `dedup_warning` was discarded.
  final bool dedupWarning;
}

/// The 360° customer profile returned by `GET /v1/customers/:id`.
class CustomerDetail {
  const CustomerDetail({
    required this.customer,
    required this.tasks,
    required this.history,
    this.whatsappWindow,
  });

  final Customer customer;
  final List<Task> tasks;
  final List<StageEvent> history;
  final WhatsappWindow? whatsappWindow;
}

/// The WhatsApp 24h service window (Day 75): a free-form reply is allowed only within 24h of the
/// customer's last inbound. DERIVED server-side; the detail page shows a live countdown chip.
class WhatsappWindow {
  const WhatsappWindow({
    required this.open,
    this.expiresAt,
    this.minutesRemaining = 0,
  });

  final bool open;
  final DateTime? expiresAt;
  final int minutesRemaining;

  factory WhatsappWindow.fromJson(Map<String, dynamic> j) => WhatsappWindow(
    open: j['open'] == true,
    expiresAt: j['expires_at'] != null
        ? DateTime.tryParse(j['expires_at'].toString())?.toLocal()
        : null,
    minutesRemaining: (j['minutes_remaining'] as num?)?.toInt() ?? 0,
  );
}

/// One page of a conversation thread (newest first) + the live 24h window, from
/// GET /v1/customers/:id/messages. [§7.6 Day 76]
class CommThreadPage {
  const CommThreadPage({
    required this.messages,
    required this.hasMore,
    this.nextCursor,
    this.window,
  });

  final List<CommMessage> messages;
  final bool hasMore;
  final ({String before, String beforeId})? nextCursor;
  final WhatsappWindow? window;
}

/// A WhatsApp send was rejected by the compliance gate, failed at the BSP, or the tenant isn't
/// configured. Carries the machine [reason] so the ConversationPage can show a human banner. [Day 76]
class WhatsAppSendException implements Exception {
  const WhatsAppSendException(this.kind, {this.reason, this.detail});

  /// 'blocked' (gate 422) · 'failed' (BSP 502 / template error) · 'not_configured' (409) ·
  /// 'not_found' (404) · 'unknown'.
  final String kind;

  /// The gate reason for a 'blocked' send: do_not_contact / no_phone / opted_out / consent_expired
  /// / quiet_hours / frequency_cap / whatsapp_window_expired (or a template error code).
  final String? reason;
  final String? detail;

  @override
  String toString() => 'WhatsAppSendException($kind, reason: $reason)';
}

/// Per-customer consent state from `GET /v1/customers/:id/consent` (Day 78 T1). [channels] are the
/// 7 live gate booleans; [doNotContact] is the global block; [audit] holds the latest change per
/// channel (timestamp + source) for the "Opted out via WhatsApp · 2d ago" labels.
class CustomerConsent {
  const CustomerConsent({
    required this.channels,
    required this.doNotContact,
    required this.hasPhone,
    required this.hasEmail,
    this.consentLoggedAt,
    this.audit = const {},
  });

  final Map<String, bool>
  channels; // whatsapp_promo/txn, sms_promo/txn, email_promo/txn, call
  final bool doNotContact;
  final bool hasPhone;
  final bool hasEmail;
  final DateTime? consentLoggedAt;
  final Map<String, ConsentAudit> audit; // channel → latest audit row

  factory CustomerConsent.fromJson(Map<String, dynamic> j) {
    final ch = (j['channels'] as Map?)?.cast<String, dynamic>() ?? const {};
    final aud = (j['audit'] as Map?)?.cast<String, dynamic>() ?? const {};
    return CustomerConsent(
      channels: ch.map((k, v) => MapEntry(k, v == true)),
      doNotContact: j['do_not_contact'] == true,
      hasPhone: j['has_phone'] == true,
      hasEmail: j['has_email'] == true,
      consentLoggedAt: j['consent_logged_at'] != null
          ? DateTime.tryParse(j['consent_logged_at'].toString())?.toLocal()
          : null,
      audit: aud.map(
        (k, v) => MapEntry(
          k,
          ConsentAudit.fromJson((v as Map).cast<String, dynamic>()),
        ),
      ),
    );
  }
}

/// The latest consent change for one channel: who/how/when (drives the human label).
class ConsentAudit {
  const ConsentAudit({this.action, this.source, this.at});

  final String? action; // granted | withdrawn
  final String? source; // ui | whatsapp_stop | bulk_import | system
  final DateTime? at;

  factory ConsentAudit.fromJson(Map<String, dynamic> j) => ConsentAudit(
    action: j['action']?.toString(),
    source: j['source']?.toString(),
    at: j['at'] != null
        ? DateTime.tryParse(j['at'].toString())?.toLocal()
        : null,
  );
}
