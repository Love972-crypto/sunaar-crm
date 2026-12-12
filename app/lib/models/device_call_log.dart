import 'dart:convert';

import 'package:crypto/crypto.dart';

enum DeviceCallType {
  incoming,
  outgoing,
  missed,
  rejected,
  blocked,
  voicemail,
  unknown,
}

/// Clamp a string to the backend `/sync` schema's max length for its field, never slicing through
/// a UTF-16 surrogate pair (so an emoji landing exactly on the boundary can't become a lone
/// surrogate). The server schema is `.strict()` with hard maxes that reject the WHOLE batch on a
/// single over-long value, so clamping keeps one malformed row from blocking every other call.
String _clampLen(String value, int maxLen) {
  if (value.length <= maxLen) return value;
  var end = maxLen;
  final unit = value.codeUnitAt(end - 1);
  if (unit >= 0xD800 && unit <= 0xDBFF) {
    end -= 1; // don't split a surrogate pair
  }
  return value.substring(0, end);
}

class DeviceCallLog {
  const DeviceCallLog({
    required this.number,
    required this.type,
    required this.durationSeconds,
    required this.date,
    this.cachedName,
    this.recording,
    this.subscriptionId,
    this.phoneAccountId,
    this.simSlotIndex,
    this.hashType,
    this.rawAndroidType,
    this.serverCallId,
    this.serverRecordingStatus,
    this.serverDeviceCallId,
    this.startedAt,
    this.endedAt,
    this.connectedAt,
    this.timingSource,
  });

  final String number;

  /// Exact Android CallLog type. Duration is never used to guess or rewrite direction.
  final DeviceCallType type;

  /// Raw device type used by [deviceCallId]. Kept for hash compatibility with older builds; null
  /// means the same value as [type].
  final DeviceCallType? hashType;
  final int durationSeconds;
  final DateTime date;
  final String? cachedName;
  final DeviceRecordingMatch? recording;

  // ── Office-SIM-only call tracking: TRANSIENT SIM attribution ────────────────
  // Which SIM this call was on, as reported by the native layer. Used ONLY to
  // confirm a call belongs to the agent's chosen office SIM (a defensive second
  // gate on top of the authoritative native-side drop). DELIBERATELY excluded from
  //   • deviceCallId — the dedupe hash (see the guard on `deviceCallId` below), and
  //   • toSyncJson() — the backend /sync schema is .strict() with no SIM field, and
  //     personal-SIM calls never reach the server in the first place.
  final int? subscriptionId;
  final String? phoneAccountId;
  final int? simSlotIndex;

  /// TEMPORARY diagnostic — the raw Android `CallLog.Calls.TYPE` integer from the device, surfaced
  /// so an OEM that reports values outside the standard 1..7 range (→ [DeviceCallType.unknown]) can
  /// be identified from the Call-logs UI. Never used for dedupe, sync, or any behaviour.
  final int? rawAndroidType;

  // ── SERVER-HISTORY rows (23-Jul-2026 date-picker merge) ─────────────────────
  // A row rebuilt from the agent's own /v1/calls/report history (a call the phone no longer
  // holds — reinstall / new phone / beyond the native scan window). Display-only:
  //   • NEVER sync-eligible — it came FROM the server ([isServerHistory] is checked first in
  //     the due-for-sync gates), and
  //   • its identity is the SERVER's device_call_id verbatim ([serverDeviceCallId] overrides
  //     the derived hash — the server row's number may be E.164-normalized, so re-deriving
  //     here could disagree with the id the device originally minted).
  /// The server call_logs row id — playback/download key for `fetchRecordingUrl`.
  final String? serverCallId;

  /// The server recording status ('active' → playable). Local recordings use [recording].
  final String? serverRecordingStatus;

  /// The server-stored device_call_id (authoritative for merged rows).
  final String? serverDeviceCallId;

  /// Phone-state hangup clock from the native layer. Identity still uses [date].
  final DateTime? startedAt;
  final DateTime? endedAt;
  final DateTime? connectedAt;
  final String? timingSource;

  /// Wall-clock start for the existing Call-logs DATE cell. Day scope stays on [date].
  DateTime get displayStartedAt => startedAt ?? date;

  /// True for a row merged in from server history rather than read from this device.
  bool get isServerHistory => serverCallId != null;

  /// A server recording exists and is playable (mirrors the web report's gate).
  bool get hasServerRecording =>
      isRecordableCall && serverRecordingStatus == 'active';

  factory DeviceCallLog.fromJson(Map<dynamic, dynamic> json) {
    // Missing/malformed native values are not evidence of a genuine Android MISSED_TYPE.
    // Preserve them as unknown so a bridge/version mismatch can neither crash the scan nor
    // inflate the Missed KPI.
    final rawTypeText = json['type'];
    final typeText = rawTypeText is String
        ? rawTypeText.toLowerCase()
        : 'unknown';
    final duration = json['durationSeconds'];
    final dateMs = json['dateMs'];
    final durationSeconds = duration is int
        ? duration
        : int.tryParse('${duration ?? 0}') ?? 0;
    final rawType = switch (typeText) {
      'incoming' => DeviceCallType.incoming,
      'outgoing' => DeviceCallType.outgoing,
      'missed' => DeviceCallType.missed,
      'rejected' => DeviceCallType.rejected,
      'blocked' => DeviceCallType.blocked,
      'voicemail' => DeviceCallType.voicemail,
      _ => DeviceCallType.unknown,
    };
    // Same-to-same contract: Android CallLog.Calls.TYPE is authoritative. Duration cannot identify
    // direction and must never rewrite an outgoing/missed call as incoming.
    return DeviceCallLog(
      number: (json['number'] as String? ?? '').trim(),
      cachedName: (json['cachedName'] as String?)?.trim(),
      recording: DeviceRecordingMatch.fromJsonOrNull(json['recording']),
      type: rawType,
      hashType: rawType,
      durationSeconds: durationSeconds,
      date: DateTime.fromMillisecondsSinceEpoch(
        dateMs is int ? dateMs : int.tryParse('${dateMs ?? 0}') ?? 0,
      ),
      subscriptionId: _intOrNull(json['subscriptionId']),
      phoneAccountId: (json['phoneAccountId'] as String?)?.trim(),
      simSlotIndex: _intOrNull(json['simSlotIndex']),
      rawAndroidType: _intOrNull(json['rawType']),
      startedAt: _dateFromMs(json['startedAtMs']),
      endedAt: _dateFromMs(json['endedAtMs']),
      connectedAt: _dateFromMs(json['connectedAtMs']),
      timingSource: (json['timingSource'] as String?)?.trim(),
    );
  }

  String get displayName {
    final name = cachedName?.trim();
    return name == null || name.isEmpty ? number : name;
  }

  String get typeLabel => switch (type) {
    DeviceCallType.incoming => 'Incoming',
    DeviceCallType.outgoing => 'Outgoing',
    DeviceCallType.missed => 'Missed',
    DeviceCallType.rejected => 'Rejected',
    DeviceCallType.blocked => 'Blocked',
    DeviceCallType.voicemail => 'Voicemail',
    DeviceCallType.unknown => 'Unknown',
  };

  String get apiType => _apiTypeOf(type);

  bool get isRecordableCall =>
      type == DeviceCallType.incoming || type == DeviceCallType.outgoing;

  /// The raw type string used for the dedupe hash — NEVER the mis-tag-corrected [type]. Falls back
  /// to [type] when [hashType] is absent (direct construction), preserving legacy hash behaviour.
  String get _apiHashType => _hashTypeOf(hashType ?? type);

  static String _apiTypeOf(DeviceCallType t) => switch (t) {
    DeviceCallType.incoming => 'incoming',
    DeviceCallType.outgoing => 'outgoing',
    DeviceCallType.missed => 'missed',
    DeviceCallType.rejected => 'rejected',
    DeviceCallType.blocked => 'blocked',
    DeviceCallType.voicemail => 'voicemail',
    DeviceCallType.unknown => 'unknown',
  };

  // Older Android builds collapsed every non-incoming/non-outgoing raw type to `missed` before
  // hashing. Keep that legacy hash identity while sending the exact type to the server, otherwise
  // an app upgrade would duplicate historical rejected/blocked/voicemail rows.
  static String _hashTypeOf(DeviceCallType t) => switch (t) {
    DeviceCallType.incoming => 'incoming',
    DeviceCallType.outgoing => 'outgoing',
    _ => 'missed',
  };

  int get dateMs => date.millisecondsSinceEpoch;

  // ⚠️ DEDUPE KEY — DO NOT add SIM fields (subscriptionId / phoneAccountId /
  // simSlotIndex) here. This hash is the stable identity used to dedupe against
  // already-synced calls; changing its inputs would re-key EVERY historical call
  // and trigger a full re-sync. SIM attribution is transient and intentionally
  // absent. (Guarded by device_call_log_test.dart.)
  String get deviceCallId {
    final server = serverDeviceCallId;
    if (server != null && server.isNotEmpty) return server;
    final input = '${_dedupeNumber(number)}|$dateMs|$_apiHashType';
    return 'dc_${sha256.convert(utf8.encode(input))}';
  }

  // The backend /sync schema (calls.js `syncSchema`) is `.strict()` with a hard max-length on
  // every string field. zod validates the WHOLE batch atomically, so a SINGLE over-long value
  // (a long CNAP/SIP "number", a pasted-in contact name) makes the entire request 400 with
  // `invalid_body` — and since that offending call stays in the 6-month window, EVERY sync then
  // fails forever. Clamp each field to its server limit so one malformed row can never block the
  // rest. This never touches [deviceCallId] (hashed from the full number independently), so the
  // dedupe identity — and the already-synced gate — is unchanged.
  Map<String, Object?> toSyncJson({
    bool recordingDisclosureRequired = false,
    CallDisclosureProof? disclosureProof,
  }) => {
    'device_call_id': deviceCallId,
    'number': _clampLen(number, 80),
    'type': apiType,
    'duration_seconds': durationSeconds.clamp(0, 24 * 60 * 60),
    'date_ms': dateMs,
    'cached_name': cachedName == null ? null : _clampLen(cachedName!, 160),
    if (startedAt != null) 'started_at_ms': startedAt!.millisecondsSinceEpoch,
    if (endedAt != null) 'ended_at_ms': endedAt!.millisecondsSinceEpoch,
    if (connectedAt != null) 'connected_at_ms': connectedAt!.millisecondsSinceEpoch,
    if (timingSource != null && timingSource!.isNotEmpty) 'timing_source': timingSource,
    if (isRecordableCall &&
        recording != null &&
        recordingDisclosureRequired &&
        (recording!.durationMs == null || recording!.durationMs! < 3000))
      'recording_blocked_reason': 'disclosure_too_short'
    else if (isRecordableCall && recording != null)
      'recording': recording!.toSyncJson(disclosureProof: disclosureProof),
  };

  static int? _intOrNull(Object? raw) {
    if (raw is int) return raw;
    return int.tryParse('${raw ?? ''}');
  }

  static DateTime? _dateFromMs(Object? raw) {
    final ms = _intOrNull(raw);
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static String _dedupeNumber(String value) {
    final trimmed = value.trim().toLowerCase();
    if (trimmed.isEmpty) return '';
    final digits = trimmed.replaceAll(RegExp(r'\D+'), '');
    if (digits.length == 10 && RegExp(r'^[6-9]').hasMatch(digits)) {
      return '+91$digits';
    }
    if (digits.length == 11 &&
        digits.startsWith('0') &&
        RegExp(r'^[6-9]').hasMatch(digits.substring(1))) {
      return '+91${digits.substring(1)}';
    }
    if (digits.length == 12 &&
        digits.startsWith('91') &&
        RegExp(r'^[6-9]').hasMatch(digits.substring(2))) {
      return '+$digits';
    }
    if (trimmed.startsWith('+') && digits.isNotEmpty) return '+$digits';
    return trimmed.replaceAll(RegExp(r'[\s().-]+'), '');
  }
}

class DeviceRecordingMatch {
  const DeviceRecordingMatch({
    required this.path,
    required this.fileName,
    required this.sourceRoot,
    required this.timestamp,
    required this.counterpartNumber,
    required this.sizeBytes,
    required this.mimeType,
    required this.matchedDeltaMs,
    this.durationMs,
    this.contentUri,
  });

  final String path;
  final String fileName;
  final String sourceRoot;
  final DateTime timestamp;
  final String counterpartNumber;
  final int? durationMs;
  final int sizeBytes;
  final String mimeType;
  final int matchedDeltaMs;
  final String? contentUri;

  static DeviceRecordingMatch? fromJsonOrNull(Object? raw) {
    if (raw is! Map) return null;
    final path = _string(raw['path']);
    final fileName = _string(raw['fileName']);
    final sourceRoot = _string(raw['sourceRoot']);
    final timestampMs = _int(raw['timestampMs']);
    final counterpart = _string(raw['counterpartNumber']);
    final size = _int(raw['sizeBytes']) ?? 0;
    final mime = _string(raw['mimeType']);
    final delta = _int(raw['matchedDeltaMs']) ?? 0;
    final duration = _int(raw['durationMs']);
    final contentUri = _string(raw['contentUri']);
    if (path.isEmpty || fileName.isEmpty || timestampMs == null) return null;
    return DeviceRecordingMatch(
      path: path,
      fileName: fileName,
      sourceRoot: sourceRoot,
      timestamp: DateTime.fromMillisecondsSinceEpoch(timestampMs),
      counterpartNumber: counterpart,
      durationMs: duration == null || duration <= 0 ? null : duration,
      sizeBytes: size < 0 ? 0 : size,
      mimeType: mime.isEmpty ? 'application/octet-stream' : mime,
      matchedDeltaMs: delta < 0 ? -delta : delta,
      contentUri: contentUri.isEmpty ? null : contentUri,
    );
  }

  static String _string(Object? raw) => (raw?.toString() ?? '').trim();

  static int? _int(Object? raw) {
    if (raw is int) return raw;
    return int.tryParse('${raw ?? ''}');
  }

  Map<String, Object?> toSyncJson({CallDisclosureProof? disclosureProof}) => {
    // Clamp to the backend recordingSchema maxes (file_name 220, mime_type 120) for the same
    // reason as DeviceCallLog.toSyncJson — one over-long value must not 400 the whole batch.
    'file_name': _clampLen(fileName, 220),
    'timestamp_ms': timestamp.millisecondsSinceEpoch,
    'size_bytes': sizeBytes,
    'mime_type': _clampLen(mimeType, 120),
    'matched_delta_ms': matchedDeltaMs.clamp(0, 60 * 60 * 1000),
    'duration_ms': durationMs,
    // DPDP §10.4 disclosure proof, attached ONLY when the agent has attested they read the
    // recording-disclosure preamble on this call. Keys mirror the backend /sync + upload
    // recordingSchema; absent when no proof, so an un-attested recording stays gate-blocked.
    if (disclosureProof != null) ...disclosureProof.toSyncJson(),
  };
}

/// Per-call disclosure attestation proof (DPDP §10.4). Captured when an agent confirms they
/// read the recording-disclosure preamble to the customer on a specific call, and attached to
/// that recording's /sync + upload payload so the backend disclosure gate accepts the upload.
/// The app cannot inject audio into an OEM-made recording, so this attestation IS the proof —
/// a per-call timestamp + the version of the preamble text that was in force.
class CallDisclosureProof {
  const CallDisclosureProof({
    required this.preambleVersion,
    required this.acceptedAt,
    required this.language,
  });

  /// Short, stable hash of the active preamble text (see CallSyncApi.preambleVersionFor) — a
  /// change to the preamble in Settings yields a new version, so stale proofs are distinguishable.
  final String preambleVersion;

  /// When the agent attested. With attestation-only capture this is after the call, not mid-call.
  final DateTime acceptedAt;

  /// Language the disclosure was delivered in ('en' | 'hi').
  final String language;

  /// The three keys the backend recordingSchema / uploadUrlSchema accept. `accepted_at` is sent
  /// in UTC ISO-8601 (the backend parses it with parsedDateOrNull, max 80 chars).
  Map<String, Object?> toSyncJson() => {
    'disclosure_preamble_version': preambleVersion,
    'disclosure_accepted_at': acceptedAt.toUtc().toIso8601String(),
    'disclosure_language': language,
  };

  /// Local-persistence form (keeps the raw acceptedAt, re-parsed by [fromJsonOrNull]).
  Map<String, Object?> toStoreJson() => {
    'preamble_version': preambleVersion,
    'accepted_at': acceptedAt.toIso8601String(),
    'language': language,
  };

  static CallDisclosureProof? fromJsonOrNull(Object? raw) {
    if (raw is! Map) return null;
    final version = (raw['preamble_version']?.toString() ?? '').trim();
    final acceptedAt = DateTime.tryParse(raw['accepted_at']?.toString() ?? '');
    final language = (raw['language']?.toString() ?? 'en').trim();
    if (version.isEmpty || acceptedAt == null) return null;
    return CallDisclosureProof(
      preambleVersion: version,
      acceptedAt: acceptedAt,
      language: language == 'hi' ? 'hi' : 'en',
    );
  }
}
