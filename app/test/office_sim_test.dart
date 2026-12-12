import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/models/device_call_log.dart';
import 'package:anvatrix_crm/models/tenant_settings.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/office_sim_pref.dart';

// Pure logic for office-SIM-only call tracking: the SIM identity/fingerprint, the
// stored selection, the state-machine, the defensive filter, and per-user persistence.
// All runnable with `flutter test` — no device, no backend.

DeviceCallLog _call(int? subId) => DeviceCallLog(
  number: '+91980000000${subId ?? 0}',
  type: DeviceCallType.outgoing,
  durationSeconds: 10,
  date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
  subscriptionId: subId,
);

const _airtel = SimInfo(
  subscriptionId: 2,
  slotIndex: 0,
  carrierName: 'Airtel',
  displayName: 'Airtel',
  number: '+919812343344',
);
const _jio = SimInfo(
  subscriptionId: 5,
  slotIndex: 1,
  carrierName: 'Jio',
  displayName: 'Jio',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('SimInfo', () {
    test('label + last4 derive from the SIM number', () {
      expect(_airtel.last4, '3344');
      expect(_airtel.label, 'Airtel · SIM 1 · ••3344');
      expect(_jio.last4, isNull);
      expect(_jio.label, 'Jio · SIM 2');
    });
    test(
      'fingerprint prefers ICCID, else a composite WITHOUT the re-mintable subId',
      () {
        const withIccid = SimInfo(
          subscriptionId: 2,
          slotIndex: 0,
          carrierName: 'Airtel',
          displayName: 'Airtel',
          iccid: '8991000012345',
        );
        expect(withIccid.fingerprint, 'iccid:8991000012345');
        // Same physical SIM after a reboot that re-minted subscriptionId → SAME fingerprint.
        const sameSimNewSubId = SimInfo(
          subscriptionId: 99,
          slotIndex: 0,
          carrierName: 'Airtel',
          displayName: 'Airtel',
          number: '+919812343344',
        );
        expect(sameSimNewSubId.fingerprint, _airtel.fingerprint);
      },
    );
    test('uses the native hashed SIM identity when available', () {
      const safe = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'icc:safe-sha256',
      );
      expect(safe.fingerprint, 'icc:safe-sha256');
      expect(
        OfficeSimSelection.fromSim(safe).nativeHashedFingerprint,
        'icc:safe-sha256',
      );
    });
  });

  group('OfficeSimSelection', () {
    test('round-trips through JSON', () {
      final sel = OfficeSimSelection.fromSim(_airtel);
      final back = OfficeSimSelection.fromJson(sel.toJson());
      expect(back.fingerprint, sel.fingerprint);
      expect(back.label, sel.label);
      expect(back.subscriptionIdHint, 2);
      expect(back.last4, '3344');
    });
    test('never republishes a raw ICCID into background configuration', () {
      const sim = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        iccid: '8991000012345',
      );
      final selection = OfficeSimSelection.fromSim(sim);
      final safe = selection.nativeHashedFingerprint;
      expect(safe, startsWith('icc:'));
      expect(safe, isNot(contains('8991000012345')));
      expect(selection.toJson().containsKey('iccid'), isFalse);
    });
    // ── P0-21: office-SIM identity is a PRIVACY boundary ────────────────────────────────────
    // The composite fingerprint is carrier|slotIndex|last4|displayName, and last4 is empty
    // whenever the number is withheld (privileged on Android 11+). For two SIMs sharing a
    // carrier and display name it collapses to carrier + slot — so a slot swap, or a
    // same-carrier SIM inserted into the office slot after the real one was removed, used to
    // reproduce the stored hash and bind collection to the PERSONAL SIM. Resolution is now
    // subscription-id first, and only a strong ICC identity may rebind.
    //
    // REWRITTEN from 'resolveCurrentSubId re-matches by fingerprint despite a re-minted subId'.
    // That test asserted the composite rebinding this finding proves is unsafe.

    test('an active subscription id resolves regardless of slot movement', () {
      final sel = OfficeSimSelection.fromSim(
        _airtel,
      ); // picked at subId 2, slot 0
      const airtelMovedSlot = SimInfo(
        subscriptionId: 2, // same subscription…
        slotIndex: 1, // …now in the other slot, so its composite differs
        carrierName: 'Airtel',
        displayName: 'Airtel',
        number: '+919812343344',
      );
      expect(sel.resolveCurrentSubId([airtelMovedSlot, _jio]), 2);
      expect(sel.resolveCurrentSubId([_jio]), isNull); // office SIM absent
    });

    test('a re-minted subscription id WITHOUT an ICC identity fails closed', () {
      final sel = OfficeSimSelection.fromSim(
        _airtel,
      ); // subId 2, composite identity only
      const airtelNewSub = SimInfo(
        subscriptionId: 42, // re-minted
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        number: '+919812343344',
      );
      // Previously this resolved to 42 via the composite. It must now demand a re-pick: with
      // no strong identity we cannot prove this is the same physical SIM.
      expect(sel.resolveCurrentSubId([airtelNewSub, _jio]), isNull);
    });

    test('a strong ICC identity DOES rebind a re-minted subscription id', () {
      const picked = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'icc:same-card',
      );
      final sel = OfficeSimSelection.fromSim(picked);
      expect(sel.strongIdentity, 'icc:same-card');
      const sameCardNewSub = SimInfo(
        subscriptionId: 42,
        slotIndex: 1,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'icc:same-card',
      );
      expect(sel.resolveCurrentSubId([sameCardNewSub, _jio]), 42);
    });

    test('two SIMs claiming the same ICC identity fail closed', () {
      const picked = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'icc:same-card',
      );
      final sel = OfficeSimSelection.fromSim(picked);
      const a = SimInfo(
        subscriptionId: 7,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'icc:same-card',
      );
      const b = SimInfo(
        subscriptionId: 8,
        slotIndex: 1,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'icc:same-card',
      );
      expect(sel.resolveCurrentSubId([a, b]), isNull);
    });

    test('same carrier and display, no numbers, slot swap must not rebind', () {
      // Scenario 1. Both SIMs render as "Airtel" and neither number is readable, so the only
      // thing separating them is the slot. Swapping them must NOT hand the office selection to
      // the other physical SIM.
      const officeSim = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'composite:airtel-slot0',
      );
      final sel = OfficeSimSelection.fromSim(officeSim);
      // After the swap the PERSONAL SIM occupies slot 0 and therefore publishes the stored hash.
      const personalNowInOfficeSlot = SimInfo(
        subscriptionId: 5,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'composite:airtel-slot0',
        simFingerprintAlts: ['composite:airtel-slot0'],
      );
      const officeNowInPersonalSlot = SimInfo(
        subscriptionId: 2,
        slotIndex: 1,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'composite:airtel-slot1',
      );
      // The office SIM is still active under its own subscription id → rule 1 finds it, and the
      // personal SIM is never selected even though it carries the stored composite.
      expect(
        sel.resolveCurrentSim([
          personalNowInOfficeSlot,
          officeNowInPersonalSlot,
        ])?.subscriptionId,
        2,
      );
      // And with the office SIM removed entirely, the personal one must NOT inherit the pick.
      expect(sel.resolveCurrentSubId([personalNowInOfficeSlot]), isNull);
    });

    test('sequential same-slot replacement must not rebind', () {
      // Scenario 7 — the case that ruled out guarding only simultaneous duplicates. The office
      // SIM is gone, ONE subscription is active, and it happens to share carrier + display +
      // slot, so it reproduces the stored composite. There is no duplicate pair to detect.
      const officeSim = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'composite:airtel-slot0',
      );
      final sel = OfficeSimSelection.fromSim(officeSim);
      const replacementInSameSlot = SimInfo(
        subscriptionId: 77,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'composite:airtel-slot0',
        simFingerprintAlts: ['composite:airtel-slot0'],
      );
      expect(sel.resolveCurrentSubId([replacementInSameSlot]), isNull);
    });

    test(
      'a carrier or display rename keeps resolving via the subscription id',
      () {
        // Scenario 6.
        final sel = OfficeSimSelection.fromSim(_airtel); // subId 2
        const renamed = SimInfo(
          subscriptionId: 2,
          slotIndex: 0,
          carrierName: 'Airtel India',
          displayName: 'Work',
          number: '+919812343344',
        );
        expect(sel.resolveCurrentSubId([renamed]), 2);
      },
    );

    // Audit 26-Aug-2026 (P0-1 + P0-21). Granting READ_PHONE_NUMBERS makes the SIM's number
    // readable, so native publishes a DIFFERENT primary composite hash for the same physical
    // SIM. The pick survives that change because the SUBSCRIPTION ID is authoritative (P0-21
    // rule 1) — not because the old composite spelling is still accepted. simFingerprintAlts
    // remains published for corroboration, but it can no longer select a subscription.
    test(
      'a pick survives the READ_PHONE_NUMBERS fingerprint change via its subscription id',
      () {
        // Pre-upgrade: native could not read the number, so it published the number-less hash.
        const preUpgrade = SimInfo(
          subscriptionId: 2,
          slotIndex: 0,
          carrierName: 'Airtel',
          displayName: 'Airtel',
          simFingerprint: 'composite:legacy-no-number',
        );
        final saved = OfficeSimSelection.fromSim(preUpgrade);
        expect(saved.nativeHashedFingerprint, 'composite:legacy-no-number');

        // Post-upgrade: same SIM, new primary, legacy spelling still offered as an alternative.
        const postUpgrade = SimInfo(
          subscriptionId: 2,
          slotIndex: 0,
          carrierName: 'Airtel',
          displayName: 'Airtel',
          number: '+919812343344',
          simFingerprint: 'composite:new-with-number',
          simFingerprintAlts: [
            'composite:new-with-number',
            'composite:legacy-no-number',
          ],
        );
        expect(
          postUpgrade.fingerprintCandidates,
          contains('composite:legacy-no-number'),
        );
        expect(saved.resolveCurrentSubId([postUpgrade]), 2);
        expect(
          saved.resolveCurrentSim([postUpgrade])?.simFingerprint,
          'composite:new-with-number',
        );
      },
    );

    test('a stored fingerprint never rescues a genuinely different SIM', () {
      const saved = SimInfo(
        subscriptionId: 2,
        slotIndex: 0,
        carrierName: 'Airtel',
        displayName: 'Airtel',
        simFingerprint: 'composite:airtel',
      );
      const other = SimInfo(
        subscriptionId: 9,
        slotIndex: 1,
        carrierName: 'Jio',
        displayName: 'Jio',
        simFingerprint: 'composite:jio-new',
        simFingerprintAlts: ['composite:jio-new', 'composite:jio-legacy'],
      );
      expect(
        OfficeSimSelection.fromSim(saved).resolveCurrentSubId([other]),
        isNull,
      );
    });
  });

  group('resolveOfficeSim', () {
    OfficeSimResolution r({
      bool enabled = true,
      bool perm = true,
      OfficeSimSelection? sel,
      List<SimInfo> sims = const [],
      bool history = false,
    }) => resolveOfficeSim(
      filteringEnabledForTenant: enabled,
      phoneStateGranted: perm,
      selection: sel,
      activeSims: sims,
      hasSyncHistory: history,
    );

    test('tenant filtering off → disabled (read all)', () {
      final res = r(enabled: false, sims: [_airtel]);
      expect(res.state, OfficeSimState.disabled);
      expect(res.officeSubscriptionId, isNull);
      expect(res.state.canSync, isTrue);
    });
    test('no READ_PHONE_STATE → noPermission (pause)', () {
      final res = r(perm: false);
      expect(res.state, OfficeSimState.noPermission);
      expect(res.state.canSync, isFalse);
    });
    test('selected + present → selectedPresent with the current subId', () {
      final sel = OfficeSimSelection.fromSim(_airtel);
      final res = r(sel: sel, sims: [_airtel, _jio]);
      expect(res.state, OfficeSimState.selectedPresent);
      expect(res.officeSubscriptionId, 2);
      expect(res.label, _airtel.label);
      expect(res.state.canSync, isTrue);
    });
    test('selected + absent → selectedAbsent (pause, no subId)', () {
      final sel = OfficeSimSelection.fromSim(_airtel);
      final res = r(sel: sel, sims: [_jio]);
      expect(res.state, OfficeSimState.selectedAbsent);
      expect(res.officeSubscriptionId, isNull);
      expect(res.state.canSync, isFalse);
      expect(res.state.needsPicker, isTrue);
    });
    test(
      'never picked + history → unsetLegacy (pause + prompt, no read-all leak)',
      () {
        final res = r(sims: [_airtel, _jio], history: true);
        expect(res.state, OfficeSimState.unsetLegacy);
        expect(res.officeSubscriptionId, isNull);
        // A legacy agent who never picked is now PAUSED until they choose — it must NOT
        // grandfather a read-all (that silently synced personal-SIM calls).
        expect(res.state.canSync, isFalse);
        expect(res.state.needsPicker, isTrue);
      },
    );
    test('never picked + no history → unsetNew (pause until picked)', () {
      final res = r(sims: [_airtel, _jio]);
      expect(res.state, OfficeSimState.unsetNew);
      expect(res.state.canSync, isFalse);
    });
    test(
      'needsAutoPick is the never-picked subset of needsPicker (not selectedAbsent)',
      () {
        expect(OfficeSimState.unsetNew.needsAutoPick, isTrue);
        expect(OfficeSimState.unsetLegacy.needsAutoPick, isTrue);
        // selectedAbsent prompts (banner) but must NOT auto-open a picker — re-inserting the SIM
        // is its real fix.
        expect(OfficeSimState.selectedAbsent.needsAutoPick, isFalse);
        expect(OfficeSimState.selectedAbsent.needsPicker, isTrue);
        expect(OfficeSimState.selectedPresent.needsAutoPick, isFalse);
        expect(OfficeSimState.disabled.needsAutoPick, isFalse);
      },
    );
    // Audit 26-Aug-2026 (P0-2). Every non-canSync state pauses collection outright, so none of
    // them may report 'ok' — that is what kept a never-configured agent looking healthy. These
    // strings are pinned by HEARTBEAT_STATUSES in backend/src/routes/calls.js; a value missing
    // from that enum is a 400 and the heartbeat is silently dropped.
    test('heartbeatStatus never reports ok for a state that cannot sync', () {
      for (final state in OfficeSimState.values) {
        final status = state.heartbeatStatus;
        if (state.canSync) {
          expect(
            status,
            'ok',
            reason: '$state may sync, so it is genuinely ok',
          );
        } else {
          expect(
            status,
            isNot('ok'),
            reason: '$state pauses collection — must not claim ok',
          );
        }
        expect(
          const {
            'ok',
            'low_battery_skip',
            'permission_denied',
            'network',
            'token_expired',
            'error',
            'office_sim_unset',
            'office_sim_absent',
          },
          contains(status),
          reason:
              '$state emits "$status", which backend HEARTBEAT_STATUSES must accept',
        );
      }
    });

    test('heartbeatStatus distinguishes never-picked from removed', () {
      expect(OfficeSimState.unsetNew.heartbeatStatus, 'office_sim_unset');
      expect(OfficeSimState.unsetLegacy.heartbeatStatus, 'office_sim_unset');
      expect(
        OfficeSimState.selectedAbsent.heartbeatStatus,
        'office_sim_absent',
      );
      expect(OfficeSimState.noPermission.heartbeatStatus, 'permission_denied');
    });

    test('backendStatus collapses unset* to "unset"', () {
      expect(OfficeSimState.unsetNew.backendStatus, 'unset');
      expect(OfficeSimState.unsetLegacy.backendStatus, 'unset');
      expect(OfficeSimState.selectedPresent.backendStatus, 'selected_present');
      expect(OfficeSimState.selectedAbsent.backendStatus, 'selected_absent');
      expect(OfficeSimState.noPermission.backendStatus, 'no_permission');
      expect(OfficeSimState.disabled.backendStatus, 'disabled');
    });
  });

  group('OfficeSimGate.filterToOffice', () {
    final gate = OfficeSimGate(const CallLogBridge(), OfficeSimPref());
    test('null officeSubId → keeps every call (read-all)', () {
      final calls = [_call(2), _call(5)];
      expect(gate.filterToOffice(calls, null), calls);
    });
    test('drops a different-SIM row, keeps office + unstamped rows', () {
      final office = _call(2);
      final personal = _call(5);
      final unstamped = _call(null);
      final kept = gate.filterToOffice([office, personal, unstamped], 2);
      expect(kept, [office, unstamped]);
    });
  });

  group('OfficeSimPref persistence (per-user scope)', () {
    test('saves + loads within a user scope; isolated across users', () async {
      final a = OfficeSimPref(() => 't1:userA');
      final b = OfficeSimPref(() => 't1:userB');
      await a.save(OfficeSimSelection.fromSim(_airtel));
      expect((await a.load())!.subscriptionIdHint, 2);
      expect(
        await b.load(),
        isNull,
        reason: 'user B must not see user A office SIM',
      );
      await a.clear();
      expect(await a.load(), isNull);
    });
  });

  group('TenantSettings office-sim parse', () {
    test('absent → defaults ON, not regulated', () {
      final t = TenantSettings.fromJson({'name': 'X'});
      expect(t.officeSimFilteringEnabled, isTrue);
      expect(t.officeSimRegulated, isFalse);
    });
    test('explicit false disables; regulated flag parsed', () {
      final t = TenantSettings.fromJson({
        'name': 'X',
        'office_sim_filtering_enabled': false,
        'office_sim_regulated': true,
      });
      expect(t.officeSimFilteringEnabled, isFalse);
      expect(t.officeSimRegulated, isTrue);
    });
  });

  group('AppUser office-sim mirror', () {
    test('parses + serialises office_sim fields', () {
      final u = AppUser.fromJson({
        'id': 'u',
        'tenant_id': 't',
        'role': 'user',
        'name': 'N',
        'office_sim_label': 'Airtel · SIM 1 · ••3344',
        'office_sim_status': 'selected_present',
      });
      expect(u.officeSimLabel, 'Airtel · SIM 1 · ••3344');
      expect(u.officeSimStatus, 'selected_present');
      expect(u.toJson()['office_sim_status'], 'selected_present');
    });
  });

  // LOCK-STEP CONTRACT with the native side (CallLogScanner.simFingerprint /
  // compositeSimFingerprint, pinned by the same vectors in
  // app/android/app/src/test/kotlin/.../CallLogScannerFingerprintTest.kt). Old stored picks
  // resolve through nativeHashedFingerprint — if either implementation drifts, every existing
  // office-SIM pick silently resolves to selectedAbsent and call sync pauses fleet-wide.
  // Change BOTH tests together, never one.
  group('nativeHashedFingerprint cross-layer vectors', () {
    OfficeSimSelection pick({String? iccid, String? last4}) =>
        OfficeSimSelection(
          fingerprint: 'legacy-raw-fingerprint',
          label: 'Airtel · SIM 2 · ••6655',
          subscriptionIdHint: 7,
          slotIndex: 1,
          carrierName: ' Airtel  India ',
          displayName: 'Work SIM',
          iccid: iccid,
          last4: last4,
        );

    test('icc vector matches the Kotlin fingerprint exactly', () {
      expect(
        pick(
          iccid: '8991 0000-0000 0000 000F',
          last4: '6655',
        ).nativeHashedFingerprint,
        'icc:7d5fc739950a5d61b758c1a5fb44f1215939e6f82cd566aba5a8901843723343',
      );
    });

    test('composite vector matches the Kotlin fingerprint exactly', () {
      // Kotlin derives "6655" from "+91 99887 76655"; Dart hashes the stored last4 verbatim.
      expect(
        pick(last4: '6655').nativeHashedFingerprint,
        'composite:afd2f2bb7616dce4f532e7640bf8181aa20bba588f397e71c3ca65761cb2d2d1',
      );
    });

    test('an explicit native fingerprint is passed through untouched', () {
      const selection = OfficeSimSelection(
        fingerprint: 'icc:abc',
        label: 'L',
        subscriptionIdHint: 1,
        slotIndex: 0,
        carrierName: 'C',
        displayName: 'D',
        nativeFingerprint: 'icc:supplied-by-native',
      );
      expect(selection.nativeHashedFingerprint, 'icc:supplied-by-native');
    });

    test('all-empty attributes yield no fingerprint', () {
      const selection = OfficeSimSelection(
        fingerprint: 'x',
        label: 'L',
        subscriptionIdHint: 1,
        slotIndex: 3,
        carrierName: '   ',
        displayName: ' ',
      );
      expect(selection.nativeHashedFingerprint, isNull);
    });
  });
}
