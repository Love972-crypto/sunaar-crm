/// AI Agents (22-Aug-2026) — tenant-configured chatbots with bring-your-own LLM keys. Mirrors the
/// `/v1/ai-agents` rows (secrets never arrive; only `apiKeySet`).
library;

class AiAgentChannel {
  const AiAgentChannel({
    required this.channel,
    this.accountExternalId,
    this.enabled = true,
    this.id,
  });

  final String? id;
  final String channel; // whatsapp | facebook | instagram
  final String? accountExternalId;
  final bool enabled;

  factory AiAgentChannel.fromJson(Map<String, dynamic> j) => AiAgentChannel(
    id: j['id']?.toString(),
    channel: (j['channel'] ?? '').toString(),
    accountExternalId: j['account_external_id']?.toString(),
    enabled: j['enabled'] != false,
  );

  Map<String, dynamic> toApi() => {
    'channel': channel,
    if (accountExternalId != null && accountExternalId!.isNotEmpty)
      'account_external_id': accountExternalId,
  };

  String get label => switch (channel) {
    'whatsapp' => 'WhatsApp',
    'facebook' => 'Facebook Messenger',
    'instagram' => 'Instagram DM',
    _ => channel,
  };
}

/// A detail the agent should pick out of the chat and write onto the CRM record.
class AiCaptureField {
  const AiCaptureField({
    required this.key,
    required this.label,
    required this.target,
  });

  final String key;
  final String label;

  /// `customer.<column>` (name / city / state / email / pincode / notes) or `custom.<key>`.
  final String target;

  Map<String, dynamic> toJson() => {
    'key': key,
    'label': label,
    'target': target,
  };

  factory AiCaptureField.fromJson(Map<String, dynamic> j) => AiCaptureField(
    key: (j['key'] ?? '').toString(),
    label: (j['label'] ?? j['key'] ?? '').toString(),
    target: (j['target'] ?? '').toString(),
  );
}

/// An approved WhatsApp template the agent may ask us to send, with the plain
/// "use when" line the model reads.
class AiTemplateAction {
  const AiTemplateAction({
    required this.name,
    this.language = 'en',
    this.when = '',
  });

  final String name;
  final String language;
  final String when;

  Map<String, dynamic> toJson() => {
    'name': name,
    'language': language,
    'when': when,
  };

  factory AiTemplateAction.fromJson(Map<String, dynamic> j) => AiTemplateAction(
    name: (j['name'] ?? '').toString(),
    language: (j['language'] ?? 'en').toString(),
    when: (j['when'] ?? '').toString(),
  );
}

/// One answered message: who wrote, what they asked, what went back, what was
/// captured and what it cost.
/// Postgres hands a row-level NUMERIC to a client as a string; JSON-built objects give a number.
double _money(Object? v) =>
    v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

class AiActivityRow {
  const AiActivityRow({
    required this.id,
    required this.channel,
    required this.createdAt,
    this.agentName,
    this.customerName,
    this.customerPhone,
    this.customerCity,
    this.inbound = '',
    this.reply = '',
    this.captured = const {},
    this.saved = const {},
    this.templateSent,
    this.templateSkipped,
    this.templateSkipReason,
    this.free = false,
    this.costInr = 0,
    this.status = 'done',
    this.skipReason,
  });

  final String id;
  final String channel;
  final DateTime createdAt;
  final String? agentName;
  final String? customerName;
  final String? customerPhone;
  final String? customerCity;
  final String inbound;
  final String reply;
  final Map<String, String> captured;

  /// The subset of [captured] that actually reached the customer record — the rest was heard but
  /// refused (the field already had a value, or the value failed validation).
  final Set<String> saved;
  final String? templateSent;

  /// A template the agent asked for that did NOT go out, with the reason it was held back.
  final String? templateSkipped;
  final String? templateSkipReason;
  final bool free;
  final double costInr;

  /// 'done' = answered. Anything else means the customer got no reply.
  final String status;

  /// Why it was not answered (machine reason — see core/ai_skip_reasons.dart).
  final String? skipReason;

  bool get answered => status == 'done';

  /// Still on its way: queued, being written, or waiting for a block to lift.
  bool get waiting => status == 'pending' || status == 'processing' || status == 'sending';

  factory AiActivityRow.fromJson(Map<String, dynamic> j) {
    final cap = <String, String>{};
    final saved = <String>{};
    if (j['captured'] is Map) {
      (j['captured'] as Map).forEach((k, v) {
        if (k == '_saved') {
          if (v is List) saved.addAll(v.map((e) => e.toString()));
          return;
        }
        if (v == null) return;
        cap[k.toString()] = v.toString();
      });
    }
    final action = j['action'] is Map
        ? Map<String, dynamic>.from(j['action'] as Map)
        : null;
    return AiActivityRow(
      id: (j['id'] ?? '').toString(),
      channel: (j['channel'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((j['created_at'] ?? '').toString())?.toLocal() ??
          DateTime.now(),
      agentName: j['agent_name']?.toString(),
      customerName: j['customer_name']?.toString(),
      customerPhone: j['customer_phone']?.toString(),
      customerCity: j['customer_city']?.toString(),
      inbound: (j['inbound_text'] ?? '').toString(),
      reply: (j['reply_text'] ?? '').toString(),
      captured: cap,
      saved: saved,
      templateSent: action != null && action['status'] == 'sent'
          ? action['name']?.toString()
          : null,
      templateSkipped: action != null && action['status'] == 'skipped'
          ? action['name']?.toString()
          : null,
      templateSkipReason: action != null && action['status'] == 'skipped'
          ? action['reason']?.toString()
          : null,
      free: (j['reply_source'] ?? '') == 'faq',
      costInr: _money(j['cost_inr']),
      status: (j['status'] ?? 'done').toString(),
      skipReason: (j['skip_reason'] ?? j['last_error'])?.toString(),
    );
  }
}

class AiAgentUsage {
  const AiAgentUsage({
    this.replies = 0,
    this.freeReplies = 0,
    this.tokens = 0,
    this.costInr = 0,
  });
  final int replies;

  /// Replies answered straight from the knowledge base FAQ — no model call, ₹0.
  final int freeReplies;
  final int tokens;
  final double costInr;

  factory AiAgentUsage.fromJson(Map<String, dynamic>? j) => j == null
      ? const AiAgentUsage()
      : AiAgentUsage(
          replies: (j['replies'] as num?)?.toInt() ?? 0,
          freeReplies: (j['free_replies'] as num?)?.toInt() ?? 0,
          tokens: (j['tokens'] as num?)?.toInt() ?? 0,
          costInr: (j['cost_inr'] as num?)?.toDouble() ?? 0,
        );
}

class AiAgent {
  const AiAgent({
    required this.id,
    required this.name,
    required this.provider,
    required this.model,
    this.description,
    this.enabled = false,
    this.baseUrl,
    this.apiKeySet = false,
    this.extraHeadersSet = false,
    this.instructions = '',
    this.tone = 'friendly',
    this.language = 'auto',
    this.businessName,
    this.disclosureEnabled = true,
    this.disclosureText,
    this.handoffEnabled = true,
    this.handoffKeywords = const [],
    this.handoffMessage,
    this.temperature = 0.4,
    this.maxOutputTokens = 400,
    this.maxContextMessages = 20,
    this.dailyTokenCap,
    this.monthlyTokenCap,
    this.monthlyCostCapInr,
    this.maxRepliesPerDay = 40,
    this.replyCooldownSeconds = 2,
    this.humanPauseMinutes = 120,
    this.knowledgeEnabled = true,
    this.faqDirectAnswer = true,
    this.captureFields = const [],
    this.templateActions = const [],
    this.lastValidatedAt,
    this.lastError,
    this.channels = const [],
    this.usageMonth = const AiAgentUsage(),
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String? description;
  final bool enabled;
  final String provider;
  final String model;
  final String? baseUrl;
  final bool apiKeySet;
  final bool extraHeadersSet;
  final String instructions;
  final String tone;
  final String language;
  final String? businessName;
  final bool disclosureEnabled;
  final String? disclosureText;
  final bool handoffEnabled;
  final List<String> handoffKeywords;
  final String? handoffMessage;
  final double temperature;
  final int maxOutputTokens;
  final int maxContextMessages;
  final int? dailyTokenCap;
  final int? monthlyTokenCap;
  final double? monthlyCostCapInr;
  final int maxRepliesPerDay;
  final int replyCooldownSeconds;
  final int humanPauseMinutes;
  final bool knowledgeEnabled;

  /// Answer a question that matches a stored FAQ from the FAQ itself — free, and in the owner's
  /// own words.
  final bool faqDirectAnswer;

  /// Details the agent writes onto the CRM record when the customer states them.
  final List<AiCaptureField> captureFields;

  /// Approved WhatsApp templates it may send instead of typing the details out.
  final List<AiTemplateAction> templateActions;
  final DateTime? lastValidatedAt;
  final String? lastError;
  final List<AiAgentChannel> channels;
  final AiAgentUsage usageMonth;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isCustomEndpoint =>
      provider == 'ollama' || provider == 'openai_compatible';
  bool get hasError => lastError != null && lastError!.trim().isNotEmpty;

  /// Audit 26-Aug-2026 (P0-4). A successful *Test connection* for the CURRENT key, endpoint and
  /// model - the backend stamps `last_validated_at` there and sets it back to NULL the moment the
  /// key or endpoint changes (`routes/aiAgents.js`). So a null value means "nobody has ever proved
  /// this configuration can reach the provider", which is exactly what [isLive] must not claim.
  bool get isVerified => lastValidatedAt != null;

  bool get hasEnabledChannel => channels.any((c) => c.enabled);

  /// Audit 26-Aug-2026 (P0-4). This used to be `enabled && any enabled channel` - it asserted a
  /// working assistant purely from two switches, so an agent with a revoked, replaced or never-
  /// tested key still read **Live** on the dashboard while every customer message failed. Being
  /// switched on is an intention; being verified is evidence. Both are now required.
  bool get isLive => enabled && hasEnabledChannel && isVerified;

  static DateTime? _date(Object? raw) => raw is String && raw.isNotEmpty
      ? DateTime.tryParse(raw)?.toLocal()
      : null;

  factory AiAgent.fromJson(Map<String, dynamic> j) => AiAgent(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    description: j['description']?.toString(),
    enabled: j['enabled'] == true,
    provider: (j['provider'] ?? 'openai').toString(),
    model: (j['model'] ?? '').toString(),
    baseUrl: j['base_url']?.toString(),
    apiKeySet: j['api_key_set'] == true,
    extraHeadersSet: j['extra_headers_set'] == true,
    instructions: (j['instructions'] ?? '').toString(),
    tone: (j['tone'] ?? 'friendly').toString(),
    language: (j['language'] ?? 'auto').toString(),
    businessName: j['business_name']?.toString(),
    disclosureEnabled: j['disclosure_enabled'] != false,
    disclosureText: j['disclosure_text']?.toString(),
    handoffEnabled: j['handoff_enabled'] != false,
    handoffKeywords: ((j['handoff_keywords'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList(),
    handoffMessage: j['handoff_message']?.toString(),
    temperature: (j['temperature'] as num?)?.toDouble() ?? 0.4,
    maxOutputTokens: (j['max_output_tokens'] as num?)?.toInt() ?? 400,
    maxContextMessages: (j['max_context_messages'] as num?)?.toInt() ?? 20,
    dailyTokenCap: (j['daily_token_cap'] as num?)?.toInt(),
    monthlyTokenCap: (j['monthly_token_cap'] as num?)?.toInt(),
    monthlyCostCapInr: (j['monthly_cost_cap_inr'] as num?)?.toDouble(),
    maxRepliesPerDay: (j['max_replies_per_day'] as num?)?.toInt() ?? 40,
    replyCooldownSeconds: (j['reply_cooldown_seconds'] as num?)?.toInt() ?? 2,
    humanPauseMinutes: (j['human_pause_minutes'] as num?)?.toInt() ?? 120,
    knowledgeEnabled: j['knowledge_enabled'] != false,
    faqDirectAnswer: j['faq_direct_answer'] != false,
    captureFields: ((j['capture_fields'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => AiCaptureField.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    templateActions: ((j['template_actions'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => AiTemplateAction.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    lastValidatedAt: _date(j['last_validated_at']),
    lastError: j['last_error']?.toString(),
    channels: ((j['channels'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => AiAgentChannel.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    usageMonth: AiAgentUsage.fromJson(
      j['usage_month'] is Map
          ? Map<String, dynamic>.from(j['usage_month'] as Map)
          : null,
    ),
    createdAt: _date(j['created_at']),
    updatedAt: _date(j['updated_at']),
  );
}

/// One model a provider exposes for the picker (price per 1M tokens when known).
class AiModelOption {
  const AiModelOption({
    required this.id,
    required this.name,
    this.context,
    this.inputUsdPer1m,
    this.outputUsdPer1m,
    this.embedding = false,
    this.shutdownDate,
  });

  final String id;
  final String name;
  final int? context;
  final double? inputUsdPer1m;
  final double? outputUsdPer1m;
  final bool embedding;
  final String? shutdownDate;

  factory AiModelOption.fromJson(Map<String, dynamic> j) {
    final price = j['price'] is Map
        ? Map<String, dynamic>.from(j['price'] as Map)
        : null;
    return AiModelOption(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? j['id'] ?? '').toString(),
      context: (j['context'] as num?)?.toInt(),
      inputUsdPer1m: (price?['input'] as num?)?.toDouble(),
      outputUsdPer1m: (price?['output'] as num?)?.toDouble(),
      embedding: j['embedding'] == true,
      shutdownDate: j['shutdownDate']?.toString(),
    );
  }

  bool get hasPrice => inputUsdPer1m != null && outputUsdPer1m != null;

  /// Cost of a typical reply (600 tokens in, 150 out) in USD — used to rank "cheapest".
  double? get typicalReplyUsd => hasPrice
      ? (600 / 1e6) * inputUsdPer1m! + (150 / 1e6) * outputUsdPer1m!
      : null;
}

class AiProviderPreset {
  const AiProviderPreset({
    required this.tier,
    required this.model,
    this.inputUsdPer1m,
    this.outputUsdPer1m,
  });
  final String tier; // best | balanced | cheapest
  final String model;
  final double? inputUsdPer1m;
  final double? outputUsdPer1m;
}

class AiProviderInfo {
  const AiProviderInfo({
    required this.id,
    required this.label,
    required this.keyHint,
    this.custom = false,
    this.embeddings = false,
    this.presets = const [],
    this.models = const [],
  });

  final String id;
  final String label;
  final String keyHint;
  final bool custom;
  final bool embeddings;
  final List<AiProviderPreset> presets;

  /// Seeded chat models (with prices) so the model dropdown is populated before any key is
  /// pasted; a live listing from the provider replaces it once the key works.
  final List<AiModelOption> models;

  factory AiProviderInfo.fromJson(Map<String, dynamic> j) => AiProviderInfo(
    id: (j['id'] ?? '').toString(),
    label: (j['label'] ?? j['id'] ?? '').toString(),
    keyHint: (j['key_hint'] ?? '').toString(),
    custom: j['custom'] == true,
    embeddings: j['embeddings'] == true,
    presets: ((j['presets'] as List?) ?? const []).whereType<Map>().map((p) {
      final price = p['price'] is Map
          ? Map<String, dynamic>.from(p['price'] as Map)
          : null;
      return AiProviderPreset(
        tier: (p['tier'] ?? '').toString(),
        model: (p['model'] ?? '').toString(),
        inputUsdPer1m: (price?['input'] as num?)?.toDouble(),
        outputUsdPer1m: (price?['output'] as num?)?.toDouble(),
      );
    }).toList(),
    models: ((j['models'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => AiModelOption.fromJson(Map<String, dynamic>.from(m)))
        .toList(),
  );
}

class AiProviderCatalog {
  const AiProviderCatalog({
    required this.providers,
    required this.tones,
    required this.channels,
    this.usdInrRate = 88,
    this.enabled = true,
    this.encryptionReady = true,
  });

  final List<AiProviderInfo> providers;
  final List<String> tones;
  final List<String> channels;
  final double usdInrRate;
  final bool enabled;
  final bool encryptionReady;

  factory AiProviderCatalog.fromJson(Map<String, dynamic> j) =>
      AiProviderCatalog(
        providers: ((j['providers'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => AiProviderInfo.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        tones: ((j['tones'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        channels: ((j['channels'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        usdInrRate: (j['usd_inr_rate'] as num?)?.toDouble() ?? 88,
        enabled: j['enabled'] != false,
        encryptionReady: j['encryption_ready'] != false,
      );
}

class AiTestReply {
  const AiTestReply({
    required this.reply,
    required this.handoff,
    this.refusal,
    this.model,
    this.tokensIn = 0,
    this.tokensOut = 0,
    this.costInr = 0,
    this.latencyMs,
    this.knowledgeUsed = const [],
    this.answerSource = 'model',
    this.capture = const {},
    this.templateAction,
  });

  final String reply;
  final bool handoff;
  final String? refusal;
  final String? model;
  final int tokensIn;
  final int tokensOut;
  final double costInr;
  final int? latencyMs;

  /// Titles of the knowledge sources the reply was grounded in (empty = answered from
  /// instructions only).
  final List<String> knowledgeUsed;

  /// 'faq' = sent straight from a stored FAQ answer with no model call (free); 'model' otherwise.
  final String answerSource;

  bool get isFree => answerSource == 'faq';

  /// What the agent picked out of this message (name / city / …).
  final Map<String, String> capture;

  /// The template it would send on WhatsApp, if any.
  final String? templateAction;

  factory AiTestReply.fromJson(Map<String, dynamic> j) {
    final u = j['usage'] is Map
        ? Map<String, dynamic>.from(j['usage'] as Map)
        : const <String, dynamic>{};
    return AiTestReply(
      reply: (j['reply'] ?? '').toString(),
      handoff: j['handoff'] == true,
      refusal: j['refusal']?.toString(),
      model: j['model']?.toString(),
      tokensIn: (u['tokens_in'] as num?)?.toInt() ?? 0,
      tokensOut: (u['tokens_out'] as num?)?.toInt() ?? 0,
      costInr: (u['cost_inr'] as num?)?.toDouble() ?? 0,
      latencyMs: (u['latency_ms'] as num?)?.toInt(),
      answerSource: (j['answer_source'] ?? 'model').toString(),
      capture: {
        for (final e in ((j['capture'] as Map?) ?? const {}).entries)
          if (e.value != null) e.key.toString(): e.value.toString(),
      },
      templateAction: j['template_action']?.toString(),
      knowledgeUsed: ((j['knowledge_used'] as List?) ?? const [])
          .whereType<Map>()
          .map((k) => (k['title'] ?? '').toString())
          .where((t) => t.isNotEmpty)
          .toList(),
    );
  }
}

class AiValidation {
  const AiValidation({
    required this.ok,
    this.code,
    this.detail,
    this.modelKnown = true,
    this.models = const [],
  });
  final bool ok;
  final String? code;
  final String? detail;
  final bool modelKnown;
  final List<AiModelOption> models;

  factory AiValidation.fromJson(Map<String, dynamic> j) => AiValidation(
    ok: j['ok'] == true,
    code: j['code']?.toString(),
    detail: j['detail']?.toString(),
    modelKnown: j['model_known'] != false,
    models: ((j['models'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => AiModelOption.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
  );
}

/// The AI state of one customer thread (WhatsApp conversation page).
/// One knowledge-base source (pasted text, FAQ, public page, uploaded file) shared by the
/// workspace's agents. Retrieval happens server-side; the client only lists and manages sources.
class AiKnowledgeDoc {
  const AiKnowledgeDoc({
    required this.id,
    required this.sourceType,
    required this.title,
    required this.status,
    required this.chunkCount,
    this.agentId,
    this.agentName,
    this.sourceUrl,
    this.fileName,
    this.mimeType,
    this.sizeBytes,
    this.charCount,
    this.embeddingModel,
    this.lastError,
    this.createdAt,
  });

  final String id;
  final String sourceType; // text | faq | url | file
  final String title;
  final String status; // ready | failed
  final int chunkCount;
  final String? agentId;
  final String? agentName;
  final String? sourceUrl;
  final String? fileName;
  final String? mimeType;
  final int? sizeBytes;
  final int? charCount;
  final String? embeddingModel;
  final String? lastError;
  final DateTime? createdAt;

  factory AiKnowledgeDoc.fromJson(Map<String, dynamic> j) => AiKnowledgeDoc(
    id: j['id']?.toString() ?? '',
    sourceType: j['source_type']?.toString() ?? 'text',
    title: j['title']?.toString() ?? '',
    status: j['status']?.toString() ?? 'ready',
    chunkCount: (j['chunk_count'] as num?)?.toInt() ?? 0,
    agentId: j['agent_id']?.toString(),
    agentName: j['agent_name']?.toString(),
    sourceUrl: j['source_url']?.toString(),
    fileName: j['file_name']?.toString(),
    mimeType: j['mime_type']?.toString(),
    sizeBytes: (j['size_bytes'] as num?)?.toInt(),
    charCount: (j['char_count'] as num?)?.toInt(),
    embeddingModel: j['embedding_model']?.toString(),
    lastError: j['last_error']?.toString(),
    createdAt: j['created_at'] == null
        ? null
        : DateTime.tryParse(j['created_at'].toString()),
  );
}

class AiKnowledgePage {
  const AiKnowledgePage({
    required this.documents,
    required this.storageReady,
    required this.fileTypes,
    this.notMigrated = false,
  });

  final List<AiKnowledgeDoc> documents;
  final bool storageReady;
  final List<String> fileTypes;
  final bool notMigrated;

  factory AiKnowledgePage.fromJson(Map<String, dynamic> j) => AiKnowledgePage(
    documents: ((j['documents'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => AiKnowledgeDoc.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    storageReady: j['storage_ready'] == true,
    fileTypes: ((j['file_types'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList(),
    notMigrated: j['not_migrated'] == true,
  );
}

/// One retrieval hit from /knowledge/search (admin preview of what an agent would read).
class AiKnowledgeHit {
  const AiKnowledgeHit({
    required this.docId,
    required this.title,
    required this.text,
    this.heading,
    this.score,
  });

  final String docId;
  final String title;
  final String text;
  final String? heading;
  final double? score;

  factory AiKnowledgeHit.fromJson(Map<String, dynamic> j) => AiKnowledgeHit(
    docId: j['doc_id']?.toString() ?? '',
    title: j['title']?.toString() ?? '',
    text: j['text']?.toString() ?? '',
    heading: j['heading']?.toString(),
    score: (j['score'] as num?)?.toDouble(),
  );
}

class AiConversationState {
  const AiConversationState({
    this.id,
    this.state = 'ai',
    this.stateReason,
    this.resumeAt,
    this.agentId,
    this.agentName,
    this.agentEnabled = false,
    this.boundAgentId,
    this.boundAgentName,
    this.aiReplyCount = 0,
  });

  final String? id;
  final String state; // ai | human | paused
  final String? stateReason;
  final DateTime? resumeAt;
  final String? agentId;
  final String? agentName;
  final bool agentEnabled;
  final String? boundAgentId;
  final String? boundAgentName;
  final int aiReplyCount;

  /// An agent is bound to WhatsApp for this workspace (the thread can be handled by AI).
  bool get hasAgent => boundAgentId != null;
  bool get aiActive => hasAgent && state == 'ai';

  factory AiConversationState.fromJson(Map<String, dynamic> j) {
    final c = j['conversation'] is Map
        ? Map<String, dynamic>.from(j['conversation'] as Map)
        : null;
    final a = j['agent'] is Map
        ? Map<String, dynamic>.from(j['agent'] as Map)
        : null;
    return AiConversationState(
      id: c?['id']?.toString(),
      state: (c?['state'] ?? 'ai').toString(),
      stateReason: c?['state_reason']?.toString(),
      resumeAt: c?['resume_at'] is String
          ? DateTime.tryParse(c!['resume_at'] as String)?.toLocal()
          : null,
      agentId: c?['agent_id']?.toString(),
      agentName: c?['agent_name']?.toString(),
      agentEnabled: c?['agent_enabled'] == true,
      boundAgentId: a?['id']?.toString(),
      boundAgentName: a?['name']?.toString(),
      aiReplyCount: (c?['ai_reply_count'] as num?)?.toInt() ?? 0,
    );
  }
}
