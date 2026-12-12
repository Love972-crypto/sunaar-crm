import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/pages/app/customer_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Day 75 — the WhatsApp 24h service-window chip on the customer-detail header. Open → a live
// "Free reply window: …" countdown; closed → "Window closed — template only".

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeApi extends CustomerApi {
  _FakeApi(this._d) : super(_DummyClient());
  final CustomerDetail _d;
  @override
  Future<CustomerDetail> getDetail(String id) async => _d;
  @override
  Future<List<CustomFieldDef>> fetchFieldDefs() async => const [];
}

CustomerDetail _detail(WhatsappWindow w) => CustomerDetail(
  customer: const Customer(id: 'c1', name: 'Ravi Sharma'),
  tasks: const [],
  history: const [],
  whatsappWindow: w,
);

Widget _wrap(CustomerDetail d) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<CustomerApi>.value(value: _FakeApi(d)),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: const CustomerDetailPage(id: 'c1'),
    ),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('open window → live countdown chip', (t) async {
    _size(t, 900, 1400);
    await t.pumpWidget(
      _wrap(
        _detail(
          WhatsappWindow(
            open: true,
            expiresAt: DateTime.now().add(
              const Duration(hours: 23, minutes: 45),
            ),
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('Free reply window:'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(
      const SizedBox(),
    ); // dispose the page → cancel the countdown Timer
  });

  testWidgets('closed window → template-only chip', (t) async {
    _size(t, 900, 1400);
    await t.pumpWidget(_wrap(_detail(const WhatsappWindow(open: false))));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('Window closed'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
