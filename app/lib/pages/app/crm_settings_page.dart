import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/attendance_ui.dart';
import 'app_shell.dart';

/// The scroll view the whole hub sits in. Keyed so a test can prove it spends
/// NOTHING of its own: the two blocks below own every inset on this page, and a
/// stray top/bottom pad here would stack on top of the contract's.
const Key crmSettingsScrollKey = ValueKey<String>('crm-settings-scroll');

/// The page-level header inset. Carries `context.workforceHeaderPadding` — the
/// gutter the page title and the tile grid share (`D-401`; CRM configuration ›
/// CRM Settings Desktop `521:3792` / DARK `521:4051`, File 00
/// `bIRI07j8SI8A8AOzCxHGfg`, W5 page `97:2`, as audited 5 Sep 2026).
///
/// This screen has a desktop frame and its dark twin and NOTHING else — no
/// tablet frame, no mobile frame (`G5-IMPLEMENTATION-MANIFEST.json` surface 55:
/// `bandsDrawn` is Desktop 1280 and Desktop 1280 · dark). The tablet band takes
/// the desktop number because the contract's own tablet value equals it across
/// this wave, and the mobile row (16 / 16 / gap 12) is the HOUSE CONVENTION
/// every adopted screen uses at that band rather than a frame-backed
/// measurement. It is not invented for this page and it is not droppable: the
/// route renders on a phone inside the nav shell, so a phone number must exist.
const Key crmSettingsHeaderKey = ValueKey<String>('crm-settings-header');

/// The tile sections under that header, at the SAME gutter —
/// `context.workforceBodyPadding`. Keyed separately so a body that drifted off
/// the header's x fails loudly instead of looking almost right.
const Key crmSettingsBodyKey = ValueKey<String>('crm-settings-body');

/// Discoverable CRM configuration hub.
///
/// This page never duplicates an editor. Each tile opens the existing canonical
/// route, preserving bookmarks, permissions, mutation behavior, and audit logs.
///
/// Body gutter: the hub used to inherit `AttendanceContent`'s app-wide default,
/// a TWO-way switch on `Responsive` whose edge is 900 spending 16 or 24. (The
/// old expression is deliberately not quoted here — a source-text guard greps a
/// comment as happily as it greps code.) The contract's bands are 320–599 /
/// 600–1023 / 1024+ at 28 / 28 / 16, so a 700px window took a phone's 16 where
/// the frame asks 28, and a 1000px window took a desktop's 24 where it also asks
/// 28. `AttendanceContent` is now switched off with `horizontalPadding: 0` and
/// the inset is spent in the two keyed blocks: the header owns the body's top
/// pad and the section gap below itself, the block under it opens at 0 and
/// spends the bottom pad.
class CrmSettingsPage extends StatelessWidget {
  const CrmSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      child: ListView(
        key: crmSettingsScrollKey,
        physics: const AlwaysScrollableScrollPhysics(),
        // Zero on purpose: the keyed blocks below own the page's insets.
        padding: EdgeInsets.zero,
        children: [
          AttendanceContent(
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  key: crmSettingsHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: const AttendancePageHeader(
                    icon: Icons.settings_suggest_outlined,
                    title: 'CRM Settings',
                  ),
                ),
                Padding(
                  key: crmSettingsBodyKey,
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const AttendanceSectionLabel('Lead operations'),
                      const SizedBox(height: AppSpacing.sm),
                      AttendanceResponsiveRow(
                        children: [
                          _tile(
                            context,
                            visualId: 'crm-custom-fields',
                            title: 'Custom fields',
                            subtitle: 'Lead fields and data capture',
                            route: '/app/settings/custom-fields',
                          ),
                          _tile(
                            context,
                            visualId: 'crm-automations',
                            title: 'Automations',
                            subtitle: 'Assignment and follow-up rules',
                            route: '/app/settings/automations',
                          ),
                          _tile(
                            context,
                            visualId: 'import-leads',
                            title: 'Lead import',
                            subtitle: 'Import and map lead records',
                            route: '/app/import',
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      const AttendanceSectionLabel(
                        'Communication & data quality',
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      AttendanceResponsiveRow(
                        children: [
                          _tile(
                            context,
                            visualId: 'crm-bounced-emails',
                            title: 'Bounced emails',
                            subtitle: 'Suppressed addresses and recovery',
                            route: '/app/settings/email-suppression',
                          ),
                          _tile(
                            context,
                            visualId: 'crm-whatsapp-templates',
                            title: 'WhatsApp templates',
                            subtitle: 'Approved message templates',
                            route: '/app/settings/whatsapp-templates',
                          ),
                          _tile(
                            context,
                            visualId: 'import-history',
                            title: 'Import history',
                            subtitle: 'Past jobs, rows, and failures',
                            route: '/app/imports',
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      const AttendanceSectionLabel('AI assistants'),
                      const SizedBox(height: AppSpacing.sm),
                      AttendanceResponsiveRow(
                        children: [
                          _tile(
                            context,
                            visualId: 'crm-ai-agents',
                            title: 'AI agents',
                            subtitle: 'Chatbots with your own LLM key',
                            route: '/app/settings/ai-agents',
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      const AttendanceSectionLabel('Controls & audit'),
                      const SizedBox(height: AppSpacing.sm),
                      AttendanceResponsiveRow(
                        children: [
                          _tile(
                            context,
                            visualId: 'crm-audit-log',
                            title: 'Audit log',
                            subtitle: 'CRM changes and actor history',
                            route: '/app/settings/audit-log?source=crm',
                          ),
                          _tile(
                            context,
                            visualId: 'crm-recording-disclosure',
                            title: 'Recording disclosure',
                            subtitle: 'Call-recording notice policy',
                            route: '/app/settings?focus=recording-disclosure',
                          ),
                          _tile(
                            context,
                            visualId: 'crm-device-sync',
                            title: 'Device call sync',
                            subtitle: 'Office SIM and sync diagnostics',
                            route: '/app/settings?focus=device-sync',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context, {
    required String visualId,
    required String title,
    required String subtitle,
    required String route,
  }) {
    final visual = AppNavVisuals.all[visualId]!;
    final uri = Uri.parse(route);
    final sourcedRoute = uri
        .replace(
          queryParameters: {
            ...uri.queryParameters,
            'source': uri.queryParameters['source'] ?? 'crm-settings',
          },
        )
        .toString();
    return AttendanceActionCard(
      icon: visual.icon,
      visualId: visualId,
      title: title,
      subtitle: subtitle,
      accent: visual.hue,
      onTap: () => context.push(sourcedRoute),
    );
  }
}
