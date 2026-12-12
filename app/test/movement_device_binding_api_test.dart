import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_tracker.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'movement start and reconcile bind the stable installation id',
    () async {
      final client = ApiClient(AppState());
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (options.path.endsWith('/start')) {
              handler.resolve(
                Response<Map<String, Object?>>(
                  requestOptions: options,
                  data: {
                    'session_id': 'session-1',
                    'movement_token': 'movement-token',
                    'tracking_interval_s': 5,
                    'batch_max_points': 100,
                  },
                ),
              );
              return;
            }
            handler.resolve(
              Response<Map<String, Object?>>(
                requestOptions: options,
                data: {
                  'active': true,
                  'request_id': 'request-1',
                  'session_id': 'session-1',
                  'movement_token': 'movement-token',
                  'tracking_interval_s': 5,
                  'batch_max_points': 100,
                  'purpose': 'Client visit',
                  'collector_state': 'collector_pending',
                },
              ),
            );
          },
        ),
      );
      final api = MovementApi(
        client,
        deviceInstallIdProvider: () async => 'flutter-install-1234',
      );

      await api.start('request-1');
      await api.reconcileActiveSession();

      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.data, {'device_install_id': 'flutter-install-1234'});
      }
    },
  );

  test(
    'movement waits for enrollment before requesting a bound token',
    () async {
      final client = ApiClient(AppState());
      var requests = 0;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.reject(
              DioException(
                requestOptions: options,
                error: 'unexpected request',
              ),
            );
          },
        ),
      );
      final api = MovementApi(
        client,
        deviceInstallIdProvider: () async => 'flutter-install-1234',
        deviceEnrollmentProvider: () async => false,
      );

      await expectLater(api.start('request-1'), throwsStateError);
      expect(requests, 0);
    },
  );

  test(
    'legacy backend fallback deliberately requests an unbound token',
    () async {
      final client = ApiClient(AppState());
      RequestOptions? request;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            request = options;
            handler.resolve(
              Response<Map<String, Object?>>(
                requestOptions: options,
                data: {
                  'session_id': 'session-1',
                  'movement_token': 'legacy-token',
                  'tracking_interval_s': 5,
                  'batch_max_points': 100,
                },
              ),
            );
          },
        ),
      );
      final api = MovementApi(
        client,
        deviceInstallIdProvider: () async => 'flutter-install-1234',
        deviceEnrollmentProvider: () async => null,
      );

      await api.start('request-1');

      expect(request?.data, isNot(contains('device_install_id')));
    },
  );

  test('late start response is rejected after an account switch', () async {
    final client = ApiClient(AppState());
    final requestStarted = Completer<void>();
    final responseGate = Completer<void>();
    var scope = 'tenant-1:user-1';
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          requestStarted.complete();
          await responseGate.future;
          handler.resolve(
            Response<Map<String, Object?>>(
              requestOptions: options,
              data: {
                'session_id': 'session-1',
                'movement_token': 'movement-token',
                'tracking_interval_s': 5,
                'batch_max_points': 100,
              },
            ),
          );
        },
      ),
    );
    final api = MovementApi(
      client,
      deviceInstallIdProvider: () async => 'flutter-install-1234',
      sessionScopeProvider: () => scope,
    );

    final start = api.start('request-1');
    await requestStarted.future;
    scope = 'tenant-1:user-2';
    responseGate.complete();

    await expectLater(start, throwsStateError);
  });

  test(
    'configured Android identity fails closed when it is unavailable',
    () async {
      final client = ApiClient(AppState());
      var requests = 0;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
      final api = MovementApi(
        client,
        deviceInstallIdProvider: () async => '',
        sessionScopeProvider: () => 'tenant-1:user-1',
      );

      await expectLater(api.start('request-1'), throwsStateError);
      expect(requests, 0);
    },
  );

  test(
    'pending session reconcile returns a bound terminal drain token',
    () async {
      final client = ApiClient(AppState());
      RequestOptions? request;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            request = options;
            handler.resolve(
              Response<Map<String, Object?>>(
                requestOptions: options,
                data: {
                  'active': false,
                  'final_drain': true,
                  'drain_expired': false,
                  'request_id': 'request-1',
                  'session_id': 'session-1',
                  'movement_token': 'fresh-terminal-token',
                  'collector_state': 'stopped',
                },
              ),
            );
          },
        ),
      );
      final api = MovementApi(
        client,
        deviceInstallIdProvider: () async => 'flutter-install-1234',
        sessionScopeProvider: () => 'tenant-1:user-1',
      );

      final result = await api.reconcileActiveSession(
        pendingSessionId: 'session-1',
      );

      expect(request?.data, {
        'device_install_id': 'flutter-install-1234',
        'pending_session_id': 'session-1',
      });
      expect(result.active, isFalse);
      expect(result.finalDrain, isTrue);
      expect(result.drainExpired, isFalse);
      expect(result.movementToken, 'fresh-terminal-token');
    },
  );

  test('unresolved same-account drain blocks a new movement start', () async {
    final client = ApiClient(AppState());
    var requests = 0;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests++;
          handler.reject(DioException(requestOptions: options));
        },
      ),
    );
    final api = MovementApi(
      client,
      deviceInstallIdProvider: () async => 'flutter-install-1234',
      sessionScopeProvider: () => 'tenant-1:user-1',
      pendingMovementStopLookupProvider: (scope) async =>
          MovementPendingStopLookup.present(
            MovementPendingStop(
              scope: scope,
              sessionId: 'session-1',
              requestedAt: DateTime.utc(2026, 7, 16),
              eligibleThroughPointId: 42,
            ),
          ),
    );

    await expectLater(api.start('request-2'), throwsStateError);
    expect(requests, 0);
  });

  test('corrupt pending marker blocks start and reconciliation', () async {
    final client = ApiClient(AppState());
    var requests = 0;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests++;
          handler.reject(DioException(requestOptions: options));
        },
      ),
    );
    final api = MovementApi(
      client,
      deviceInstallIdProvider: () async => 'flutter-install-1234',
      sessionScopeProvider: () => 'tenant-1:user-1',
      pendingMovementStopLookupProvider: (_) async =>
          const MovementPendingStopLookup.corrupt(code: 'pending_stop_corrupt'),
    );

    await expectLater(api.start('request-2'), throwsStateError);
    await expectLater(api.reconcileActiveSession(), throwsStateError);
    expect(requests, 0);
  });

  test('start self-heals a stale enrollment once and retries', () async {
    final client = ApiClient(AppState());
    var startCalls = 0;
    var enrollCalls = 0;
    var invalidations = 0;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          startCalls++;
          if (startCalls == 1) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response<Map<String, Object?>>(
                  requestOptions: options,
                  statusCode: 409,
                  data: {'error': 'movement_device_not_enrolled'},
                ),
              ),
            );
            return;
          }
          handler.resolve(
            Response<Map<String, Object?>>(
              requestOptions: options,
              data: {
                'session_id': 'session-1',
                'movement_token': 'movement-token',
                'tracking_interval_s': 5,
                'batch_max_points': 100,
              },
            ),
          );
        },
      ),
    );
    final api = MovementApi(
      client,
      deviceInstallIdProvider: () async => 'flutter-install-1234',
      deviceEnrollmentProvider: () async {
        enrollCalls++;
        return true;
      },
      deviceEnrollmentInvalidator: () async => invalidations++,
    );

    final result = await api.start('request-1');

    expect(result.sessionId, 'session-1');
    expect(startCalls, 2);
    expect(invalidations, 1);
    // Initial bind + the forced re-enrollment on retry.
    expect(enrollCalls, 2);
  });

  test('a persistent not-enrolled failure surfaces after one retry', () async {
    final client = ApiClient(AppState());
    var startCalls = 0;
    var invalidations = 0;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          startCalls++;
          handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.badResponse,
              response: Response<Map<String, Object?>>(
                requestOptions: options,
                statusCode: 409,
                data: {'error': 'movement_device_not_enrolled'},
              ),
            ),
          );
        },
      ),
    );
    final api = MovementApi(
      client,
      deviceInstallIdProvider: () async => 'flutter-install-1234',
      deviceEnrollmentProvider: () async => true,
      deviceEnrollmentInvalidator: () async => invalidations++,
    );

    await expectLater(api.start('request-1'), throwsA(isA<DioException>()));
    // Exactly one repair attempt — never a hot loop.
    expect(startCalls, 2);
    expect(invalidations, 1);
  });

  test('reconcile self-heals a stale enrollment once and retries', () async {
    final client = ApiClient(AppState());
    var calls = 0;
    var invalidations = 0;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls++;
          if (calls == 1) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response<Map<String, Object?>>(
                  requestOptions: options,
                  statusCode: 409,
                  data: {'error': 'movement_device_not_enrolled'},
                ),
              ),
            );
            return;
          }
          handler.resolve(
            Response<Map<String, Object?>>(
              requestOptions: options,
              data: {'active': false, 'session_id': ''},
            ),
          );
        },
      ),
    );
    final api = MovementApi(
      client,
      deviceInstallIdProvider: () async => 'flutter-install-1234',
      deviceEnrollmentProvider: () async => true,
      deviceEnrollmentInvalidator: () async => invalidations++,
    );

    final result = await api.reconcileActiveSession();

    expect(result.active, isFalse);
    expect(calls, 2);
    expect(invalidations, 1);
  });

  test('collector start-failed posts the exact snake-case code', () async {
    final client = ApiClient(AppState());
    RequestOptions? request;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          request = options;
          handler.resolve(
            Response<Map<String, Object?>>(
              requestOptions: options,
              data: const {'status': 'force_stopped'},
            ),
          );
        },
      ),
    );
    final api = MovementApi(client);
    const result = MovementTrackingStartResult(
      status: MovementTrackingStartStatus.unsupportedPlatform,
    );

    await api.reportCollectorStartFailed(
      '0f16776b-99ca-4a71-a0d8-d788dbb265f5',
      code: result.startFailedWireCode!,
    );

    expect(
      request?.path,
      '/v1/movement/sessions/0f16776b-99ca-4a71-a0d8-d788dbb265f5/start-failed',
    );
    expect(request?.data, {'code': 'unsupported_platform'});
  });
}
