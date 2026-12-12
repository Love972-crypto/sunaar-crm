import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/pages/app/call_logs_page.dart';

void main() {
  // A fixed reference instant so the stale-age comparison is deterministic.
  final now = DateTime(2026, 6, 21, 12, 0, 0);
  int agoMinutes(int m) =>
      now.subtract(Duration(minutes: m)).millisecondsSinceEpoch;

  // A backlog of [count] calls, the oldest [staleCount] of them past the stale window.
  List<int> backlog({required int count, required int staleCount}) => [
    for (var i = 0; i < staleCount; i++) agoMinutes(60 * 4 + i), // ~4h old → stale
    for (var i = 0; i < count - staleCount; i++) agoMinutes(20 + i), // ~20m old → fresh
  ];

  bool due({
    bool dismissed = false,
    bool canReadCalls = true,
    bool atRisk = true,
    bool hasSyncHistory = true,
    required List<int> dueCallDateMs,
  }) => backgroundSyncHintDue(
    dismissed: dismissed,
    canReadCalls: canReadCalls,
    atRisk: atRisk,
    hasSyncHistory: hasSyncHistory,
    dueCallDateMs: dueCallDateMs,
    now: now,
  );

  test('shows for an at-risk, established device with a stale backlog', () {
    expect(due(dueCallDateMs: backlog(count: 6, staleCount: 2)), isTrue);
  });

  test('hides once dismissed', () {
    expect(
      due(dismissed: true, dueCallDateMs: backlog(count: 6, staleCount: 2)),
      isFalse,
    );
  });

  test('hides when call access is not granted', () {
    expect(
      due(canReadCalls: false, dueCallDateMs: backlog(count: 6, staleCount: 2)),
      isFalse,
    );
  });

  test('hides on a device that is not at risk of background kills', () {
    expect(
      due(atRisk: false, dueCallDateMs: backlog(count: 6, staleCount: 2)),
      isFalse,
    );
  });

  test('hides for a fresh install with no prior sync history', () {
    expect(
      due(
        hasSyncHistory: false,
        dueCallDateMs: backlog(count: 6, staleCount: 2),
      ),
      isFalse,
    );
  });

  test('hides when the backlog is below the minimum', () {
    // 4 stale calls — genuinely stuck, but too few to read as a pattern.
    expect(due(dueCallDateMs: backlog(count: 4, staleCount: 4)), isFalse);
  });

  test('hides for a recent burst with nothing past the stale window', () {
    // A flurry of calls in the last 20 minutes — foreground-on-resume sync clears these.
    expect(due(dueCallDateMs: backlog(count: 8, staleCount: 0)), isFalse);
  });

  test('shows at exactly the minimum backlog when one call is stale', () {
    expect(due(dueCallDateMs: backlog(count: 5, staleCount: 1)), isTrue);
  });

  test('hides on an empty backlog', () {
    expect(due(dueCallDateMs: const []), isFalse);
  });
}
