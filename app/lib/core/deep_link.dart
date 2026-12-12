/// Map an `anvatrix://…` deep link to an in-app go_router route. Single source of
/// truth shared by FCM push taps (fcm_service.dart) AND the in-app notification
/// panel (notifications_panel.dart), so a new host can't route in one place and
/// 404 in the other. Accepts singular + plural hosts. Task reminders land on
/// `/app/tasks` (no task-detail route in V1); customers/leads → `/app/leads/<id>`.
/// A producer bug like `anvatrix://lead/${maybeNull}` can emit a path segment that
/// is empty or the literal string `undefined` / `null`. Routing that to a detail
/// page (`/app/leads/undefined`) would land the user on a dead 404 screen, with no
/// error surfaced. Treat such a segment as "no id" so the host falls back to its
/// safe list/home route instead — a producer typo degrades gracefully.
bool _hasId(List<String> seg) =>
    seg.isNotEmpty &&
    seg.first.isNotEmpty &&
    seg.first != 'undefined' &&
    seg.first != 'null';

String? routeForDeepLink(String? link) {
  if (link == null || !link.startsWith('anvatrix://')) return null;
  final uri = Uri.tryParse(link);
  if (uri == null) return null;
  final seg = uri.pathSegments;
  switch (uri.host) {
    case 'task':
    case 'tasks':
      return '/app/tasks';
    case 'lead':
    case 'leads':
    case 'customer':
    case 'customers':
      if (!_hasId(seg)) return '/app';
      // Day 99 — a coaching-feedback push targets the customer's Calls TAB specifically
      // (`anvatrix://customer/<id>/calls`); the ?tab=calls query tells CustomerDetailPage to
      // open on Calls (index 3) instead of Profile. A bare customer host opens Profile.
      if (seg.length >= 2 && seg[1] == 'calls') return '/app/leads/${seg.first}?tab=calls';
      return '/app/leads/${seg.first}';
    case 'home':
      return '/app';
    case 'attendance':
      return '/app/attendance';
    // Call-sync setup (Day 92). A 'your calls stopped syncing' / setup push lands on the
    // Call logs page (the OEM auto-start + battery guide) rather than the generic dashboard.
    case 'calls':
    case 'call':
      return '/app/calls';
    // Correction notifications (Day 58+). Singular host `correction`; a bare host
    // opens the employee's correction list. The existing `attendance` case is left
    // untouched (it serves Day-55 punch reminders).
    case 'correction':
    case 'corrections':
      return _hasId(seg)
          ? '/app/attendance/corrections/${seg.first}'
          : '/app/attendance/corrections';
    // Leave notifications (Day 63). `anvatrix://leave/<id>` → that request's detail; a bare
    // host → the employee's own leave history. Both targets are registered GoRoutes.
    case 'leave':
    case 'leaves':
      return _hasId(seg) ? '/app/leave/${seg.first}' : '/app/leave/history';
    // Movement notifications. `anvatrix://movement/<id>` → that request's detail (role-open); a bare
    // host → the employee's own movement list.
    case 'movement':
    case 'movements':
      return _hasId(seg) ? '/app/movement/${seg.first}' : '/app/movement/my';
    // Asset notifications deliberately split employee and administrative
    // destinations so a self-service recipient never lands on an unauthorized
    // register route. Query-opened sheets remain refresh/deep-link safe.
    case 'asset-assignment':
    case 'asset-assignments':
      return _hasId(seg)
          ? '/app/my-assets?assignment=${seg.first}'
          : '/app/my-assets';
    case 'asset-request':
    case 'asset-requests':
      return _hasId(seg)
          ? '/app/my-assets?request=${seg.first}'
          : '/app/my-assets';
    case 'asset-recovery':
    case 'asset-recoveries':
      return _hasId(seg)
          ? '/app/my-assets?recovery=${seg.first}'
          : '/app/my-assets';
    case 'asset-admin-request':
      return _hasId(seg)
          ? '/app/assets?workspace=requests&request=${seg.first}'
          : '/app/assets?workspace=requests';
    case 'asset-admin-recovery':
      return _hasId(seg)
          ? '/app/assets?workspace=requests&recovery=${seg.first}'
          : '/app/assets?workspace=requests';
    default:
      return '/app';
  }
}
