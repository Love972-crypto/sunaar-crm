import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// Unit-tests the ApiClient `_onError` 429 arm in isolation — no MaterialApp, so the
// root-overlay toast (AppSnack.globalWarning) is a harmless no-op; we assert the
// SIDE-EFFECTS the rest of the app relies on:
//   • parsed + clamped Retry-After stashed on the request (`__429_retry_after`)
//   • a de-dupe flag for pages with their own catch (`__429_toasted`)
//   • a 429 on the refresh path NEVER clears the session (a rate window != auth fail)
//   • the original error still surfaces to the caller (handler.next, not swallowed)

/// A fake adapter that returns one canned HTTP response for every request.
class _CannedAdapter implements HttpClientAdapter {
  _CannedAdapter({required this.statusCode, this.retryAfter});

  final int statusCode;
  final String? retryAfter;
  static const String body = '{"error":"too_many_requests"}';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      body,
      statusCode,
      headers: {
        'content-type': ['application/json'],
        if (retryAfter != null) 'retry-after': [retryAfter!],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ApiClient _client(
  AppState state, {
  required int statusCode,
  String? retryAfter,
}) {
  final c = ApiClient(state);
  c.dio.httpClientAdapter = _CannedAdapter(
    statusCode: statusCode,
    retryAfter: retryAfter,
  );
  return c;
}

AppState _authedState() {
  final s = AppState();
  // Populate tokens without needing an AppUser (the interceptor only reads tokens).
  s.updateTokens(accessToken: 'access', refreshToken: 'refresh');
  return s;
}

void main() {
  test(
    '429 stashes the clamped Retry-After + toast flag, then rethrows',
    () async {
      final state = _authedState();
      final client = _client(state, statusCode: 429, retryAfter: '45');

      DioException? caught;
      try {
        await client.dio.get('/v1/customers');
      } on DioException catch (e) {
        caught = e;
      }

      expect(
        caught,
        isNotNull,
        reason: 'the 429 must still surface to the caller',
      );
      expect(caught!.response?.statusCode, 429);
      expect(caught.requestOptions.extra['__429_retry_after'], 45);
      expect(caught.requestOptions.extra['__429_toasted'], true);
      // The session is untouched for a normal-path 429.
      expect(state.accessToken, 'access');
    },
  );

  test('missing Retry-After header → defaults to 60s', () async {
    final state = _authedState();
    final client = _client(state, statusCode: 429); // no retry-after

    DioException? caught;
    try {
      await client.dio.get('/v1/customers');
    } on DioException catch (e) {
      caught = e;
    }

    expect(caught!.requestOptions.extra['__429_retry_after'], 60);
  });

  test('absurd Retry-After is clamped to 120s (no lock-out)', () async {
    final state = _authedState();
    final client = _client(state, statusCode: 429, retryAfter: '99999');

    DioException? caught;
    try {
      await client.dio.get('/v1/customers');
    } on DioException catch (e) {
      caught = e;
    }

    expect(caught!.requestOptions.extra['__429_retry_after'], 120);
  });

  test('429 on the /auth/refresh path does NOT clear the session', () async {
    final state = _authedState();
    final client = _client(state, statusCode: 429, retryAfter: '30');

    DioException? caught;
    try {
      await client.dio.post(
        '/auth/refresh',
        data: {'refresh_token': 'refresh'},
      );
    } on DioException catch (e) {
      caught = e;
    }

    expect(caught, isNotNull);
    expect(caught!.response?.statusCode, 429);
    // CRITICAL: a rate window on refresh is not an auth failure — stay logged in.
    expect(state.accessToken, 'access');
    expect(state.refreshToken, 'refresh');
    // And it must NOT be treated like the toasted resource 429 either.
    expect(caught.requestOptions.extra['__429_toasted'], isNot(true));
  });
}
