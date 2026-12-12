import 'package:flutter/foundation.dart';

/// Exact call direction/type. Unknown future values remain [CallType.unknown] and never inflate
/// the genuine Missed KPI.
enum CallType {
  incoming,
  outgoing,
  missed,
  rejected,
  blocked,
  voicemail,
  unknown;

  static CallType parse(String? raw) {
    switch (raw) {
      case 'incoming':
        return CallType.incoming;
      case 'outgoing':
        return CallType.outgoing;
      case 'missed':
        return CallType.missed;
      case 'rejected':
        return CallType.rejected;
      case 'blocked':
        return CallType.blocked;
      case 'voicemail':
        return CallType.voicemail;
      default:
        return CallType.unknown;
    }
  }
}

/// The active/non-active recording attached to a call. The list returns the recording's
/// raw [status] (NOT only 'active') so the UI can show a differentiated, non-broken state;
/// playability is gated on [isPlayable] and re-checked by the play-url endpoint.
@immutable
class CallRecordingInfo {
  const CallRecordingInfo({
    required this.status,
    this.durationMs,
    this.disclosureRequired = false,
    this.disclosureAcceptedAt,
  });

  /// 'pending' | 'active' | 'failed' | 'deleted'.
  final String status;
  final int? durationMs;

  /// DPDP — the recording required a customer disclosure (regulated tenants).
  final bool disclosureRequired;

  /// When the customer disclosure was accepted (null = not recorded → a coaching warning,
  /// never a playback block).
  final DateTime? disclosureAcceptedAt;

  bool get isPlayable => status == 'active';

  factory CallRecordingInfo.fromJson(Map<String, dynamic> j) =>
      CallRecordingInfo(
        status: j['status']?.toString() ?? 'active',
        durationMs: (j['duration_ms'] as num?)?.toInt(),
        disclosureRequired: j['disclosure_required'] == true,
        disclosureAcceptedAt: j['disclosure_accepted_at'] != null
            ? DateTime.tryParse(
                j['disclosure_accepted_at'].toString(),
              )?.toLocal()
            : null,
      );
}

/// One call on the customer-detail Calls list (GET /v1/calls?customer_id=).
@immutable
class CallLogEntry {
  const CallLogEntry({
    required this.id,
    required this.callType,
    required this.occurredAt,
    required this.durationSeconds,
    required this.isImportant,
    required this.noteCount,
    this.recording,
    this.agentName,
    this.agentEmpCode,
    this.agentBranchName,
  });

  final String id;
  final CallType callType;
  final DateTime occurredAt;
  final int durationSeconds;
  final bool isImportant;
  final int noteCount;
  final CallRecordingInfo? recording;
  final String? agentName;
  final String? agentEmpCode;
  final String? agentBranchName;

  /// True only when an ACTIVE recording exists — the single source of truth for showing
  /// the play/download controls (never `recording != null`, which is also true for a
  /// pending/failed/deleted row).
  bool get hasPlayableRecording => recording?.isPlayable == true;

  CallLogEntry copyWith({bool? isImportant, int? noteCount}) => CallLogEntry(
    id: id,
    callType: callType,
    occurredAt: occurredAt,
    durationSeconds: durationSeconds,
    isImportant: isImportant ?? this.isImportant,
    noteCount: noteCount ?? this.noteCount,
    recording: recording,
    agentName: agentName,
    agentEmpCode: agentEmpCode,
    agentBranchName: agentBranchName,
  );

  factory CallLogEntry.fromJson(Map<String, dynamic> j) => CallLogEntry(
    id: j['id'].toString(),
    callType: CallType.parse(j['call_type']?.toString()),
    occurredAt:
        DateTime.tryParse(j['occurred_at']?.toString() ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0),
    durationSeconds: (j['duration_seconds'] as num?)?.toInt() ?? 0,
    isImportant: j['is_important'] == true,
    noteCount: (j['note_count'] as num?)?.toInt() ?? 0,
    recording: j['recording'] is Map<String, dynamic>
        ? CallRecordingInfo.fromJson(j['recording'] as Map<String, dynamic>)
        : null,
    agentName: _nonBlank(j['agent_name']),
    agentEmpCode: _nonBlank(j['agent_emp_code']),
    agentBranchName: _nonBlank(j['agent_branch_name']),
  );
}

String? _nonBlank(Object? raw) {
  final value = raw?.toString().trim() ?? '';
  return value.isEmpty ? null : value;
}

/// One page of the Calls list + the keyset cursor (mirrors CommThreadPage).
@immutable
class CallLogPage {
  const CallLogPage({
    required this.calls,
    required this.hasMore,
    this.nextCursor,
  });

  final List<CallLogEntry> calls;
  final bool hasMore;
  final ({String before, String beforeId})? nextCursor;
}

/// Day 99 — one row of the manager "Coaching review" queue (GET /v1/calls/coaching-queue):
/// a flagged call across the reviewer's scope, with display names + counts (NO phone/device PII).
@immutable
class CoachingQueueEntry {
  const CoachingQueueEntry({
    required this.id,
    required this.callType,
    required this.occurredAt,
    required this.durationSeconds,
    required this.agentName,
    required this.noteCount,
    required this.feedbackCount,
    this.flaggedAt,
    this.customerId,
    this.customerName,
    this.flaggedByName,
    this.recordingStatus,
    this.phone,
    this.cachedName,
    this.agentEmpCode,
    this.agentBranchName,
    this.deviceCallId,
    this.startedAt,
    this.endedAt,
  });

  final String id;
  final CallType callType;
  final DateTime occurredAt;
  final int durationSeconds;
  final String agentName;
  final int noteCount;
  final int feedbackCount;
  final DateTime? flaggedAt;
  final String? customerId;
  final String? customerName;
  final String? flaggedByName;
  final String? recordingStatus;

  /// Employee identity — the agent's stable employee code
  /// (e.g. `EMP-0421`), when the tenant has assigned one. Null when absent.
  final String? agentEmpCode;

  /// The agent's branch name (identity context next to the name). Null when branchless.
  final String? agentBranchName;

  /// The dialed/received number (E.164 or raw), when the server surfaces it (the call report
  /// does; the coaching queue does not). Null when no number was captured.
  final String? phone;

  /// The contact name from the agent's own device address book at sync time. A useful "who"
  /// even when the number was never saved as a CRM customer. Null when absent.
  final String? cachedName;

  /// The opaque client-minted dedupe hash the device sent to /sync (23-Jul-2026, call report
  /// rows only). Lets the mobile Call-logs page EXACTLY match server history against the
  /// phone's own rows when merging — never PII, null on older servers / the coaching queue.
  final String? deviceCallId;

  /// Optional hangup-clock instants from /report. Day buckets stay on [occurredAt].
  final DateTime? startedAt;
  final DateTime? endedAt;

  factory CoachingQueueEntry.fromJson(
    Map<String, dynamic> j,
  ) => CoachingQueueEntry(
    id: j['id'].toString(),
    callType: CallType.parse(j['call_type']?.toString()),
    occurredAt:
        DateTime.tryParse(j['occurred_at']?.toString() ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0),
    durationSeconds: (j['duration_seconds'] as num?)?.toInt() ?? 0,
    agentName: j['agent_name']?.toString() ?? 'Unknown agent',
    noteCount: (j['note_count'] as num?)?.toInt() ?? 0,
    feedbackCount: (j['feedback_count'] as num?)?.toInt() ?? 0,
    flaggedAt: j['flagged_at'] != null
        ? DateTime.tryParse(j['flagged_at'].toString())?.toLocal()
        : null,
    customerId: j['customer_id']?.toString(),
    customerName: (j['customer_name']?.toString().trim().isNotEmpty ?? false)
        ? j['customer_name'].toString()
        : null,
    flaggedByName: (j['flagged_by_name']?.toString().trim().isNotEmpty ?? false)
        ? j['flagged_by_name'].toString()
        : null,
    recordingStatus: j['recording_status']?.toString(),
    phone: (j['phone']?.toString().trim().isNotEmpty ?? false)
        ? j['phone'].toString()
        : null,
    cachedName: (j['cached_name']?.toString().trim().isNotEmpty ?? false)
        ? j['cached_name'].toString()
        : null,
    agentEmpCode: (j['agent_emp_code']?.toString().trim().isNotEmpty ?? false)
        ? j['agent_emp_code'].toString()
        : null,
    agentBranchName:
        (j['agent_branch_name']?.toString().trim().isNotEmpty ?? false)
        ? j['agent_branch_name'].toString()
        : null,
    deviceCallId: (j['device_call_id']?.toString().trim().isNotEmpty ?? false)
        ? j['device_call_id'].toString()
        : null,
    startedAt: DateTime.tryParse(j['started_at']?.toString() ?? '')?.toLocal(),
    endedAt: DateTime.tryParse(j['ended_at']?.toString() ?? '')?.toLocal(),
  );
}

/// One page of the coaching queue + the keyset cursor (mirrors CallLogPage).
@immutable
class CoachingQueuePage {
  const CoachingQueuePage({
    required this.entries,
    required this.hasMore,
    this.nextCursor,
  });

  final List<CoachingQueueEntry> entries;
  final bool hasMore;
  final ({String before, String beforeId})? nextCursor;
}

/// A quick agent note attached to a call (GET/POST /v1/calls/:id/notes).
@immutable
class CallNote {
  const CallNote({
    required this.id,
    required this.body,
    required this.createdAt,
    this.authorName,
    this.noteType = 'agent_note',
  });

  final String id;
  final String body;
  final DateTime createdAt;
  final String? authorName;
  final String noteType;

  factory CallNote.fromJson(Map<String, dynamic> j) => CallNote(
    id: j['id'].toString(),
    body: j['body']?.toString() ?? '',
    createdAt:
        DateTime.tryParse(j['created_at']?.toString() ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0),
    authorName: j['author_name']?.toString(),
    noteType: j['note_type']?.toString() ?? 'agent_note',
  );
}
