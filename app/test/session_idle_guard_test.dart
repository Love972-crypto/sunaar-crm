import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/snackbars.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/security_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/session_idle_guard.dart';

// Day 184 — the client-side idle-logout watcher. Verifies: armed (timeout set) → logout after idle;
// disarmed (no timeout) → never logs out.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakePolicyApi extends SecurityApi {
  _FakePolicyApi(this.minutes) : super(_DummyClient());
  final int? minutes;
  @override
  Future<int?> sessionPolicy() async => minutes;
}

AppState _authed() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'agent',
      name: 'A',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(AppState s, SecurityApi api) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AppState>.value(value: s),
    Provider<SecurityApi>.value(value: api),
  ],
  child: MaterialApp(
    scaffoldMessengerKey: rootMessengerKey,
    home: const SessionIdleGuard(
      child: Scaffold(body: Center(child: Text('home'))),
    ),
  ),
);

void main() {
  // clear() fire-and-forgets a secure-storage wipe — stub the channel so the test env doesn't error.
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (call) async => null);
  });

  testWidgets('idle past the timeout signs the user out', (tester) async {
    final s = _authed();
    await tester.pumpWidget(_host(s, _FakePolicyApi(1))); // 1-minute timeout
    await tester.pump(); // run the post-frame → fetch policy
    await tester.pump(
      const Duration(milliseconds: 20),
    ); // async fetch resolves → arm
    expect(s.isAuthenticated, isTrue);

    await tester.pump(
      const Duration(minutes: 1, seconds: 1),
    ); // idle elapses → timer fires
    await tester.pump();
    expect(s.isAuthenticated, isFalse); // signed out
  });

  testWidgets('no timeout set → never signs out (disarmed)', (tester) async {
    final s = _authed();
    await tester.pumpWidget(_host(s, _FakePolicyApi(null)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(minutes: 30));
    await tester.pump();
    expect(s.isAuthenticated, isTrue);
  });
}
