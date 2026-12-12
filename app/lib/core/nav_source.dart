/// Contextual-back source tagging. A page opened from a hub/card/widget is
/// pushed with
/// `?source=<nav-id>`; `AppShell` validates the id against the signed-in
/// user's visible navigation and renders the shared in-body back icon with an
/// exact-source fallback. The id must be a real nav destination id
/// (`_NavList._routeFor` key) — an unknown or role-invisible id is ignored.
library;

/// Appends `source=<navId>` to [route], preserving any existing query.
String withNavSource(String route, String navId) =>
    route.contains('?') ? '$route&source=$navId' : '$route?source=$navId';
