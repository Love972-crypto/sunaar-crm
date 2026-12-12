import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/router.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// Route-resolution guard (HRMS Phase-4 · Day 6) — the Reports landing card grid
// (reports_page.dart) navigates with context.push('<surface>?source=reports')
// (§4.7 contextual back). The render
// tests mount those report pages DIRECTLY, so a MISSING GoRoute would not be caught
// there and the card would fall through to go_router's unthemed "page not found".
//
// This asserts the real appRouter actually RESOLVES every surface the landing links
// to (RouteMatchList.isError == false), so dead report-card navigation fails CI here.

/// The exact surfaces reports_page.dart's cards push (lines 57/65/73/88/97/104).
const _reportSurfaces = <String>[
  '/app/attendance/register',
  '/app/reports/daily-punch',
  '/app/reports/working-hours',
  '/app/reports/leave-taken',
  '/app/reports/corrections',
  '/app/reports/overtime',
];

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

void main() {
  test('every Reports landing card navigates to a REGISTERED route', () {
    final router = createAppRouter(_adminState());
    for (final path in _reportSurfaces) {
      final match = router.configuration.findMatch(Uri.parse(path));
      expect(
        match.isError,
        isFalse,
        reason:
            'No GoRoute resolves "$path" — the Reports card is dead navigation. '
            'Register it in router.dart.',
      );
    }
  });

  test(
    'the Reports landing itself and the source-performance report still resolve',
    () {
      final router = createAppRouter(_adminState());
      for (final path in const [
        '/app/reports',
        '/app/reports/source-performance',
      ]) {
        final match = router.configuration.findMatch(Uri.parse(path));
        expect(match.isError, isFalse, reason: 'expected "$path" to resolve');
      }
    },
  );
}
