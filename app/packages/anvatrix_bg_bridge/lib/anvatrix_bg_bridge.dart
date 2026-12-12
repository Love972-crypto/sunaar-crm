import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// App-internal bridge for the FCM BACKGROUND isolate.
///
/// The background isolate registers path plugins via GeneratedPluginRegistrant, so this
/// channel exists there while MainActivity-registered channels do not. A nudge is
/// best-effort transport plumbing by definition: every failure path returns false and
/// nothing ever throws out of here.
class AnvatrixBgBridge {
  const AnvatrixBgBridge._();

  static const MethodChannel _channel = MethodChannel('anvatrix/bg_bridge');

  /// Ask native to enqueue the expedited call-sync capture+drain works.
  static Future<bool> enqueueCallSync() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('enqueueCallSync') ?? false;
    } catch (_) {
      return false;
    }
  }
}
