import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/services/offline_queue.dart';

// D192 — the offline write queue's persistence + drain contract. Uses
// SharedPreferences.setMockInitialValues (no platform) + a fake Dio adapter that
// returns a canned status (or throws a network error) per call, so drain() is
// exercised end-to-end without a server.

QueuedRequest _req(String id, {String label = 'Punch in'}) => QueuedRequest(
  id: id,
  method: 'POST',
  path: '/v1/attendance/punch-in',
  headers: {'Idempotency-Key': id},
  data: const {'lat': 1.0, 'lng': 2.0},
  createdAtMs: 1000,
  label: label,
);

/// A Dio adapter that maps a request path (or a per-call counter) to a result.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);
  final ResponseBody Function(RequestOptions o) handler;
  final List<String> calls = [];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add('${options.method} ${options.path}');
    return handler(options);
  }
}

Dio _dioReturning(
  int Function(int callIndex) statusFor, {
  Set<int> networkFail = const {},
}) {
  var i = -1;
  final dio = Dio(BaseOptions(baseUrl: 'https://x'));
  dio.httpClientAdapter = _FakeAdapter((o) {
    i += 1;
    if (networkFail.contains(i)) {
      throw DioException(
        requestOptions: o,
        type: DioExceptionType.connectionError,
      );
    }
    return ResponseBody.fromString(
      '{}',
      statusFor(i),
      headers: {
        'content-type': ['application/json'],
      },
    );
  });
  return dio;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('enqueue persists + count; de-dupes by id', () async {
    final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
    await q.enqueue(_req('a'));
    await q.enqueue(_req('b'));
    await q.enqueue(_req('a')); // duplicate id → no-op
    expect(await q.count(), 2);
    final ids = (await q.all()).map((e) => e.id).toList();
    expect(ids, ['a', 'b']); // FIFO order preserved
  });

  test('survives a corrupt blob (returns empty, never throws)', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('offline_write_queue_v1', 'not json{{');
    final q = OfflineQueue(prefs: prefs);
    expect(await q.all(), isEmpty);
  });

  test('one corrupt element does not discard the OTHER queued items', () async {
    final prefs = await SharedPreferences.getInstance();
    // A valid element, a malformed element (missing/!map), and another valid one.
    await prefs.setString(
      'offline_write_queue_v1',
      '[{"id":"a","method":"POST","path":"/p","headers":{},"data":null,'
          '"createdAtMs":1,"label":"Punch in"},'
          '42,' // a bare number — not a Map → unparseable element
          '{"id":"c","method":"POST","path":"/p","headers":{},"data":null,'
          '"createdAtMs":1,"label":"Punch in"}]',
    );
    final q = OfflineQueue(prefs: prefs);
    final ids = (await q.all()).map((e) => e.id).toList();
    expect(ids, [
      'a',
      'c',
    ], reason: 'only the bad element is skipped, not the whole queue');
  });

  test(
    'concurrent enqueues both land (no read-modify-write lost update)',
    () async {
      final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
      // Fire both WITHOUT awaiting between them — without serialization each reads
      // the same empty snapshot and the second write clobbers the first.
      final f1 = q.enqueue(_req('a'));
      final f2 = q.enqueue(_req('b'));
      await Future.wait([f1, f2]);
      final ids = (await q.all()).map((e) => e.id).toList()..sort();
      expect(ids, ['a', 'b'], reason: 'both concurrent enqueues must persist');
    },
  );

  test('drain: a 2xx replay removes the item', () async {
    final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
    await q.enqueue(_req('a'));
    await q.enqueue(_req('b'));
    final synced = await q.drain(_dioReturning((_) => 200));
    expect(synced, 2);
    expect(await q.count(), 0);
  });

  test(
    'drain: a 4xx (permanently invalid) is DROPPED, not retried forever',
    () async {
      final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
      await q.enqueue(_req('a'));
      // 409 conflict (e.g. already applied + rejected) → drop it.
      final synced = await q.drain(_dioReturning((_) => 409));
      expect(synced, 0);
      expect(
        await q.count(),
        0,
        reason: 'a 4xx payload can never succeed → removed',
      );
    },
  );

  test(
    'drain: a network error KEEPS the item + the tail (retry next reconnect)',
    () async {
      final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
      await q.enqueue(_req('a'));
      await q.enqueue(_req('b'));
      // first call network-fails → stop, keep both.
      final dio = _dioReturning((_) => 200, networkFail: {0});
      final synced = await q.drain(dio);
      expect(synced, 0);
      expect(
        await q.count(),
        2,
        reason: 'still offline → whole queue preserved in order',
      );
    },
  );

  test(
    'drain: partial — first succeeds (2xx), second network-fails → keeps only the tail',
    () async {
      final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
      await q.enqueue(_req('a'));
      await q.enqueue(_req('b'));
      final dio = _dioReturning((_) => 200, networkFail: {1}); // 2nd call fails
      final synced = await q.drain(dio);
      expect(synced, 1);
      final remaining = (await q.all()).map((e) => e.id).toList();
      expect(remaining, ['b']);
    },
  );

  test('cap: the queue never grows past 50 (oldest dropped)', () async {
    final q = OfflineQueue(prefs: await SharedPreferences.getInstance());
    for (var n = 0; n < 55; n += 1) {
      await q.enqueue(_req('id$n'));
    }
    expect(await q.count(), 50);
    final ids = (await q.all()).map((e) => e.id).toList();
    expect(ids.first, 'id5', reason: 'the 5 oldest were trimmed');
    expect(ids.last, 'id54');
  });
}
