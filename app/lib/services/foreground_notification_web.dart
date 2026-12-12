import 'package:web/web.dart' as web;

/// WEB foreground OS notification via the browser Notification API.
///
/// FCM on web does NOT post a system notification while the tab is focused (the
/// service worker, `web/firebase-messaging-sw.js`, only fires for BACKGROUND /
/// closed tabs). So without this an engaged web user (tab open) sees only the
/// in-app bell — never the Windows/macOS popup other apps show. This posts that
/// popup for a foreground push. Requires the user to have granted the browser
/// notification permission (FcmService requests it at login). Never throws.
Future<void> initForegroundNotifications(
  void Function(String deepLink) onTap,
) async {
  // Background clicks are handled by the service worker; the foreground tab is
  // already focused, so the in-app router shows the content on its own.
}

void showForegroundOsNotification(
  String title,
  String body, {
  String? deepLink,
}) {
  try {
    if (web.Notification.permission != 'granted') return;
    web.Notification(
      title.isEmpty ? 'Anvatrix' : title,
      web.NotificationOptions(
        body: body,
        icon: '/icons/Icon-192.png',
        badge: '/icons/Icon-192.png',
      ),
    );
  } catch (_) {
    // Notifications unsupported / blocked — never break the message flow.
  }
}
