import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/state/app_state.dart';

/// Unit tests for the pre-login notification-intent quarantine on [AppState].
/// LoginPage consumes and discards it before applying the mandatory Punch In /
/// Organisation first landing. The stash must be atomic and must NOT survive a
/// user switch on a shared device.
void main() {
  // AppState.clear() touches a (best-effort, error-swallowed) secure-storage
  // method channel — initialise the test binding so the channel exists.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stash → consume returns the route exactly once, then null', () {
    final s = AppState();
    expect(s.consumePendingDeepLink(), isNull, reason: 'nothing stashed yet');

    s.stashDeepLink('/app/leads/abc');
    expect(s.pendingDeepLink, '/app/leads/abc');

    expect(s.consumePendingDeepLink(), '/app/leads/abc');
    expect(
      s.consumePendingDeepLink(),
      isNull,
      reason: 'a tapped route must never survive a second consume',
    );
    expect(s.pendingDeepLink, isNull);
  });

  test('a newer stash overwrites an unconsumed one (latest tap wins)', () {
    final s = AppState();
    s.stashDeepLink('/app/leads/one');
    s.stashDeepLink('/app/attendance/corrections/two');
    expect(s.consumePendingDeepLink(), '/app/attendance/corrections/two');
  });

  test(
    'clear() wipes the stash — shared-device safety across a user switch',
    () {
      final s = AppState();
      s.stashDeepLink('/app/leads/secret');
      s.clear();
      expect(
        s.consumePendingDeepLink(),
        isNull,
        reason: "User B must not inherit User A's pending deep link",
      );
    },
  );

  test('stashing does not authenticate or otherwise mutate the session', () {
    final s = AppState();
    s.stashDeepLink('/app/leads/abc');
    expect(s.isAuthenticated, isFalse);
    expect(s.currentUser, isNull);
  });
}
