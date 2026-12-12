import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/tenant_documents_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/tenant_documents_card.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeTenantDocumentsApi extends TenantDocumentsApi {
  _FakeTenantDocumentsApi() : super(_DummyClient());

  @override
  Future<List<TenantDocument>> list() async => const [];
}

Widget _host() => Provider<TenantDocumentsApi>.value(
  value: _FakeTenantDocumentsApi(),
  child: MaterialApp(
    theme: buildLightTheme(),
    home: const Scaffold(
      body: SingleChildScrollView(child: TenantDocumentsCard()),
    ),
  ),
);

void main() {
  for (final width in [320.0, 360.0]) {
    testWidgets(
      'legal document form keeps Upload above the keyboard at ${width.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 640);
        addTearDown(() {
          tester.view.resetViewInsets();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(_host());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.byTooltip('Add'));
        await tester.pumpAndSettle();
        expect(find.text('Add legal document'), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);

        await tester.tap(find.byType(EditableText).first);
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        tester.binding.handleMetricsChanged();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        expect(
          tester.getRect(find.text('Upload')).bottom,
          lessThanOrEqualTo(640 - 260),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
