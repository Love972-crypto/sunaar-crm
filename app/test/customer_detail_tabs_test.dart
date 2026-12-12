import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/stage_event.dart';
import 'package:anvatrix_crm/pages/app/customer_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// Day 94 — the detail page gains a 4th "Calls" tab. The sheet is FULL-width on a phone (not
// 480px), so verify the 4-tab bar renders without a RenderFlex overflow at a narrow width AND
// a large OS font scale (the worst case the review flagged). isScrollable absorbs the width.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi() : super(_DummyClient());
  @override
  Future<CustomerDetail> getDetail(String id) async => CustomerDetail(
    customer: Customer(
      id: 'c1',
      name: 'Anita Sharma',
      phone: '+919876543210',
      lifecycleStage: 'opportunity',
      score: 70,
      temperature: 'warm',
    ),
    tasks: const [],
    history: [StageEvent(changedAt: DateTime(2026, 1, 1))],
  );
}

void main() {
  testWidgets('4-tab bar renders without overflow at 360px + textScale 1.3', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });

    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: AppState()),
          Provider<CustomerApi>.value(value: _FakeCustomerApi()),
          Provider<CallLogApi>.value(value: CallLogApi(_DummyClient())),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: const CustomerDetailPage(id: 'c1', inSheet: true),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    // All four tab labels are present (isScrollable keeps them laid out, never clipped/overflowed).
    expect(find.text('Profile'), findsOneWidget);
    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Calls'), findsOneWidget);
    expect(
      t.takeException(),
      isNull,
      reason: 'no RenderFlex overflow from the 4th tab',
    );
    await t.pumpWidget(const SizedBox());
  });
}
