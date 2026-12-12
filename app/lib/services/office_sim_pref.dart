import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device_call_log.dart';
import 'call_log_bridge.dart';

typedef OfficeSimChanged = void Function();

/// Office-SIM-only call tracking — the agent's chosen "office" SIM, stored LOCALLY
/// (authoritative) and re-matched by [SimInfo.fingerprint] so a reboot / SIM re-insert
/// that re-mints the subscriptionId never silently loses the selection (which would
/// otherwise pause sync for no visible reason).
class OfficeSimSelection {
  const OfficeSimSelection({
    required this.fingerprint,
    required this.label,
    required this.subscriptionIdHint,
    required this.slotIndex,
    required this.carrierName,
    required this.displayName,
    this.nativeFingerprint,
    this.iccid,
    this.last4,
  });

  final String fingerprint; // stable identity (SimInfo.fingerprint)
  final String label; // display label, e.g. "Airtel · SIM 1 · ••3344"
  final int subscriptionIdHint; // subId at pick time — re-mintable, a hint only
  final int slotIndex;
  final String carrierName;
  final String displayName;
  final String? nativeFingerprint;
  final String? iccid;
  final String? last4;

  /// Privacy-safe native identity. The raw ICCID never enters Flutter
  /// SharedPreferences or diagnostics; native compares the same SHA-256 form.
  String? get nativeHashedFingerprint {
    final supplied = (nativeFingerprint ?? '').trim();
    if (supplied.isNotEmpty) return supplied;
    final normalized = (iccid ?? '').trim().toLowerCase().replaceAll(
      RegExp('[^a-z0-9]'),
      '',
    );
    if (normalized.length >= 8) {
      return 'icc:${sha256.convert(utf8.encode(normalized))}';
    }
    String normalize(String value) =>
        value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final carrier = normalize(carrierName);
    final display = normalize(displayName);
    final tail = (last4 ?? '').replaceAll(RegExp(r'\D+'), '');
    if (carrier.isEmpty && display.isEmpty && tail.isEmpty) return null;
    final source = 'composite:$carrier|$slotIndex|$tail|$display';
    return 'composite:${sha256.convert(utf8.encode(source))}';
  }

  factory OfficeSimSelection.fromSim(SimInfo sim) => OfficeSimSelection(
    fingerprint: sim.fingerprint,
    label: sim.label,
    subscriptionIdHint: sim.subscriptionId,
    slotIndex: sim.slotIndex,
    carrierName: sim.carrierName,
    displayName: sim.displayName,
    nativeFingerprint: sim.simFingerprint,
    iccid: sim.iccid,
    last4: sim.last4,
  );

  /// A genuinely strong physical-SIM identity, or null. Only the ICC-derived hash qualifies:
  /// it is derived from the SIM card itself, so it survives slot movement and subscription-id
  /// re-minting. A `composite:` hash does NOT qualify — see [resolveCurrentSim].
  String? get strongIdentity {
    final value = (nativeHashedFingerprint ?? '').trim();
    return value.startsWith('icc:') ? value : null;
  }

  /// Find this office SIM in the CURRENT active list and return it. null → the office SIM is
  /// NOT active (removed / unresolved); the caller MUST pause sync, never fall back to sync-all
  /// and never bind to a different SIM.
  ///
  /// Audit 26-Aug-2026 (P0-21) — resolution order, subscription-id first:
  ///
  ///   1. The persisted [subscriptionIdHint] is authoritative within this installation. If that
  ///      exact subscription is still active it resolves, **regardless of slot movement**.
  ///   2. Otherwise only a [strongIdentity] (ICC hash) may rebind automatically, and only when
  ///      exactly ONE active SIM carries it — two matches fail closed.
  ///   3. A `composite:` fingerprint may NEVER select a different subscription.
  ///
  /// Why rule 3 exists: the composite is `carrier | slotIndex | last4 | displayName`, and `last4`
  /// is empty whenever the number is withheld. For two SIMs sharing a carrier and display name
  /// the identity collapses to **carrier + slot**, so a slot swap — or a same-carrier SIM later
  /// inserted into the office slot after the real one was removed — reproduced the stored hash
  /// and silently rebound the office selection to the personal SIM. That is a privacy leak, not
  /// a missing-calls bug, so it fails closed and demands an explicit re-pick instead.
  SimInfo? resolveCurrentSim(List<SimInfo> active) {
    // 1 — exact subscription id, slot-independent.
    if (subscriptionIdHint >= 0) {
      for (final sim in active) {
        if (sim.subscriptionId == subscriptionIdHint) return sim;
      }
    }
    // 2 — strong identity only, and only when unambiguous.
    final strong = strongIdentity;
    if (strong != null) {
      SimInfo? found;
      for (final sim in active) {
        if (sim.fingerprintCandidates.contains(strong)) {
          if (found != null) return null; // two SIMs claim it → fail closed
          found = sim;
        }
      }
      if (found != null) return found;
    }
    // 3 — never rebind through a composite.
    return null;
  }

  /// The office SIM's (possibly re-minted) current subscriptionId, or null when it is not active.
  int? resolveCurrentSubId(List<SimInfo> active) =>
      resolveCurrentSim(active)?.subscriptionId;

  Map<String, dynamic> toJson() => {
    'fingerprint': fingerprint,
    'label': label,
    'subscription_id_hint': subscriptionIdHint,
    'slot_index': slotIndex,
    'carrier_name': carrierName,
    'display_name': displayName,
    'native_fingerprint': nativeHashedFingerprint,
    'last4': last4,
  };

  factory OfficeSimSelection.fromJson(Map<dynamic, dynamic> j) {
    int readInt(String key) {
      final v = j[key];
      if (v is int) return v;
      return int.tryParse('${v ?? ''}') ?? -1;
    }

    String readStr(String key) => (j[key] as String? ?? '').trim();
    String? readNullable(String key) {
      final s = (j[key] as String?)?.trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    final legacyIccid = readNullable('iccid');
    final nativeFingerprint = readNullable('native_fingerprint');
    final provisional = OfficeSimSelection(
      fingerprint: readStr('fingerprint'),
      label: readStr('label'),
      subscriptionIdHint: readInt('subscription_id_hint'),
      slotIndex: readInt('slot_index'),
      carrierName: readStr('carrier_name'),
      displayName: readStr('display_name'),
      nativeFingerprint: nativeFingerprint,
      iccid: legacyIccid,
      last4: readNullable('last4'),
    );
    return OfficeSimSelection(
      fingerprint: provisional.fingerprint,
      label: provisional.label,
      subscriptionIdHint: provisional.subscriptionIdHint,
      slotIndex: provisional.slotIndex,
      carrierName: provisional.carrierName,
      displayName: provisional.displayName,
      nativeFingerprint: provisional.nativeHashedFingerprint,
      last4: provisional.last4,
    );
  }
}

/// The office-SIM state for one sync attempt. Drives whether/how calls are read and what
/// the agent + admin see. There is NO silent failure: every non-tracking state is surfaced
/// (paused + flagged), never a quiet sync-all of personal calls.
enum OfficeSimState {
  /// Tenant filtering OFF (admin) — read ALL SIMs (today's behaviour).
  disabled,

  /// READ_PHONE_STATE missing — calls can't be attributed to a SIM → pause + prompt.
  noPermission,

  /// Office SIM active → read ONLY its calls.
  selectedPresent,

  /// Office SIM selected but NOT in the active list → pause (no personal leak) + flag.
  selectedAbsent,

  /// Never picked + prior sync history → pause + non-dismissible prompt. (Previously this
  /// grandfathered a read-all, but that silently synced personal-SIM calls; an existing agent
  /// who never picked is now paused until they choose, exactly like [unsetNew]. The split is
  /// kept only so the prompt can say "you were tracking every SIM — pick one now".)
  unsetLegacy,

  /// Never picked + no history (new agent) → force a pick first; pause until then.
  unsetNew,
}

extension OfficeSimStateX on OfficeSimState {
  /// The value mirrored to the backend `users.office_sim_status` (audit / admin).
  /// unsetNew + unsetLegacy collapse to 'unset' — the new/legacy split is local UX only.
  String get backendStatus => switch (this) {
    OfficeSimState.disabled => 'disabled',
    OfficeSimState.noPermission => 'no_permission',
    OfficeSimState.selectedPresent => 'selected_present',
    OfficeSimState.selectedAbsent => 'selected_absent',
    OfficeSimState.unsetLegacy => 'unset',
    OfficeSimState.unsetNew => 'unset',
  };

  /// Audit 26-Aug-2026 (P0-2) — the `/v1/calls/heartbeat` status this state must report.
  ///
  /// Every non-[canSync] state PAUSES collection outright (`bg_sync_allowed=false`), so the
  /// device captures zero calls. Reporting plain 'ok' here — which is what it used to do — left
  /// such a phone showing as healthy on the dashboard forever, outside the degraded/alert
  /// ladder, which is why a never-configured agent could go unnoticed indefinitely. These
  /// strings are pinned by `HEARTBEAT_STATUSES` in backend/src/routes/calls.js; the backend must
  /// be deployed BEFORE an APK that sends the new values (an unknown status is a 400, and
  /// `sendHeartbeat` swallows it — the device would then look dark rather than mislabelled).
  String get heartbeatStatus => switch (this) {
    OfficeSimState.selectedPresent || OfficeSimState.disabled => 'ok',
    OfficeSimState.noPermission => 'permission_denied',
    OfficeSimState.selectedAbsent => 'office_sim_absent',
    OfficeSimState.unsetNew || OfficeSimState.unsetLegacy => 'office_sim_unset',
  };

  /// True when calls may be read this attempt. selectedPresent reads office-only; disabled
  /// reads all SIMs (see [OfficeSimResolution.officeSubscriptionId]). unsetLegacy is NO LONGER
  /// here: an agent who never picked is paused (and prompted) rather than leaking every SIM.
  bool get canSync =>
      this == OfficeSimState.selectedPresent || this == OfficeSimState.disabled;

  /// True when the agent should be prompted (non-dismissibly) to pick an office SIM.
  bool get needsPicker =>
      this == OfficeSimState.unsetNew ||
      this == OfficeSimState.unsetLegacy ||
      this == OfficeSimState.selectedAbsent;

  /// True for the never-picked states that should AUTO-OPEN the picker (a strict subset of
  /// [needsPicker]). selectedAbsent is deliberately excluded — it shows the banner, but its real
  /// fix is re-inserting the SIM, so popping a picker over it would be wrong.
  bool get needsAutoPick =>
      this == OfficeSimState.unsetNew || this == OfficeSimState.unsetLegacy;
}

class OfficeSimResolution {
  const OfficeSimResolution(
    this.state, {
    this.officeSubscriptionId,
    this.label,
  });

  final OfficeSimState state;

  /// Non-null ONLY for selectedPresent — the subId to pass to getRecentCalls so the native
  /// layer drops every other SIM. null means "read all SIMs" (disabled — tenant filtering off).
  final int? officeSubscriptionId;
  final String? label;
}

/// Pure state-machine: given the inputs, decide the office-SIM state for this attempt.
/// No I/O — unit-tested directly. Single-SIM auto-select is handled by the CALLER (it
/// persists the lone SIM as the selection, then this resolves it as selectedPresent).
OfficeSimResolution resolveOfficeSim({
  required bool filteringEnabledForTenant,
  required bool phoneStateGranted,
  required OfficeSimSelection? selection,
  required List<SimInfo> activeSims,
  required bool hasSyncHistory,
}) {
  if (!filteringEnabledForTenant) {
    return const OfficeSimResolution(OfficeSimState.disabled);
  }
  if (!phoneStateGranted) {
    return const OfficeSimResolution(OfficeSimState.noPermission);
  }
  if (selection != null) {
    final subId = selection.resolveCurrentSubId(activeSims);
    if (subId != null) {
      return OfficeSimResolution(
        OfficeSimState.selectedPresent,
        officeSubscriptionId: subId,
        label: selection.label,
      );
    }
    return OfficeSimResolution(
      OfficeSimState.selectedAbsent,
      label: selection.label,
    );
  }
  // Never picked.
  return hasSyncHistory
      ? const OfficeSimResolution(OfficeSimState.unsetLegacy)
      : const OfficeSimResolution(OfficeSimState.unsetNew);
}

/// Per-user-scoped local store of the office-SIM choice (mirrors CallSyncApi's
/// SharedPreferences scope pattern). SharedPreferences is already device-local, so the
/// USER scope is what matters: user A's office SIM must not be user B's on a shared phone.
class OfficeSimPref {
  OfficeSimPref([this._scopeKeyProvider]);

  final String Function()? _scopeKeyProvider;
  final Set<OfficeSimChanged> _listeners = <OfficeSimChanged>{};

  static const String _prefix = 'anvatrix.office_sim.pref';

  Future<OfficeSimSelection?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(await _key());
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final selection = OfficeSimSelection.fromJson(jsonDecode(raw) as Map);
      return selection.fingerprint.isEmpty ? null : selection;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(OfficeSimSelection selection) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(await _key(), jsonEncode(selection.toJson()));
    _notifyChanged();
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(await _key());
    _notifyChanged();
  }

  /// Native background configuration must be republished as soon as the user
  /// changes the office SIM. Lifecycle-only listeners leave a fail-closed worker
  /// disabled until a later resume, which can lose the first calls after setup.
  void addListener(OfficeSimChanged listener) => _listeners.add(listener);

  void removeListener(OfficeSimChanged listener) => _listeners.remove(listener);

  void _notifyChanged() {
    for (final listener in List<OfficeSimChanged>.of(_listeners)) {
      listener();
    }
  }

  Future<String> _key() async {
    final scope = _scopeKeyProvider?.call().trim();
    final safeScope = (scope == null || scope.isEmpty ? 'anonymous' : scope)
        .replaceAll(RegExp(r'[^a-zA-Z0-9_.:-]+'), '_');
    return '$_prefix.$safeScope';
  }
}

/// Orchestrates the office-SIM gate for a sync attempt — the SHARED entry point used by
/// BOTH the background scheduler and the manual "Sync calls" button, so the two can never
/// diverge on which calls are read (a standing concern in this codebase). The pure decision
/// lives in [resolveOfficeSim]; this adds the I/O (enumerate SIMs, load / auto-save the pick).
class OfficeSimGate {
  OfficeSimGate(this._bridge, this._pref);

  final CallLogBridge _bridge;
  final OfficeSimPref _pref;

  Future<OfficeSimResolution> resolve({
    required bool filteringEnabled,
    required bool phoneStateGranted,
    required bool hasSyncHistory,
  }) async {
    final sims = await _bridge.listSims();
    var selection = await _pref.load();
    // Single-SIM device → auto-select the only SIM (no prompt), then resolve as present.
    if (selection == null &&
        filteringEnabled &&
        phoneStateGranted &&
        sims.length == 1) {
      selection = OfficeSimSelection.fromSim(sims.first);
      await _pref.save(selection);
    }
    // Audit 26-Aug-2026 (P0-21) self-heal, refresh-only. Runs ONLY after [resolveCurrentSim] has
    // already proven identity by subscription id or by a strong ICC hash, so this can never
    // re-point a selection at a different SIM — it just refreshes the stored snapshot when the
    // OS view drifted (the number became readable so the composite changed, the subscription id
    // was re-minted and we rebound via ICC, the carrier renamed itself). Re-saving also
    // republishes the native worker's `bg_office_sub_id` / `bg_office_sim_fingerprint`.
    if (selection != null) {
      final matched = selection.resolveCurrentSim(sims);
      if (matched != null) {
        final primary = (matched.simFingerprint ?? '').trim();
        final drifted =
            matched.subscriptionId != selection.subscriptionIdHint ||
            (primary.isNotEmpty &&
                primary != (selection.nativeHashedFingerprint ?? ''));
        if (drifted) {
          selection = OfficeSimSelection.fromSim(matched);
          await _pref.save(selection);
        }
      }
    }
    return resolveOfficeSim(
      filteringEnabledForTenant: filteringEnabled,
      phoneStateGranted: phoneStateGranted,
      selection: selection,
      activeSims: sims,
      hasSyncHistory: hasSyncHistory,
    );
  }

  /// Defensive second gate on the rows the native layer returned: drop any row whose
  /// stamped subscriptionId is a DIFFERENT SIM than the office one. Rows with no SIM stamp
  /// are kept — the native layer already authoritatively dropped non-office rows, so trust
  /// it when it could not resolve a subId. A null [officeSubscriptionId] means read-all.
  List<DeviceCallLog> filterToOffice(
    List<DeviceCallLog> calls,
    int? officeSubscriptionId,
  ) {
    if (officeSubscriptionId == null) return calls;
    return calls
        .where(
          (c) =>
              c.subscriptionId == null ||
              c.subscriptionId == officeSubscriptionId,
        )
        .toList(growable: false);
  }
}
