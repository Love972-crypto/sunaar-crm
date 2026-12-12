import 'package:flutter_test/flutter_test.dart';
import 'package:anvatrix_crm/core/deep_link.dart';

void main() {
  group('routeForDeepLink — corrections (Day 58)', () {
    test('correction/<id> → the correction detail route', () {
      expect(
        routeForDeepLink('anvatrix://correction/abc-123'),
        '/app/attendance/corrections/abc-123',
      );
    });

    test('bare correction host → the employee correction list', () {
      expect(
        routeForDeepLink('anvatrix://correction'),
        '/app/attendance/corrections',
      );
    });

    test('plural corrections host is handled the same', () {
      expect(
        routeForDeepLink('anvatrix://corrections/xyz'),
        '/app/attendance/corrections/xyz',
      );
    });

    // The whole point of the Day-58 fix: the `attendance` host must NOT swallow a
    // corrections deep link (that bug would dump the user on the punch screen).
    test(
      'attendance host stays the punch screen (Day-55 reminders untouched)',
      () {
        expect(routeForDeepLink('anvatrix://attendance'), '/app/attendance');
        expect(
          routeForDeepLink('anvatrix://attendance/anything'),
          '/app/attendance',
        );
      },
    );
  });

  group('routeForDeepLink — leave (Day 63)', () {
    test('leave/<id> → the leave detail route', () {
      expect(routeForDeepLink('anvatrix://leave/abc123'), '/app/leave/abc123');
    });

    test('bare leave host → the employee leave history', () {
      expect(routeForDeepLink('anvatrix://leave'), '/app/leave/history');
    });
  });

  group('routeForDeepLink — existing hosts (regression)', () {
    test('lead / customer → /app/leads/<id>', () {
      expect(routeForDeepLink('anvatrix://lead/L1'), '/app/leads/L1');
      expect(routeForDeepLink('anvatrix://customers/C2'), '/app/leads/C2');
    });
    test('task → /app/tasks', () {
      expect(routeForDeepLink('anvatrix://tasks'), '/app/tasks');
    });
    test('null / non-anvatrix → null', () {
      expect(routeForDeepLink(null), isNull);
      expect(routeForDeepLink('https://example.com/x'), isNull);
    });
    test('unknown host → /app', () {
      expect(routeForDeepLink('anvatrix://whatever'), '/app');
    });
  });

  group('routeForDeepLink — coaching (Day 99)', () {
    test('customer/<id>/calls → the customer Calls tab (?tab=calls)', () {
      expect(
        routeForDeepLink('anvatrix://customer/cust-7/calls'),
        '/app/leads/cust-7?tab=calls',
      );
    });

    test('a bare customer host still opens Profile (no tab param)', () {
      expect(
        routeForDeepLink('anvatrix://customer/cust-7'),
        '/app/leads/cust-7',
      );
    });

    test('a non-calls customer sub-segment is ignored (opens Profile)', () {
      expect(
        routeForDeepLink('anvatrix://customer/cust-7/other'),
        '/app/leads/cust-7',
      );
    });

    test('the generic calls host stays the call-sync page', () {
      expect(routeForDeepLink('anvatrix://calls'), '/app/calls');
    });
  });

  group('routeForDeepLink — malformed id segments (producer-bug hardening)', () {
    // A producer that emits `anvatrix://lead/${maybeNull}` would otherwise route to
    // a dead `/app/leads/undefined` detail screen. The guard degrades it to the
    // host's safe fallback instead.
    test(
      'lead/customer with undefined|null id falls back to home (not a dead detail)',
      () {
        expect(routeForDeepLink('anvatrix://lead/undefined'), '/app');
        expect(routeForDeepLink('anvatrix://customers/null'), '/app');
        expect(
          routeForDeepLink('anvatrix://lead/undefined'),
          isNot('/app/leads/undefined'),
        );
      },
    );
    test('correction with undefined id falls back to the corrections list', () {
      expect(
        routeForDeepLink('anvatrix://correction/undefined'),
        '/app/attendance/corrections',
      );
    });
    test('leave with null id falls back to the leave history', () {
      expect(routeForDeepLink('anvatrix://leave/null'), '/app/leave/history');
    });
  });

  group('routeForDeepLink — lead.assigned (Day 107)', () {
    // The Day-107 dispatcher stores deep_link `anvatrix://lead/<customerId>` for lead.assigned.
    // It MUST resolve to the lead detail (the existing `lead` host), never the bare `/app`
    // fallback — otherwise a "new lead assigned" tap silently dumps the agent on the inbox.
    test(
      'the emitted anvatrix://lead/<id> resolves to the lead detail (not the /app fallback)',
      () {
        final route = routeForDeepLink('anvatrix://lead/cust-107');
        expect(route, '/app/leads/cust-107');
        expect(route, isNot('/app'));
      },
    );
  });

  group('routeForDeepLink — asset custody', () {
    test('employee assignment, request and recovery open My Assets', () {
      expect(
        routeForDeepLink('anvatrix://asset-assignment/a1'),
        '/app/my-assets?assignment=a1',
      );
      expect(
        routeForDeepLink('anvatrix://asset-request/r1'),
        '/app/my-assets?request=r1',
      );
      expect(
        routeForDeepLink('anvatrix://asset-recovery/c1'),
        '/app/my-assets?recovery=c1',
      );
    });

    test('administrative request and recovery open the scoped workspace', () {
      expect(
        routeForDeepLink('anvatrix://asset-admin-request/r1'),
        '/app/assets?workspace=requests&request=r1',
      );
      expect(
        routeForDeepLink('anvatrix://asset-admin-recovery/c1'),
        '/app/assets?workspace=requests&recovery=c1',
      );
    });
  });
}
