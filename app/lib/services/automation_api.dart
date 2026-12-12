import 'api_client.dart';

// ============================================================================
// Day 126 — Workflow Automation rules client (admin-tier). Talks to the Sprint-25
// engine API at /v1/automations. Response envelopes (verified in backend
// routes/automations.js): GET → { data: [...] }; POST/PATCH → { automation: {...} };
// DELETE → 204 (no body). PATCH is changed-fields-only (the form sends only what the
// admin edited; it NEVER emits dedupe_key — a 3-state field the UI does not own).
// ============================================================================

/// Valid trigger event types — MUST mirror backend services/eventBus.js DOMAIN_EVENT_TYPES.
/// (payment.* is intentionally absent — no producer.) `customer.idle` REQUIRES idle_minutes.
const kEventTypes = <String, String>{
  'customer.created': 'Lead created',
  'customer.stage_changed': 'Stage changed',
  'customer.assigned': 'Lead assigned',
  'customer.idle': 'Lead idle (untouched)',
  'customer.birthday': 'Customer birthday',
  'customer.anniversary': 'Customer anniversary',
  'task.created': 'Task created',
  'task.completed': 'Task completed',
  'attendance.punched_in': 'Punched in',
  'attendance.punched_out': 'Punched out',
};

/// Action types + labels — MUST mirror the backend discriminated union (routes/automations.js).
const kActionTypes = <String, String>{
  'assign_lead': 'Assign lead (round-robin)',
  'send_template': 'Send WhatsApp template',
  'create_task': 'Create follow-up task',
  'escalate': 'Escalate (notify agent + manager)',
  'webhook_call': 'Call a webhook',
  'tag_add': 'Add a tag',
  'move_stage': 'Move to stage',
};

/// JSONLogic comparison operators the structured editor exposes (subset of services/jsonLogic.js
/// SAFE_OPS — the and/or grouping is handled separately). `in` = value is in a comma list.
const kConditionOps = <String, String>{
  '==': 'is',
  '!=': 'is not',
  '>': '>',
  '>=': '≥',
  '<': '<',
  '<=': '≤',
  'in': 'is one of',
};

/// Lifecycle stages for move_stage + stage conditions.
const kLifecycleStages = ['lead', 'opportunity', 'customer', 'won', 'lost'];

/// Condition fields offered per trigger entity, derived from backend ruleEngine.enrich() so a rule
/// actually matches at runtime (customer events enrich the customer row; task events the task row;
/// attendance events carry only the raw payload → free-form var only).
List<String> conditionFieldsFor(String eventType) {
  if (eventType.startsWith('task.')) {
    return const ['status', 'type', 'assigned_to_user_id', 'customer_id'];
  }
  if (eventType.startsWith('attendance.'))
    return const ['user_id', 'branch_id', 'status'];
  // customer.* (enrich overlays the customer row onto the payload)
  return const [
    'lifecycle_stage',
    'temperature',
    'score',
    'city',
    'do_not_contact',
    'source',
    'kind',
    'from',
    'to',
  ];
}

/// One action on a rule. `type` + a free-form `params` map. Unknown (future) types round-trip
/// verbatim and render read-only so a newer-server rule never crashes an older client.
class AutomationAction {
  AutomationAction({required this.type, Map<String, dynamic>? params})
    : params = params ?? {};
  final String type;
  final Map<String, dynamic> params;

  bool get isKnown => kActionTypes.containsKey(type);

  factory AutomationAction.fromJson(Map<String, dynamic> j) => AutomationAction(
    type: (j['type'] ?? '').toString(),
    params: j['params'] is Map
        ? (j['params'] as Map).cast<String, dynamic>()
        : <String, dynamic>{},
  );
  Map<String, dynamic> toJson() => {'type': type, 'params': params};
}

/// One automation rule. `conditions` is the RAW JSONLogic map (kept verbatim for lossless
/// round-trip — the editor only structures shapes it fully understands, else read-only fallback).
class Automation {
  Automation({
    required this.id,
    required this.name,
    required this.enabled,
    required this.priority,
    required this.eventType,
    this.conditions,
    this.idleMinutes,
    this.actions = const [],
    this.createdAt,
  });

  final String id;
  final String name;
  final bool enabled;
  final int priority;
  final String eventType;
  final Map<String, dynamic>?
  conditions; // raw JSONLogic, or null = matches all
  final int? idleMinutes;
  final List<AutomationAction> actions;
  final DateTime? createdAt;

  factory Automation.fromJson(Map<String, dynamic> j) {
    final trigger = j['trigger'] is Map
        ? (j['trigger'] as Map).cast<String, dynamic>()
        : <String, dynamic>{};
    return Automation(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      enabled: j['enabled'] != false,
      priority: (j['priority'] as num?)?.toInt() ?? 100,
      eventType: (trigger['event_type'] ?? '').toString(),
      conditions: trigger['conditions'] is Map
          ? (trigger['conditions'] as Map).cast<String, dynamic>()
          : null,
      idleMinutes: (trigger['idle_minutes'] as num?)?.toInt(),
      actions: (j['actions'] as List? ?? const [])
          .whereType<Map>()
          .map((a) => AutomationAction.fromJson(a.cast<String, dynamic>()))
          .toList(),
      createdAt:
          j['created_at'] is String && (j['created_at'] as String).isNotEmpty
          ? DateTime.tryParse(j['created_at'] as String)
          : null,
    );
  }

  bool get hasUnknownAction => actions.any((a) => !a.isKnown);
}

/// A pre-built starter template (Day 127). It PRE-FILLS the builder in CREATE mode — it is NOT a
/// live rule. The user reviews/completes tenant-specifics (an APPROVED WhatsApp template_name for
/// send_template) and saves. Seeded rules start DISABLED so a careless save is never live+broken.
/// `conditions` is intentionally null for these starters (a pre-filled condition risks matching
/// nothing, e.g. an inbound-WhatsApp lead never emits customer.created).
class AutomationTemplate {
  const AutomationTemplate({
    required this.key,
    required this.title,
    required this.description,
    required this.suggestedName,
    required this.eventType,
    this.idleMinutes,
    required this.actions,
  });
  final String key;
  final String title;
  final String description;
  final String suggestedName; // default rule name (the user can rename)
  final String eventType;
  final int? idleMinutes;
  final List<AutomationAction> actions;
}

/// The three shipped starters. Each maps EXACTLY to the live trigger/action vocabulary. send_template
/// actions carry an EMPTY template_name on purpose — the builder's validator then blocks save until
/// the admin picks an approved template (a placeholder would pass validation and silently fail to send).
List<AutomationTemplate> automationTemplates() => [
  AutomationTemplate(
    key: 'auto_greet',
    title: 'Auto-greet new lead',
    description:
        'When a lead is created in the CRM (manual / import / API), round-robin assign it and '
        'send a welcome WhatsApp. Note: leads auto-created from an inbound WhatsApp message are not covered yet.',
    suggestedName: 'Auto-greet new lead',
    eventType: 'customer.created',
    actions: [
      AutomationAction(
        type: 'assign_lead',
        params: {'only_if_unassigned': true},
      ),
      AutomationAction(
        type: 'send_template',
        params: {'template_name': '', 'language': 'en', 'message_type': 'txn'},
      ),
    ],
  ),
  AutomationTemplate(
    key: 'birthday_wa',
    title: 'Birthday WhatsApp',
    description:
        'On a customer’s birthday, send a WhatsApp greeting. Pick an APPROVED template after '
        'tapping Use — birthday messages are blocked if the customer hasn’t consented or the template isn’t approved.',
    suggestedName: 'Birthday WhatsApp greeting',
    eventType: 'customer.birthday',
    actions: [
      AutomationAction(
        type: 'send_template',
        params: {'template_name': '', 'language': 'en', 'message_type': 'txn'},
      ),
    ],
  ),
  AutomationTemplate(
    key: 'inactivity_11mo',
    title: '11-month inactivity follow-up',
    description:
        'When a contact has had no CRM activity for ~11 months (based on last contact, not a '
        'possession date), create a follow-up task. It can fire again if the contact goes quiet for another ~11 months.',
    suggestedName: '11-month inactivity follow-up',
    eventType: 'customer.idle',
    idleMinutes:
        475200, // 11 × 30-day months × 1440 min/day = 475200 (under the 525600 max)
    actions: [
      AutomationAction(
        type: 'create_task',
        params: {
          'title': 'Follow up — inactive ~11 months',
          'due_in_minutes': 1440,
        },
      ),
    ],
  ),
];

/// Admin API for automation rules (super_admin/admin only — enforced server-side).
class AutomationApi {
  AutomationApi(this._client);
  final ApiClient _client;

  Future<List<Automation>> list() async {
    final res = await _client.dio.get('/v1/automations');
    final data = res.data;
    if (data is! Map || data['data'] is! List) {
      // A non-{data:[...]} shape is an auth/contract failure — surface it, never silently empty.
      throw StateError('unexpected_automations_response');
    }
    return (data['data'] as List)
        .whereType<Map>()
        .map((a) => Automation.fromJson(a.cast<String, dynamic>()))
        .toList();
  }

  /// Build the trigger sub-object. idle_minutes is included ONLY for customer.idle (else the
  /// .strict() backend schema would reject a stray key); conditions omitted when null/empty.
  static Map<String, dynamic> _trigger(
    String eventType,
    Map<String, dynamic>? conditions,
    int? idleMinutes,
  ) {
    return {
      'event_type': eventType,
      if (eventType == 'customer.idle' && idleMinutes != null)
        'idle_minutes': idleMinutes,
      if (conditions != null && conditions.isNotEmpty) 'conditions': conditions,
    };
  }

  Future<Automation> create({
    required String name,
    required String eventType,
    Map<String, dynamic>? conditions,
    int? idleMinutes,
    required List<AutomationAction> actions,
    int priority = 100,
    bool enabled = true,
  }) async {
    final res = await _client.dio.post(
      '/v1/automations',
      data: {
        'name': name.trim(),
        'enabled': enabled,
        'priority': priority,
        'trigger': _trigger(eventType, conditions, idleMinutes),
        'actions': actions.map((a) => a.toJson()).toList(),
      },
    );
    return Automation.fromJson(
      ((res.data as Map)['automation'] as Map).cast<String, dynamic>(),
    );
  }

  /// Changed-fields-only PATCH. Pass ONLY what the admin edited. When trigger/conditions/actions
  /// change, the caller sends the FULL trigger (with conditions verbatim) + the FULL actions list.
  /// NEVER sends dedupe_key.
  Future<Automation> patch(String id, Map<String, dynamic> changes) async {
    final res = await _client.dio.patch('/v1/automations/$id', data: changes);
    return Automation.fromJson(
      ((res.data as Map)['automation'] as Map).cast<String, dynamic>(),
    );
  }

  /// Enable/disable in isolation (sends ONLY {enabled}) — pessimistic toggle in the UI.
  Future<Automation> setEnabled(String id, bool enabled) =>
      patch(id, {'enabled': enabled});

  Future<void> remove(String id) async {
    await _client.dio.delete('/v1/automations/$id'); // 204, no body
  }

  /// Assemble a full trigger map for a create/edit save (exposed so the form can also send it on PATCH).
  static Map<String, dynamic> triggerMap(
    String eventType,
    Map<String, dynamic>? conditions,
    int? idleMinutes,
  ) => _trigger(eventType, conditions, idleMinutes);
}
