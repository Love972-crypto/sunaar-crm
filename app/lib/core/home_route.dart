/// Single source of truth for the screen shown immediately after authentication.
///
/// Every auth entry point uses this helper: fresh login, restored sessions,
/// native root redirects, and the router's auth-screen backstop.
///
/// The owner (`super_admin`) lands on the Organisation overview and is never
/// sent to a personal punch/call-tracking surface. Every other signed-in role â€”
/// CRM-enabled or HR-only, admin/manager/user â€” lands on Punch In first. This
/// keeps the first daily action obvious and removes CRM-vs-HR landing drift.
///
/// [isCrmUser] remains in the signature because all callers already supply it
/// and CRM route visibility still relies on the flag; landing no longer does.
String homeRouteFor({required bool isCrmUser, required String role}) {
  if (role == 'super_admin') return '/app/org';
  return '/app/attendance';
}
