import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/device_call_log.dart';

class CallLogPermissionStatus {
  const CallLogPermissionStatus({
    required this.supported,
    required this.readCallLogGranted,
    required this.phoneStateGranted,
    required this.mediaAudioRequired,
    required this.mediaAudioGranted,
    required this.manageStorageRequired,
    required this.manageStorageGranted,
    required this.batteryOptimizationRequired,
    required this.batteryOptimizationIgnored,
    required this.oemAutostartRequired,
    required this.manufacturer,
    this.batteryLevelPercent,
    this.recordingSearchRoots = const [],
    this.mediaReadGranted = false,
    this.dataSaverBlocked = false,
    this.backgroundRestricted = false,
    this.autoRevokeAtRisk = false,
    this.recordingFolderRequired = false,
    this.recordingScanGranted,
    this.recordingFolderUri,
    this.recordingFolderLabel,
  });

  final bool supported;
  final bool readCallLogGranted;
  final bool phoneStateGranted;
  final bool mediaAudioRequired;
  final bool mediaAudioGranted;
  final bool manageStorageRequired;
  final bool manageStorageGranted;
  final bool batteryOptimizationRequired;
  final bool batteryOptimizationIgnored;
  final bool oemAutostartRequired;
  final String manufacturer;
  final int? batteryLevelPercent;
  final List<String> recordingSearchRoots;

  /// 23-Jul-2026 audit — Data Saver ON while on a metered network: Android blocks EVERY
  /// background request for the app (sync silently stalls). Fixed from the app's
  /// "Unrestricted data usage" toggle ([CallLogBridge.openDataSaverSettings]).
  final bool dataSaverBlocked;

  /// App-Info "Restricted" battery mode — background jobs are blocked outright; only
  /// App Info → Battery → Unrestricted fixes it (NOT the one-tap exemption dialog).
  final bool backgroundRestricted;

  /// Audit 21-Aug-2026 — Android 11+ "Pause app activity if unused" would revoke the
  /// call/media permissions after ~60-90 unopened days (background sync does not count as
  /// use). Fixed from the unused-app settings ([CallLogBridge.openAutoRevokeSettings]).
  final bool autoRevokeAtRisk;

  /// Audit 21-Aug-2026 — this phone's recorder folder exists on disk but is invisible to
  /// Android's media index, so ONLY the user-picked folder can surface its recordings:
  /// the folder pick is required, not optional, until one is selected.
  final bool recordingFolderRequired;

  /// Day 108 — the media-read permission is granted (READ_MEDIA_AUDIO on 13+ / READ_EXTERNAL_STORAGE
  /// on ≤12), so recordings can be found via MediaStore with NO "All files access" needed. This is
  /// the easy, universal grant the UI leads with.
  final bool mediaReadGranted;

  /// Authoritative native answer: whether recordings can actually be scanned (MediaStore OR all-files
  /// path). Null on an older native build / off-Android → [recordingAccessGranted] falls back to the
  /// legacy field math.
  final bool? recordingScanGranted;
  final String? recordingFolderUri;
  final String? recordingFolderLabel;

  bool get runtimePermissionsGranted => readCallLogGranted && phoneStateGranted;

  bool get callMetadataPermissionsGranted =>
      readCallLogGranted && phoneStateGranted;

  bool get canReadCalls => supported && callMetadataPermissionsGranted;

  bool get needsStorageSettings =>
      supported && manageStorageRequired && !manageStorageGranted;

  /// Day 108 — scanning needs EITHER the media-read permission (MediaStore path) OR all-files access
  /// (raw-file path), not both. Trust the native [recordingScanGranted] when present; otherwise fall
  /// back to the legacy "audio AND storage" math (older native build / tests).
  bool get recordingAccessGranted =>
      recordingScanGranted ??
      ((!mediaAudioRequired || mediaAudioGranted) &&
          (!manageStorageRequired || manageStorageGranted));

  bool get needsRecordingSettings => supported && !recordingAccessGranted;

  bool get needsBatterySettings =>
      supported && batteryOptimizationRequired && !batteryOptimizationIgnored;

  bool get needsOemAutostart => supported && oemAutostartRequired;

  bool get needsAutoRevokeExemption => supported && autoRevokeAtRisk;

  bool get needsRecordingFolder => supported && recordingFolderRequired;

  factory CallLogPermissionStatus.unsupported() =>
      const CallLogPermissionStatus(
        supported: false,
        readCallLogGranted: false,
        phoneStateGranted: false,
        mediaAudioRequired: false,
        mediaAudioGranted: false,
        manageStorageRequired: false,
        manageStorageGranted: false,
        batteryOptimizationRequired: false,
        batteryOptimizationIgnored: false,
        oemAutostartRequired: false,
        manufacturer: '',
        batteryLevelPercent: null,
        recordingSearchRoots: [],
        mediaReadGranted: false,
        recordingScanGranted: false,
      );

  factory CallLogPermissionStatus.fromJson(Map<dynamic, dynamic> json) {
    bool readBool(String key) => json[key] == true;
    String readString(String key) => (json[key] as String? ?? '').trim();
    int? readInt(String key) {
      final value = json[key];
      if (value is int) return value;
      return int.tryParse('${value ?? ''}');
    }

    List<String> readStringList(String key) {
      final value = json[key];
      if (value is! List) return const [];
      return value
          .map((entry) => entry?.toString().trim() ?? '')
          .where((entry) => entry.isNotEmpty)
          .toList(growable: false);
    }

    return CallLogPermissionStatus(
      supported: readBool('supported'),
      readCallLogGranted: readBool('readCallLogGranted'),
      phoneStateGranted: readBool('phoneStateGranted'),
      mediaAudioRequired: readBool('mediaAudioRequired'),
      mediaAudioGranted: readBool('mediaAudioGranted'),
      manageStorageRequired: readBool('manageStorageRequired'),
      manageStorageGranted: readBool('manageStorageGranted'),
      batteryOptimizationRequired: readBool('batteryOptimizationRequired'),
      batteryOptimizationIgnored: readBool('batteryOptimizationIgnored'),
      dataSaverBlocked: readBool('dataSaverBlocked'),
      backgroundRestricted: readBool('backgroundRestricted'),
      autoRevokeAtRisk: readBool('autoRevokeAtRisk'),
      recordingFolderRequired: readBool('recordingFolderRequired'),
      oemAutostartRequired: readBool('oemAutostartRequired'),
      manufacturer: readString('manufacturer'),
      batteryLevelPercent: readInt('batteryLevelPercent'),
      recordingSearchRoots: readStringList('recordingSearchRoots'),
      mediaReadGranted: readBool('mediaReadGranted'),
      recordingScanGranted: json.containsKey('recordingScanGranted')
          ? json['recordingScanGranted'] == true
          : null,
      recordingFolderUri: readString('recordingFolderUri').isEmpty
          ? null
          : readString('recordingFolderUri'),
      recordingFolderLabel: readString('recordingFolderLabel').isEmpty
          ? null
          : readString('recordingFolderLabel'),
    );
  }
}

/// A Play-safe Storage Access Framework tree chosen by the employee. The URI
/// stays native; Flutter renders only the display-safe folder label.
class RecordingFolderSelection {
  const RecordingFolderSelection({required this.uri, required this.label});

  final String uri;
  final String label;

  factory RecordingFolderSelection.fromJson(Map<dynamic, dynamic> json) {
    final uri = (json['uri'] ?? '').toString().trim();
    final label = (json['label'] ?? '').toString().trim();
    return RecordingFolderSelection(
      uri: uri,
      label: label.isEmpty ? 'Selected recording folder' : label,
    );
  }
}

/// One active SIM / subscription as enumerated by the native layer
/// (SubscriptionManager). Used to build + re-match the agent's office-SIM choice.
class SimInfo {
  const SimInfo({
    required this.subscriptionId,
    required this.slotIndex,
    required this.carrierName,
    required this.displayName,
    this.number,
    this.iccid,
    this.simFingerprint,
    this.simFingerprintAlts = const [],
  });

  /// The CURRENT subscription id. Re-mintable across reboots / SIM re-insert, so it is
  /// a runtime handle ONLY — never the stable identity (see [fingerprint]).
  final int subscriptionId;
  final int slotIndex;
  final String carrierName;
  final String displayName;
  final String?
  number; // SIM's own number; usually masked/absent on Android 10+
  final String?
  iccid; // rarely available to a non-privileged app on Android 10+
  final String? simFingerprint; // native SHA-256 identity; never a raw ICCID

  /// Audit 26-Aug-2026 (P0-1) — EVERY fingerprint spelling this SIM may already be stored
  /// under, primary first (native `simFingerprintCandidates`). Granting READ_PHONE_NUMBERS
  /// makes the SIM's number readable, which changes the composite hash; matching a saved pick
  /// against this whole list is what stops the upgrade resolving every pick to selectedAbsent.
  final List<String> simFingerprintAlts;

  /// The saved-pick matcher: [fingerprint] plus every legacy spelling, de-duplicated.
  List<String> get fingerprintCandidates {
    final out = <String>{fingerprint};
    for (final alt in simFingerprintAlts) {
      final clean = alt.trim();
      if (clean.isNotEmpty) out.add(clean);
    }
    return out.toList(growable: false);
  }

  /// Last 4 digits of the SIM's own number, when the OS exposed it.
  String? get last4 {
    final digits = (number ?? '').replaceAll(RegExp(r'\D+'), '');
    return digits.length >= 4 ? digits.substring(digits.length - 4) : null;
  }

  /// STABLE identity for re-matching this SIM after a reboot / re-insert, when the
  /// subscriptionId may have been re-minted. Prefer a real ICCID; otherwise a composite
  /// of the stable-ish attributes. subscriptionId is deliberately excluded.
  String get fingerprint {
    final safe = (simFingerprint ?? '').trim();
    if (safe.isNotEmpty) return safe;
    final icc = (iccid ?? '').trim();
    if (icc.isNotEmpty) return 'iccid:$icc';
    final carrier = carrierName.trim().toLowerCase();
    final name = displayName.trim().toLowerCase();
    return 'composite:$carrier|$slotIndex|${last4 ?? ''}|$name';
  }

  /// Human label for the picker / "Tracking:" chip, e.g. "Airtel · SIM 1 · ••3344"
  /// (the ••last4 is dropped when the number is unavailable).
  String get label {
    final carrier = carrierName.trim().isNotEmpty
        ? carrierName.trim()
        : (displayName.trim().isNotEmpty ? displayName.trim() : 'SIM');
    final tail = last4 != null ? ' · ••$last4' : '';
    return '$carrier · SIM ${slotIndex + 1}$tail';
  }

  factory SimInfo.fromJson(Map<dynamic, dynamic> json) {
    int readInt(String key) {
      final v = json[key];
      if (v is int) return v;
      return int.tryParse('${v ?? ''}') ?? -1;
    }

    String readStr(String key) => (json[key] as String? ?? '').trim();
    String? readNullable(String key) {
      final s = (json[key] as String?)?.trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return SimInfo(
      subscriptionId: readInt('subscriptionId'),
      slotIndex: readInt('slotIndex'),
      carrierName: readStr('carrierName'),
      displayName: readStr('displayName'),
      number: readNullable('number'),
      iccid: readNullable('iccid'),
      simFingerprint: readNullable('simFingerprint'),
      simFingerprintAlts: ((json['simFingerprintAlts'] as List?) ?? const [])
          .map((entry) => entry?.toString().trim() ?? '')
          .where((entry) => entry.isNotEmpty)
          .toList(growable: false),
    );
  }
}

/// One sub-folder in the recording-folder browser, with a hint of whether it (shallowly) holds
/// audio files — so the agent can spot where their phone saves call recordings.
class RecordingFolderEntry {
  const RecordingFolderEntry({
    required this.name,
    required this.path,
    required this.hasAudio,
  });

  final String name;
  final String path;
  final bool hasAudio;

  factory RecordingFolderEntry.fromJson(Map<dynamic, dynamic> j) =>
      RecordingFolderEntry(
        name: (j['name'] as String? ?? '').trim(),
        path: (j['path'] as String? ?? '').trim(),
        hasAudio: j['hasAudio'] == true,
      );
}

/// One level of the recording-folder browser: the current folder, its parent (null at the root),
/// and its sub-folders.
class RecordingFolderListing {
  const RecordingFolderListing({
    required this.path,
    this.parent,
    this.folders = const [],
  });

  final String path;
  final String? parent;
  final List<RecordingFolderEntry> folders;

  factory RecordingFolderListing.fromJson(Map<dynamic, dynamic> j) =>
      RecordingFolderListing(
        path: (j['path'] as String? ?? '').trim(),
        parent: (j['parent'] as String?)?.trim(),
        folders: ((j['folders'] as List?) ?? const [])
            .whereType<Map<dynamic, dynamic>>()
            .map(RecordingFolderEntry.fromJson)
            .toList(),
      );
}

class CallLogBridge {
  const CallLogBridge();

  static const MethodChannel _channel = MethodChannel(
    'flutter_call_log_bridge',
  );

  bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<CallLogPermissionStatus> permissionStatus() async {
    if (!isAndroid) return CallLogPermissionStatus.unsupported();
    try {
      // Native status is cheap, but a wedged platform channel must never leave the Call-logs page
      // stuck on "Checking call access…" — this timeout surfaces it as a normal error+retry instead.
      final result = await _channel
          .invokeMapMethod<String, dynamic>('getPermissionStatus')
          .timeout(const Duration(seconds: 15));
      return CallLogPermissionStatus.fromJson(result ?? const {});
    } on MissingPluginException {
      return CallLogPermissionStatus.unsupported();
    }
  }

  Future<CallLogPermissionStatus> requestPermissions() async {
    if (!isAndroid) return CallLogPermissionStatus.unsupported();
    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('requestPermissions')
          .timeout(const Duration(minutes: 2));
      return CallLogPermissionStatus.fromJson(result ?? const {});
    } on TimeoutException {
      // The platform callback can be lost if the Activity is recreated while the
      // system permission dialog is open (the native pending-result leaks on the
      // old instance). Fall back to a fresh status read so this future never hangs.
      return permissionStatus();
    } on MissingPluginException {
      return CallLogPermissionStatus.unsupported();
    }
  }

  /// Returns whether the intended settings screen actually launched, so the UI never
  /// shows a false "settings opened" success on a silent no-op (Day 92).
  Future<bool> openManageStorageSettings() async {
    if (!isAndroid) return false;
    return await _channel.invokeMethod<bool>('openManageStorageSettings') ??
        false;
  }

  Future<List<String>> recordingSearchRoots() async {
    if (!isAndroid) return const [];
    final result = await _channel.invokeListMethod<dynamic>(
      'getRecordingSearchRoots',
    );
    return (result ?? const [])
        .map((entry) => entry?.toString().trim() ?? '')
        .where((entry) => entry.isNotEmpty)
        .toList(growable: false);
  }

  /// Returns whether the battery-optimization screen actually opened.
  Future<bool> openBatteryOptimizationSettings() async {
    if (!isAndroid) return false;
    return await _channel.invokeMethod<bool>(
          'openBatteryOptimizationSettings',
        ) ??
        false;
  }

  /// Opens the app's "Unrestricted data usage" toggle (Data Saver whitelist) —
  /// the fix for [CallLogPermissionStatus.dataSaverBlocked]. App Info fallback native-side.
  Future<bool> openDataSaverSettings() async {
    if (!isAndroid) return false;
    return await _channel.invokeMethod<bool>('openDataSaverSettings') ?? false;
  }

  /// Opens the Android 11+ unused-app settings so the agent can turn OFF "Pause app
  /// activity if unused" — the fix for [CallLogPermissionStatus.autoRevokeAtRisk].
  /// App Info fallback native-side.
  Future<bool> openAutoRevokeSettings() async {
    if (!isAndroid) return false;
    return await _channel.invokeMethod<bool>('openAutoRevokeSettings') ?? false;
  }

  /// Returns whether the OEM auto-start manager actually opened (false → the UI shows
  /// manual steps + an App Info fallback; there is NO generic fallback inside this call).
  Future<bool> openOemAutostartSettings() async {
    if (!isAndroid) return false;
    return await _channel.invokeMethod<bool>('openOemAutostartSettings') ??
        false;
  }

  /// Guaranteed-resolvable App Info screen — the explicit last-resort the UI offers when
  /// an OEM deep link misses. Returns whether it opened.
  Future<bool> openAppSettings() async {
    if (!isAndroid) return false;
    return await _channel.invokeMethod<bool>('openAppSettings') ?? false;
  }

  /// Opens Android's Storage Access Framework tree picker and persists the
  /// returned read permission natively. Cancellation returns null.
  Future<RecordingFolderSelection?> chooseRecordingFolder() async {
    if (!isAndroid) return null;
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'chooseRecordingFolder',
    );
    if (result == null) return null;
    final selection = RecordingFolderSelection.fromJson(result);
    return selection.uri.isEmpty ? null : selection;
  }

  Future<RecordingFolderSelection?> getRecordingFolderSelection() async {
    if (!isAndroid) return null;
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'getRecordingFolderSelection',
    );
    if (result == null) return null;
    final selection = RecordingFolderSelection.fromJson(result);
    return selection.uri.isEmpty ? null : selection;
  }

  /// Lists sub-folders of [path] (default: internal-storage root) for the in-app recording-folder
  /// browser. Off-Android returns an empty listing.
  Future<RecordingFolderListing> listRecordingFolders({String? path}) async {
    if (!isAndroid) return const RecordingFolderListing(path: '');
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'listRecordingFolders',
      {'path': ?path},
    );
    return RecordingFolderListing.fromJson(result ?? const {});
  }

  /// The agent's manually-picked recording folder (null → none; auto-detect only).
  Future<String?> getRecordingFolder() async {
    if (!isAndroid) return null;
    return _channel.invokeMethod<String>('getRecordingFolder');
  }

  /// Persist (natively) the folder the agent picked, so [getRecentCalls] scans it from now on.
  Future<void> setRecordingFolder(String path) async {
    if (!isAndroid) return;
    await _channel.invokeMethod<bool>('setRecordingFolder', {'path': path});
  }

  /// Clear the manual recording folder (back to auto-detect only).
  Future<void> clearRecordingFolder() async {
    if (!isAndroid) return;
    await _channel.invokeMethod<bool>('clearRecordingFolder');
  }

  /// Active SIMs for the office-SIM picker. Empty off-Android, or when READ_PHONE_STATE
  /// is not granted (the native side returns an empty list rather than throwing).
  Future<List<SimInfo>> listSims() async {
    if (!isAndroid) return const [];
    try {
      // On the Call-logs load path (via the office-SIM gate). The native side enumerates SIMs over a
      // telephony Binder that can stall during a modem/SIM state transition, so bound it — a
      // non-answer degrades to "no SIMs", which the gate treats as a resolvable state (same as when
      // READ_PHONE_STATE is denied), instead of hanging the loader forever.
      final result = await _channel
          .invokeListMethod<dynamic>('listSims')
          .timeout(const Duration(seconds: 12));
      return (result ?? const [])
          .whereType<Map<dynamic, dynamic>>()
          .map(SimInfo.fromJson)
          .where((s) => s.subscriptionId >= 0)
          .toList();
    } on TimeoutException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// Reads recent device calls. When [officeSubscriptionId] is non-null, the NATIVE layer
  /// drops every call NOT on that SIM *before* it scans or matches any recording — so a
  /// personal-SIM call's metadata and audio never leave the device.
  ///
  /// ⚠️ Pass null ONLY to intentionally read ALL SIMs (tenant filtering disabled). NEVER pass
  /// null when an office SIM is selected but currently absent, or when the agent has not picked
  /// yet — the caller must pause sync instead, or personal calls would leak.
  Future<List<DeviceCallLog>> getRecentCalls({
    int? officeSubscriptionId,
  }) async {
    if (!isAndroid) return const [];
    // The native read appends a TIME-BOUNDED recording scan (see CallLogReader), so it returns
    // promptly on its own. This client-side timeout is the final guard: even a fully wedged platform
    // channel can only surface as a "couldn't read calls" error with retry — never an endless spinner.
    final result = await _channel
        .invokeListMethod<dynamic>(
          'getRecentCalls',
          officeSubscriptionId == null
              ? null
              : {'officeSubscriptionId': officeSubscriptionId},
        )
        .timeout(const Duration(seconds: 45));
    return (result ?? const [])
        .whereType<Map<dynamic, dynamic>>()
        .map(DeviceCallLog.fromJson)
        .toList();
  }

  /// Copies a MediaStore-only recording into the app cache after native size/mtime stability
  /// checks. Android 10 exposes a readable `content://` handle but its synthetic raw path may be
  /// inaccessible to Dart's [XFile], so foreground/manual-disclosure uploads use this snapshot.
  Future<String?> materializeRecording(DeviceRecordingMatch recording) async {
    final contentUri = recording.contentUri?.trim();
    if (!isAndroid || contentUri == null || contentUri.isEmpty) return null;
    try {
      final path = await _channel.invokeMethod<String>('materializeRecording', {
        'contentUri': contentUri,
        'fileName': recording.fileName,
        'expectedSizeBytes': recording.sizeBytes,
        'timestampMs': recording.timestamp.millisecondsSinceEpoch,
      });
      final clean = path?.trim();
      return clean == null || clean.isEmpty ? null : clean;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Releases only a native-created cache snapshot. Native canonical-path validation prevents an
  /// arbitrary path from being deleted even if a caller passes the wrong value.
  Future<void> releaseMaterializedRecording(String path) async {
    if (!isAndroid || path.trim().isEmpty) return;
    try {
      await _channel.invokeMethod<bool>('releaseMaterializedRecording', {
        'path': path,
      });
    } on MissingPluginException {
      // Older native build: its cache owns no snapshot from this method.
    } on PlatformException {
      // Cache cleanup is best-effort; the native TTL prune heals an interrupted release.
    }
  }
}
