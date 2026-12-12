import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/models/device_call_log.dart';
import 'package:anvatrix_crm/models/tenant_settings.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_sync_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// DPDP §10.4 — the local disclosure-attestation store backing the Call-logs attest flow. These
// verify the RUNNING result (not just analysis): a stable preamble version, a real round-trip
// through SharedPreferences keyed by device_call_id, and that a blank id is ignored.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  CallSyncApi makeApi() => CallSyncApi(ApiClient(AppState()));

  test(
    'preambleVersionFor is stable for the same text and changes with edits',
    () {
      const a = 'This call may be recorded for quality and training.';
      const b = 'This call may be recorded for quality, training and records.';
      final versionA = CallSyncApi.preambleVersionFor(a);

      expect(versionA, startsWith('p-'));
      expect(
        versionA,
        CallSyncApi.preambleVersionFor('  $a  '),
      ); // trimmed → same version
      expect(
        versionA,
        isNot(CallSyncApi.preambleVersionFor(b)),
      ); // edited text → new version
      expect(CallSyncApi.preambleVersionFor(''), isEmpty);
      expect(CallSyncApi.preambleVersionFor(null), isEmpty);
    },
  );

  test(
    'attestations round-trip through the local store keyed by device_call_id',
    () async {
      final api = makeApi();
      expect(await api.loadAttestations(), isEmpty);

      final proof = CallDisclosureProof(
        preambleVersion: 'p-abc123',
        acceptedAt: DateTime.utc(2026, 6, 20, 9),
        language: 'hi',
      );
      await api.recordAttestation('dc_one', proof);

      final loaded = await api.loadAttestations();
      expect(loaded.keys, contains('dc_one'));
      expect(loaded['dc_one']!.preambleVersion, 'p-abc123');
      expect(loaded['dc_one']!.language, 'hi');
      expect(
        loaded['dc_one']!.acceptedAt.toUtc(),
        DateTime.utc(2026, 6, 20, 9),
      );
    },
  );

  test('re-attesting a call overwrites the prior proof', () async {
    final api = makeApi();
    await api.recordAttestation(
      'dc_one',
      CallDisclosureProof(
        preambleVersion: 'p-old',
        acceptedAt: DateTime.utc(2026, 6, 20, 9),
        language: 'en',
      ),
    );
    await api.recordAttestation(
      'dc_one',
      CallDisclosureProof(
        preambleVersion: 'p-new',
        acceptedAt: DateTime.utc(2026, 6, 20, 10),
        language: 'hi',
      ),
    );

    final loaded = await api.loadAttestations();
    expect(loaded, hasLength(1));
    expect(loaded['dc_one']!.preambleVersion, 'p-new');
    expect(loaded['dc_one']!.language, 'hi');
  });

  test('a blank device_call_id is ignored', () async {
    final api = makeApi();
    await api.recordAttestation(
      '   ',
      CallDisclosureProof(
        preambleVersion: 'p-x',
        acceptedAt: DateTime.utc(2026, 6, 20),
        language: 'en',
      ),
    );
    expect(await api.loadAttestations(), isEmpty);
  });

  group('autoAttestProofFor (admin one-time switch)', () {
    TenantSettings settings({
      bool required = true,
      bool auto = true,
      String? preamble = 'Read this disclosure to the customer.',
    }) => TenantSettings(
      name: 'X',
      recordingDisclosureRequired: required,
      recordingDisclosureConfigured: preamble != null,
      recordingDisclosureAutoAttest: auto,
      recordingDisclosurePreamble: preamble,
    );

    test('returns a standing proof when required + auto + preamble', () {
      final proof = CallSyncApi.autoAttestProofFor(settings());
      expect(proof, isNotNull);
      expect(
        proof!.preambleVersion,
        CallSyncApi.preambleVersionFor('Read this disclosure to the customer.'),
      );
      expect(proof.language, 'hi');
    });

    test(
      'null when auto-attest is off → falls back to per-call attestation',
      () {
        expect(CallSyncApi.autoAttestProofFor(settings(auto: false)), isNull);
      },
    );

    test('null when disclosure is not required', () {
      expect(CallSyncApi.autoAttestProofFor(settings(required: false)), isNull);
    });

    test('null when no preamble is configured (nothing to version)', () {
      expect(CallSyncApi.autoAttestProofFor(settings(preamble: null)), isNull);
    });

    test('null for null settings', () {
      expect(CallSyncApi.autoAttestProofFor(null), isNull);
    });
  });
}
