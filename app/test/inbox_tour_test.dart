import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/inbox_tour.dart';

/// Unit tests for the Day-43 coach-mark GATE. This is the exact spot the 6-agent
/// review flagged as the blocking bug: the tour must key off the signed-in USER,
/// never the per-tenant `tour_completed` (which the Day-40 wizard pre-sets TRUE).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('isDone is false for a fresh user, true after markDone', () async {
    expect(await InboxTour.isDone('u1'), isFalse);
    await InboxTour.markDone('u1');
    expect(await InboxTour.isDone('u1'), isTrue);
  });

  test(
    'the flag is PER-USER — one user done must not affect another',
    () async {
      await InboxTour.markDone('userA');
      expect(await InboxTour.isDone('userA'), isTrue);
      expect(
        await InboxTour.isDone('userB'),
        isFalse,
        reason: 'the tour flag leaked across users (regressed to per-tenant?)',
      );
    },
  );

  test('the key is namespaced by user id', () {
    expect(InboxTour.keyFor('abc'), 'anvatrix.inbox_tour_done_abc');
    expect(InboxTour.keyFor('xyz'), isNot(InboxTour.keyFor('abc')));
  });

  test(
    'empty userId is fail-safe: treated as done, markDone is a no-op',
    () async {
      expect(await InboxTour.isDone(''), isTrue);
      await InboxTour.markDone(
        '',
      ); // must not throw / must not write a stray key
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('anvatrix.inbox_tour_done_'), isNull);
    },
  );

  test('markDone persists under the user-namespaced key', () async {
    await InboxTour.markDone('u9');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('anvatrix.inbox_tour_done_u9'), isTrue);
  });
}
