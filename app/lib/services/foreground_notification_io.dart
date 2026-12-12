import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// ANDROID/iOS foreground OS notification via flutter_local_notifications.
///
/// FCM auto-displays a tray notification only when the app is in the BACKGROUND /
/// killed. While the app is in the FOREGROUND it just delivers `onMessage` to Dart
/// and posts NO tray notification — so an in-app user would otherwise see only the
/// bell. This posts the same OS notification for a foreground push, reusing the
/// EXACT channel id the backend sends on (`anvatrix_default`, also created in
/// MainActivity.kt). Best-effort: never throws.
final FlutterLocalNotificationsPlugin _plugin =
    FlutterLocalNotificationsPlugin();
bool _inited = false;
int _seq = 0;
void Function(String deepLink)? _onTap;

Future<void> initForegroundNotifications(
  void Function(String deepLink) onTap,
) async {
  _onTap = onTap;
  if (_inited) return;
  try {
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosInit = DarwinInitializationSettings();
    const settings = InitializationSettings(android: androidInit, iOS: iosInit);
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (resp) {
        final payload = resp.payload;
        if (payload != null && payload.isNotEmpty) _onTap?.call(payload);
      },
    );
    // Reuse the SAME high-importance channel the backend pushes on (firebase.js
    // channelId 'anvatrix_default') + MainActivity.kt already created — so the
    // foreground popup looks identical to a background push.
    const channel = AndroidNotificationChannel(
      'anvatrix_default',
      'Anvatrix',
      description: 'Anvatrix notifications',
      importance: Importance.high,
    );
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(channel);
    _inited = true;
  } catch (e) {
    debugPrint('[fcm] local-notification init skipped: $e');
  }
}

void showForegroundOsNotification(
  String title,
  String body, {
  String? deepLink,
}) {
  if (!_inited)
    return; // init runs at login; a push before that is a rare no-op
  const details = NotificationDetails(
    android: AndroidNotificationDetails(
      'anvatrix_default',
      'Anvatrix',
      channelDescription: 'Anvatrix notifications',
      importance: Importance.high,
      priority: Priority.high,
    ),
    iOS: DarwinNotificationDetails(),
  );
  _plugin.show(
    id: _seq++ & 0x7fffffff,
    title: title.isEmpty ? 'Anvatrix' : title,
    body: body,
    notificationDetails: details,
    payload: deepLink,
  );
}
