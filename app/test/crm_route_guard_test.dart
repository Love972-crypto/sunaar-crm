import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/router.dart';

const _crmPaths = <String>[
  '/app',
  '/app/dashboard',
  '/app/pipeline',
  '/app/tasks',
  '/app/crm-settings',
  '/app/import',
  '/app/import/consent',
  '/app/imports',
  '/app/settings/custom-fields',
  '/app/settings/automations',
  '/app/settings/automations/runs',
  '/app/settings/email-suppression',
  '/app/settings/whatsapp-templates',
  '/app/settings/ai-agents',
  '/app/social/inbox',
  '/app/social/instagram-inbox',
  '/app/leads/new',
  '/app/leads/lead-1/edit',
  '/app/leads/lead-1/conversation',
  '/app/leads/lead-1/consent',
  '/app/leads/lead-1',
  '/app/calls',
  '/app/calls/sync-health',
  '/app/calls/coaching-queue',
  '/app/calls/report',
  '/app/reports/source-performance',
  '/app/reports/funnel',
  '/app/reports/crm',
  '/app/reports/embed',
  '/app/reports/agent-productivity',
  '/app/reports/sla-breach',
  '/app/reports/schedules',
  '/app/reports/custom',
  // D-008 (Q-005, 28-Aug-2026): lead sources and customer messaging joined the
  // CRM boundary. An HR-only admin could previously connect these and broadcast
  // to customers while unable to open a single lead.
  '/app/whatsapp-broadcasts',
  '/app/settings/whatsapp-broadcasts',
  '/app/settings/whatsapp-connect',
  '/app/social/facebook-connect',
  '/app/social/instagram-connect',
  '/app/social/google-sheets-connect',
  '/app/website-forms',
  '/app/lead-webhooks',
];

const _hrAndSharedPaths = <String>[
  '/app/org',
  '/app/attendance',
  '/app/attendance/history',
  '/app/attendance/register',
  '/app/leave/history',
  '/app/movement/my',
  '/app/movement/live',
  '/app/reports',
  '/app/reports/daily-punch',
  '/app/reports/working-hours',
  '/app/reports/leave-taken',
  '/app/reports/corrections',
  '/app/reports/overtime',
  '/app/payroll',
  '/app/settings',
  // D-008 kept these OUT of the CRM boundary on purpose.
  // Outbound webhook events span asset/customer/user/task/attendance domains
  // (eventBus.DOMAIN_EVENT_TYPES), so an HR-only admin legitimately needs them.
  '/app/settings/webhooks',
  '/app/settings/webhook-deliveries',
  // Mixed hubs: they list CRM connectors beside generic developer/data ones, and
  // filter their own CRM cards per is_crm_user rather than being gated wholesale.
  '/app/integrations',
  '/app/webhooks',
];

void main() {
  group('CRM route classification', () {
    test('covers every CRM destination and sales report', () {
      for (final path in _crmPaths) {
        expect(
          isCrmSurfacePath(path),
          isTrue,
          reason: '$path must share the CRM deep-link boundary',
        );
      }
    });

    test('does not capture HR, home, or shared settings destinations', () {
      for (final path in _hrAndSharedPaths) {
        expect(
          isCrmSurfacePath(path),
          isFalse,
          reason: '$path is not a CRM-only destination',
        );
      }
    });

    test('matches complete path segments, not lookalike prefixes', () {
      for (final path in const [
        '/app/callsheet',
        '/app/leadership',
        '/app/tasksheet',
        '/app/imported',
        '/app/reports/customary',
      ]) {
        expect(isCrmSurfacePath(path), isFalse, reason: '$path is a lookalike');
      }
    });
  });

  group('CRM access redirect', () {
    test('HR-only manager-tier accounts return to Punch In', () {
      for (final role in const ['admin', 'manager']) {
        for (final path in _crmPaths) {
          expect(
            crmSurfaceRedirect(path: path, isCrmUser: false, role: role),
            '/app/attendance',
            reason: 'HR-only $role must not deep-link $path',
          );
        }
      }
    });

    test('HR-only employees return to their attendance home', () {
      for (final path in _crmPaths) {
        expect(
          crmSurfaceRedirect(path: path, isCrmUser: false, role: 'user'),
          '/app/attendance',
          reason: 'HR-only employee must not deep-link $path',
        );
      }
    });

    test('CRM users retain CRM access for every role', () {
      for (final role in const ['admin', 'manager', 'user']) {
        for (final path in _crmPaths) {
          expect(
            crmSurfaceRedirect(path: path, isCrmUser: true, role: role),
            isNull,
            reason: 'CRM $role should retain $path',
          );
        }
      }
    });

    test('the owner retains CRM access even when CRM is unticked', () {
      for (final path in _crmPaths) {
        expect(
          crmSurfaceRedirect(path: path, isCrmUser: false, role: 'super_admin'),
          isNull,
          reason: 'the owner should retain $path',
        );
      }
    });

    test(
      'HR and shared destinations are never redirected by the CRM guard',
      () {
        for (final path in _hrAndSharedPaths) {
          expect(
            crmSurfaceRedirect(path: path, isCrmUser: false, role: 'manager'),
            isNull,
            reason: '$path must remain available to its existing role guard',
          );
        }
      },
    );
  });
}
