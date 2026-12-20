import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/home_route.dart';

/// Locks the daily post-auth entry: owner -> Organisation; everyone else ->
/// Punch In, regardless of CRM entitlement.
void main() {
  group('homeRouteFor - post-auth landing', () {
    test('the owner always lands on Organisation overview', () {
      for (final isCrmUser in [true, false]) {
        expect(
          homeRouteFor(isCrmUser: isCrmUser, role: 'super_admin'),
          '/app/org',
        );
      }
    });

    test(
      'the owner lands on the CRM dashboard when the HR section is hidden',
      () {
        for (final isCrmUser in [true, false]) {
          expect(
            homeRouteFor(
              isCrmUser: isCrmUser,
              role: 'super_admin',
              hrHidden: true,
            ),
            '/app/dashboard',
          );
        }
      },
    );

    test('every non-owner role lands on Punch In', () {
      for (final role in ['admin', 'manager', 'user', '']) {
        for (final isCrmUser in [true, false]) {
          expect(
            homeRouteFor(isCrmUser: isCrmUser, role: role),
            '/app/attendance',
            reason: '$role / CRM=$isCrmUser must start at Punch In',
          );
        }
      }
    });
  });
}
