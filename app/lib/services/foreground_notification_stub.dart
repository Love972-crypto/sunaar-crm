/// Fallback no-op (platforms without web js-interop or dart:io). The real impls
/// are foreground_notification_io.dart (Android/iOS, via flutter_local_notifications)
/// and foreground_notification_web.dart (browser Notification API), selected by the
/// conditional import in `fcm_service.dart`.
Future<void> initForegroundNotifications(
  void Function(String deepLink) onTap,
) async {}

void showForegroundOsNotification(
  String title,
  String body, {
  String? deepLink,
}) {}
