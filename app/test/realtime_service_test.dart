import 'package:anvatrix_crm/core/auto_refresh.dart';
import 'package:anvatrix_crm/services/realtime_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RealtimeService.parseResource', () {
    test('extracts the resource name from an SSE data payload', () {
      expect(RealtimeService.parseResource('{"resource":"calls"}'), 'calls');
      expect(
        RealtimeService.parseResource('{"resource":"customers"}'),
        'customers',
      );
      expect(
        RealtimeService.parseResource('{ "resource" : "calls" }'),
        'calls',
      );
      expect(
        RealtimeService.parseResource('{"resource":"movement_points"}'),
        'movement_points',
      );
      expect(
        RealtimeService.parseResource('{"resource":"movement_live"}'),
        'movement_live',
      );
    });

    test('returns null for malformed / unrelated payloads', () {
      expect(RealtimeService.parseResource('ping'), isNull);
      expect(RealtimeService.parseResource('{}'), isNull);
      expect(RealtimeService.parseResource(''), isNull);
    });
  });

  testWidgets('AutoRefreshMixin refetches only on its own resource push', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _ProbePage()));
    final state = tester.state<_ProbePageState>(find.byType(_ProbePage));
    expect(state.refreshCount, 0);

    // A push for the page's resource → exactly one silent refresh.
    RealtimeService.instance.debugEmit('customers');
    await tester.pump();
    expect(state.refreshCount, 1);

    // A push for a DIFFERENT resource → ignored.
    RealtimeService.instance.debugEmit('calls');
    await tester.pump();
    expect(state.refreshCount, 1);

    // Another matching push → refetches again.
    RealtimeService.instance.debugEmit('customers');
    await tester.pump();
    expect(state.refreshCount, 2);
  });
}

class _ProbePage extends StatefulWidget {
  const _ProbePage();
  @override
  State<_ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<_ProbePage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  int refreshCount = 0;

  @override
  String? get realtimeResource => 'customers';

  @override
  void initState() {
    super.initState();
    startAutoRefresh();
  }

  @override
  void dispose() {
    stopAutoRefresh();
    super.dispose();
  }

  @override
  Future<void> onAutoRefresh() async {
    refreshCount++;
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
