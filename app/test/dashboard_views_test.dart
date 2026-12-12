import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/sync_health_page.dart';
import 'package:anvatrix_crm/services/sync_health_api.dart';

// §7.7 Day 95 — the Recording (T2) and Storage (T3) reliability dashboard CONTENT, extracted as
// pure presentation widgets so every state is testable without the AppShell chrome. The key
// guarantees: a zero-denominator match rate renders "no recordable calls" (never 0%/NaN), and
// storage distinguishes not-enabled / no-recordings / has-data — never a blank screen.

Widget _wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(body: child),
);

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  group('RecordingStatsView (T2)', () {
    testWidgets('renders overall match rate, per-branch bars, pipeline', (
      t,
    ) async {
      _size(t, 900, 1600);
      final res = RecordingStatsResult(
        windowDays: 30,
        scope: 'tenant',
        eligible: 100,
        matched: 40,
        branches: const [
          RecordingStatsBranch(branchName: 'North', eligible: 60, matched: 30),
          RecordingStatsBranch(branchName: 'South', eligible: 40, matched: 10),
        ],
        pipeline: const RecordingPipeline(
          active: 40,
          pending: 2,
          failed: 1,
          deleted: 0,
        ),
      );
      await t.pumpWidget(_wrap(RecordingStatsView(result: res)));
      await t.pump();

      expect(find.text('Match rate: 40%'), findsOneWidget);
      expect(find.text('North'), findsOneWidget);
      expect(find.text('South'), findsOneWidget);
      expect(
        find.text('Failed 1'),
        findsOneWidget,
      ); // pipeline health surfaced separately
      expect(t.takeException(), isNull);
    });

    testWidgets('zero eligible → "No recordable calls yet", never 0% or NaN', (
      t,
    ) async {
      _size(t, 900, 1600);
      const res = RecordingStatsResult(
        windowDays: 30,
        scope: 'tenant',
        eligible: 0,
        matched: 0,
        branches: [],
        pipeline: RecordingPipeline.empty,
      );
      await t.pumpWidget(_wrap(const RecordingStatsView(result: res)));
      await t.pump();

      expect(find.text('No recordable calls yet'), findsOneWidget);
      expect(
        find.textContaining('0%'),
        findsNothing,
        reason: 'a 0/0 must not read as 0%',
      );
      expect(find.textContaining('NaN'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'single branch → no "By branch" section (no redundant one-bar list)',
      (t) async {
        _size(t, 900, 1600);
        const res = RecordingStatsResult(
          windowDays: 30,
          scope: 'tenant',
          eligible: 10,
          matched: 4,
          branches: [
            RecordingStatsBranch(branchName: 'Only', eligible: 10, matched: 4),
          ],
          pipeline: RecordingPipeline.empty,
        );
        await t.pumpWidget(_wrap(const RecordingStatsView(result: res)));
        await t.pump();

        expect(find.text('Match rate: 40%'), findsOneWidget);
        expect(find.text('By branch'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  });

  group('StorageSummaryView (T3)', () {
    testWidgets('R2 not configured → enable-storage empty state', (t) async {
      _size(t, 900, 1600);
      await t.pumpWidget(
        _wrap(
          const StorageSummaryView(
            summary: StorageSummary(
              r2Configured: false,
              recordingCount: 0,
              totalBytes: 0,
              unsizedCount: 0,
            ),
          ),
        ),
      );
      await t.pump();

      expect(find.text('Recording storage isn’t enabled'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'configured but empty → "No recordings stored yet" (not "0 MB")',
      (t) async {
        _size(t, 900, 1600);
        await t.pumpWidget(
          _wrap(
            const StorageSummaryView(
              summary: StorageSummary(
                r2Configured: true,
                recordingCount: 0,
                totalBytes: 0,
                unsizedCount: 0,
              ),
            ),
          ),
        );
        await t.pump();

        expect(find.text('No recordings stored yet'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'formats bytes + count, shows approximate note when sizes are missing',
      (t) async {
        _size(t, 900, 1600);
        await t.pumpWidget(
          _wrap(
            const StorageSummaryView(
              summary: StorageSummary(
                r2Configured: true,
                recordingCount: 4820,
                totalBytes: 1288490188, // ~1.2 GB
                unsizedCount: 3,
              ),
            ),
          ),
        );
        await t.pump();

        expect(find.textContaining('GB'), findsOneWidget);
        expect(find.textContaining('across 4820 recordings'), findsOneWidget);
        expect(find.textContaining('Approximate'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  });
}
