import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// D192 — a small, persisted FIFO of mutations that failed because the device was
/// OFFLINE, to be replayed automatically when connectivity returns.
///
/// SAFETY: only requests explicitly tagged `Options(extra: {'queueable': true})`
/// are ever enqueued, and by contract those ALWAYS carry an `Idempotency-Key`
/// header — so a replay the server already applied (the write landed but the
/// ack was lost) is deduped server-side, never double-applied. Non-idempotent
/// writes are never queued.
///
/// Stored in [SharedPreferences] as a JSON list (the queue is small + bounded —
/// a handful of pending punches/leads, not a full offline database). Capped so a
/// long offline stretch can't grow it without bound.
class QueuedRequest {
  QueuedRequest({
    required this.id,
    required this.method,
    required this.path,
    required this.headers,
    required this.createdAtMs,
    required this.label,
    this.data,
  });

  /// A stable client id (the Idempotency-Key when present) — dedupes the QUEUE
  /// itself so a double-tap while offline doesn't enqueue twice.
  final String id;
  final String method; // POST / PATCH / PUT
  final String path; // full path, e.g. /v1/attendance/punch-in
  final Map<String, dynamic> headers; // MUST include Idempotency-Key
  final Object? data; // JSON body
  final int createdAtMs;

  /// Human label for the "N pending" UI (e.g. 'Punch in', 'Add lead').
  final String label;

  Map<String, dynamic> toJson() => {
    'id': id,
    'method': method,
    'path': path,
    'headers': headers,
    'data': data,
    'createdAtMs': createdAtMs,
    'label': label,
  };

  factory QueuedRequest.fromJson(Map<String, dynamic> j) => QueuedRequest(
    id: (j['id'] ?? '').toString(),
    method: (j['method'] ?? 'POST').toString(),
    path: (j['path'] ?? '').toString(),
    headers: (j['headers'] as Map?)?.cast<String, dynamic>() ?? const {},
    data: j['data'],
    createdAtMs: (j['createdAtMs'] as num?)?.toInt() ?? 0,
    label: (j['label'] ?? 'Change').toString(),
  );
}

class OfflineQueue {
  // ignore: prefer_initializing_formals — a private field can't be a named formal.
  OfflineQueue({SharedPreferences? prefs}) : _prefs = prefs;

  static const _key = 'offline_write_queue_v1';
  static const _cap =
      50; // drop the oldest beyond this so a long outage is bounded

  SharedPreferences? _prefs;
  Future<SharedPreferences> get _p async =>
      _prefs ??= await SharedPreferences.getInstance();

  Future<List<QueuedRequest>> all() async {
    final raw = (await _p).getString(_key);
    if (raw == null || raw.isEmpty) return [];
    final List<dynamic> list;
    try {
      list = jsonDecode(raw) as List;
    } catch (_) {
      return []; // whole blob unparseable → start clean (never crash on a bad payload)
    }
    // Decode element-by-element: ONE malformed entry must not discard every OTHER
    // pending mutation (a single bad row silently losing good queued punches/leads
    // is worse than skipping just the bad one).
    final out = <QueuedRequest>[];
    for (final e in list) {
      try {
        out.add(QueuedRequest.fromJson((e as Map).cast<String, dynamic>()));
      } catch (_) {
        continue; // drop only the unparseable element
      }
    }
    return out;
  }

  Future<int> count() async => (await all()).length;

  Future<void> _write(List<QueuedRequest> items) async {
    final trimmed = items.length > _cap
        ? items.sublist(items.length - _cap)
        : items;
    await (await _p).setString(
      _key,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );
  }

  // Serialize every read-modify-write (enqueue/remove) through one chain so two
  // concurrent mutations can't each read the same snapshot and write it back,
  // silently dropping the other's item (a connectivity flap can fire an enqueue
  // and a drain-remove near-simultaneously).
  Future<void> _tail = Future.value();
  Future<void> _serialized(Future<void> Function() op) {
    final run = _tail.then((_) => op());
    _tail = run.catchError((_) {}); // a failed op must not wedge the chain
    return run;
  }

  /// Add a request, de-duped by [QueuedRequest.id] (a repeat tap offline is a no-op).
  Future<void> enqueue(QueuedRequest req) => _serialized(() async {
    final items = await all();
    if (items.any((e) => e.id == req.id)) return;
    items.add(req);
    await _write(items);
  });

  Future<void> remove(String id) => _serialized(() async {
    final items = await all()
      ..removeWhere((e) => e.id == id);
    await _write(items);
  });

  Future<void> clear() async => (await _p).remove(_key);

  /// Replay every queued request in FIFO order through [dio]. Returns the number
  /// successfully synced. Contract:
  ///   • 2xx → the write landed (or was deduped) → drop from the queue.
  ///   • 4xx (except 408/429) → the request is permanently invalid (stale/rejected)
  ///     → drop it (never loop forever on a bad payload).
  ///   • network error / 5xx / 408 / 429 → still unreachable → STOP; keep this and
  ///     the rest for the next reconnect (preserves FIFO order).
  Future<int> drain(Dio dio) async {
    final items = await all();
    var synced = 0;
    for (final req in items) {
      try {
        await dio.request<dynamic>(
          req.path,
          data: req.data,
          options: Options(
            method: req.method,
            headers: Map<String, dynamic>.from(req.headers),
            // never re-queue a replay, and don't let a stray 401 replay loop.
            extra: const {'queueable': false, '__retried': false},
          ),
        );
        await remove(req.id);
        synced += 1;
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        final transient =
            code == null || code >= 500 || code == 408 || code == 429;
        if (transient)
          break; // still offline / server down — retry the whole tail next time
        // A 4xx (validation/auth/conflict already handled) — the write can never succeed; drop it.
        await remove(req.id);
      }
    }
    return synced;
  }
}
