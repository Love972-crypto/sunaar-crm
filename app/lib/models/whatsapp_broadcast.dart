class WhatsAppBroadcastJob {
  const WhatsAppBroadcastJob({
    required this.id,
    this.name,
    required this.templateName,
    required this.language,
    required this.messageType,
    required this.status,
    required this.totalCount,
    required this.queuedCount,
    required this.sentCount,
    required this.failedCount,
    required this.blockedCount,
    this.deliveredCount = 0,
    this.readCount = 0,
    this.unknownCount = 0,
    this.responseCount = 0,
    this.templateId,
    this.createdAt,
    this.startedAt,
    this.finishedAt,
    this.updatedAt,
    this.lastError,
  });

  final String id;

  /// Day 92: optional admin-chosen campaign name. Use [displayName] for the title.
  final String? name;
  final String? templateId;
  final String templateName;
  final String language;
  final String messageType;
  final String status;
  final int totalCount;
  final int queuedCount;
  final int sentCount;
  final int failedCount;
  final int blockedCount;
  final int deliveredCount;
  final int readCount;
  final int unknownCount;
  final int responseCount;
  final DateTime? createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final DateTime? updatedAt;
  final String? lastError;

  int get completedCount =>
      (sentCount + failedCount + blockedCount).clamp(0, totalCount).toInt();

  /// The campaign title to show: the admin-chosen name, else the template name.
  String get displayName {
    final n = name?.trim() ?? '';
    return n.isNotEmpty ? n : templateName;
  }

  factory WhatsAppBroadcastJob.fromJson(Map<String, dynamic> json) {
    final rawName = json['name']?.toString().trim() ?? '';
    return WhatsAppBroadcastJob(
      id: (json['id'] ?? '').toString(),
      name: rawName.isEmpty ? null : rawName,
      templateId: json['template_id']?.toString(),
      templateName: (json['template_name'] ?? '').toString(),
      language: (json['language'] ?? '').toString(),
      messageType: (json['message_type'] ?? '').toString(),
      status: (json['status'] ?? '').toString(),
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      queuedCount: (json['queued_count'] as num?)?.toInt() ?? 0,
      sentCount: (json['sent_count'] as num?)?.toInt() ?? 0,
      failedCount: (json['failed_count'] as num?)?.toInt() ?? 0,
      blockedCount: (json['blocked_count'] as num?)?.toInt() ?? 0,
      deliveredCount: (json['delivered_count'] as num?)?.toInt() ?? 0,
      readCount: (json['read_count'] as num?)?.toInt() ?? 0,
      unknownCount: (json['unknown_count'] as num?)?.toInt() ?? 0,
      responseCount: (json['response_count'] as num?)?.toInt() ?? 0,
      createdAt: _date(json['created_at']),
      startedAt: _date(json['started_at']),
      finishedAt: _date(json['finished_at']),
      updatedAt: _date(json['updated_at']),
      lastError: json['last_error']?.toString(),
    );
  }

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;
}

class WhatsAppBroadcastJobPage {
  const WhatsAppBroadcastJobPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });

  final List<WhatsAppBroadcastJob> items;
  final int page;
  final int limit;
  final int total;

  bool get hasMore => page * limit < total;
}

class WhatsAppBroadcastMetrics {
  const WhatsAppBroadcastMetrics({
    required this.totalJobs,
    required this.totalRecipients,
    required this.queuedCount,
    required this.sentCount,
    required this.deliveredCount,
    required this.readCount,
    required this.unknownCount,
    required this.responseCount,
    required this.failedCount,
    required this.blockedCount,
  });

  final int totalJobs;
  final int totalRecipients;
  final int queuedCount;
  final int sentCount;
  final int deliveredCount;
  final int readCount;
  final int unknownCount;
  final int responseCount;
  final int failedCount;
  final int blockedCount;

  double get deliveryRate => sentCount == 0 ? 0 : deliveredCount / sentCount;
  double get readRate => deliveredCount == 0 ? 0 : readCount / deliveredCount;
  double get responseRate => sentCount == 0 ? 0 : responseCount / sentCount;

  factory WhatsAppBroadcastMetrics.empty() => const WhatsAppBroadcastMetrics(
    totalJobs: 0,
    totalRecipients: 0,
    queuedCount: 0,
    sentCount: 0,
    deliveredCount: 0,
    readCount: 0,
    unknownCount: 0,
    responseCount: 0,
    failedCount: 0,
    blockedCount: 0,
  );

  factory WhatsAppBroadcastMetrics.fromJson(Map<String, dynamic> json) {
    return WhatsAppBroadcastMetrics(
      totalJobs: (json['total_jobs'] as num?)?.toInt() ?? 0,
      totalRecipients: (json['total_recipients'] as num?)?.toInt() ?? 0,
      queuedCount: (json['queued_count'] as num?)?.toInt() ?? 0,
      sentCount: (json['sent_count'] as num?)?.toInt() ?? 0,
      deliveredCount: (json['delivered_count'] as num?)?.toInt() ?? 0,
      readCount: (json['read_count'] as num?)?.toInt() ?? 0,
      unknownCount: (json['unknown_count'] as num?)?.toInt() ?? 0,
      responseCount: (json['response_count'] as num?)?.toInt() ?? 0,
      failedCount: (json['failed_count'] as num?)?.toInt() ?? 0,
      blockedCount: (json['blocked_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// What this audience looks like to Meta BEFORE a campaign is launched. Engagement is the whole
/// story for marketing templates: Meta quietly drops them (error 131049) for people who have not
/// been messaging the business.
class WhatsAppAudiencePreflight {
  const WhatsAppAudiencePreflight({
    this.total = 0,
    this.engaged = 0,
    this.neverEngaged = 0,
    this.windowOpen = 0,
    this.doNotContact = 0,
    this.optedOut = 0,
    this.notInCrm = 0,
  });

  final int total;

  /// People who have written to this business at least once.
  final int engaged;
  final int neverEngaged;

  /// …of those, the ones who wrote within the last 24 hours.
  final int windowOpen;
  final int doNotContact;
  final int optedOut;

  /// Pasted numbers with no CRM record — by definition they have never messaged the business.
  final int notInCrm;

  bool get hasRisk => neverEngaged > 0 || optedOut > 0 || doNotContact > 0;

  factory WhatsAppAudiencePreflight.fromJson(Map<String, dynamic> j) {
    int n(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
    return WhatsAppAudiencePreflight(
      total: n(j['total']),
      engaged: n(j['engaged']),
      neverEngaged: n(j['never_engaged']),
      windowOpen: n(j['window_open']),
      doNotContact: n(j['do_not_contact']),
      optedOut: n(j['opted_out']),
      notInCrm: n(j['not_in_crm']),
    );
  }
}

class WhatsAppBroadcastRecipient {
  const WhatsAppBroadcastRecipient({
    required this.id,
    required this.status,
    required this.deliveryStatus,
    this.customerId,
    this.name,
    this.phone,
    this.reason,
    this.detail,
    this.sentAt,
    this.deliveredAt,
    this.readAt,
    this.updatedAt,
  });

  final String id;
  final String? customerId;
  final String? name;
  final String? phone;
  final String status;
  final String deliveryStatus;
  final String? reason;
  final String? detail;
  final DateTime? sentAt;
  final DateTime? deliveredAt;
  final DateTime? readAt;
  final DateTime? updatedAt;

  String get displayName {
    final value = name?.trim() ?? '';
    return value.isEmpty ? 'Deleted or unavailable contact' : value;
  }

  factory WhatsAppBroadcastRecipient.fromJson(Map<String, dynamic> json) {
    DateTime? date(Object? raw) => raw is String && raw.isNotEmpty
        ? DateTime.tryParse(raw)?.toLocal()
        : null;
    return WhatsAppBroadcastRecipient(
      id: (json['id'] ?? '').toString(),
      customerId: json['customer_id']?.toString(),
      name: json['name']?.toString(),
      phone: json['phone']?.toString(),
      status: (json['status'] ?? 'unknown').toString(),
      deliveryStatus: (json['delivery_status'] ?? 'unknown').toString(),
      reason: json['reason']?.toString(),
      detail: json['detail']?.toString(),
      sentAt: date(json['sent_at']),
      deliveredAt: date(json['delivered_at']),
      readAt: date(json['read_at']),
      updatedAt: date(json['updated_at']),
    );
  }
}

class WhatsAppBroadcastRecipientPage {
  const WhatsAppBroadcastRecipientPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });

  final List<WhatsAppBroadcastRecipient> items;
  final int page;
  final int limit;
  final int total;

  bool get hasMore => page * limit < total;
}
