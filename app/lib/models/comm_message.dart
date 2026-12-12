/// One WhatsApp conversation message — a `customer_communications` row as returned by
/// GET /v1/customers/:id/messages (the projected, PII-safe shape). [§7.6 Day 76]
library;

/// Inbound / outbound direction. Parsed defensively (an unknown value never throws).
enum CommDirection { inbound, outbound, internal, unknown }

/// The WhatsApp delivery lifecycle for an OUTBOUND row (sent → delivered → read, or failed /
/// blocked), plus 'received' for inbound. Parsed defensively so a future/unknown Meta status
/// renders as a neutral bucket instead of crashing the conversation screen.
enum CommStatus {
  queued,
  sent,
  delivered,
  read,
  failed,
  received,
  blocked,
  unknown,
}

CommDirection _dirFrom(String? s) => switch (s) {
  'inbound' => CommDirection.inbound,
  'outbound' => CommDirection.outbound,
  'internal' => CommDirection.internal,
  _ => CommDirection.unknown,
};

CommStatus commStatusFrom(String? s) => switch (s) {
  'queued' => CommStatus.queued,
  'sent' => CommStatus.sent,
  'delivered' => CommStatus.delivered,
  'read' => CommStatus.read,
  'failed' => CommStatus.failed,
  'received' => CommStatus.received,
  'blocked' => CommStatus.blocked,
  _ => CommStatus.unknown,
};

class CommMessage {
  const CommMessage({
    required this.id,
    required this.direction,
    required this.status,
    required this.createdAt,
    this.content,
    this.externalId,
    this.providerTs,
    this.msgType,
    this.blockReason,
    this.sentBy,
    this.aiHandoff = false,
    this.aiSource,
  });

  final String id;
  final CommDirection direction;
  final CommStatus status;
  final DateTime createdAt;
  final String? content;
  final String? externalId; // provider wamid
  final String? providerTs; // metadata.timestamp (string), if any
  final String?
  msgType; // inbound WhatsApp message type: text/image/document/...
  final String?
  blockReason; // for a 'blocked' outbound row: the compliance-gate reason code
  final String?
  sentBy; // 'ai_agent' for an AI reply, a user id for a human reply, null otherwise
  final bool aiHandoff; // the AI reply that handed the thread to a person

  /// 'faq' when the reply came straight from a stored FAQ answer (no model call), else 'model'.
  final String? aiSource;

  bool get isFaqReply => isAiReply && aiSource == 'faq';

  bool get isAiReply => sentBy == 'ai_agent';

  bool get isOutbound => direction == CommDirection.outbound;
  bool get isInbound => direction == CommDirection.inbound;

  /// For an inbound NON-text message (image/doc/audio/…) the stored `content` is empty — show a
  /// labelled placeholder so the agent knows the customer sent *something*, never a blank bubble.
  /// (Media CONTENT itself is out of scope for Day 76; its PRESENCE is surfaced.) Null for text.
  String? get mediaLabel {
    if (content != null && content!.trim().isNotEmpty) return null;
    return switch (msgType) {
      'image' => 'Photo',
      'document' => 'Document',
      'audio' || 'voice' => 'Voice message',
      'video' => 'Video',
      'location' => 'Location',
      'sticker' => 'Sticker',
      'contacts' => 'Contact',
      _ =>
        (msgType != null && msgType!.isNotEmpty && msgType != 'text')
            ? 'Message'
            : null,
    };
  }

  factory CommMessage.fromJson(Map<String, dynamic> j) => CommMessage(
    id: (j['id'] ?? '').toString(),
    direction: _dirFrom(j['direction']?.toString()),
    status: commStatusFrom(j['status']?.toString()),
    createdAt:
        DateTime.tryParse(j['created_at']?.toString() ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0),
    content: j['content']?.toString(),
    externalId: j['external_id']?.toString(),
    providerTs: j['provider_ts']?.toString(),
    msgType: j['msg_type']?.toString(),
    blockReason: j['block_reason']?.toString(),
    sentBy: j['sent_by']?.toString(),
    aiHandoff: j['ai_handoff'] == true,
    aiSource: j['ai_source']?.toString(),
  );
}
