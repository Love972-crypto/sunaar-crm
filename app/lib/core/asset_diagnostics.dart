import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:sentry/sentry.dart';

/// Sends a deliberately sanitised Assets failure signal to the app's existing
/// opt-in Sentry pipeline. Request URLs, query values, payloads, headers, user
/// identifiers, and the original Dio exception are never attached.
void reportAssetFailure(
  String operation,
  Object error,
  StackTrace stackTrace, {
  Duration? elapsed,
}) {
  final status = error is DioException ? error.response?.statusCode : null;
  final type = error is DioException
      ? error.type.name
      : error.runtimeType.toString();
  final code = error is DioException && error.response?.data is Map
      ? (error.response!.data as Map)['error']?.toString()
      : null;
  final failure = _SanitisedAssetFailure(
    operation: operation,
    type: type,
    status: status,
    code: code,
    elapsedMs: elapsed?.inMilliseconds,
  );
  debugPrint('[assets] $failure');
  unawaited(
    Sentry.captureException(
      failure,
      stackTrace: stackTrace,
      withScope: (scope) {
        scope.setTag('feature', 'assets');
        scope.setTag('operation', operation);
        scope.setTag('failure_type', type);
        if (status != null) scope.setTag('http_status', '$status');
        if (code != null && code.isNotEmpty) scope.setTag('error_code', code);
        if (elapsed != null) {
          scope.setContexts('assets', {'elapsed_ms': elapsed.inMilliseconds});
        }
      },
    ).catchError((_) => SentryId.empty()),
  );
}

class _SanitisedAssetFailure implements Exception {
  const _SanitisedAssetFailure({
    required this.operation,
    required this.type,
    this.status,
    this.code,
    this.elapsedMs,
  });

  final String operation;
  final String type;
  final int? status;
  final String? code;
  final int? elapsedMs;

  @override
  String toString() =>
      'AssetFailure(operation: $operation, type: $type, '
      'status: ${status ?? 'none'}, code: ${code ?? 'none'}, '
      'elapsed_ms: ${elapsedMs ?? 'unknown'})';
}
