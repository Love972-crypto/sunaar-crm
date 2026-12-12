import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/whatsapp_template.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/upload_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/whatsapp_template_fill_sheet.dart';

// Send-time fill sheet (22-Aug-2026): named variables pre-filled from the contact, the location
// pin, and dynamic-link / copy-code button inputs gate Send until complete and return one input.

const _named = WhatsAppTemplate(
  id: 't1',
  name: 'visit_us',
  language: 'en',
  category: 'UTILITY',
  body: 'Hi {{first_name}}, your order {{order_id}} is ready.',
  status: WaTemplateStatus.approved,
  headerType: 'LOCATION',
  parameterFormat: 'NAMED',
  buttons: [
    WaTemplateButton(
      type: WaButtonType.url,
      text: 'Track',
      url: 'https://shop.in/t/{{1}}',
    ),
  ],
  variableMap: {'first_name': 'first_name', 'order_id': '__manual__'},
);

const _plainPositional = WhatsAppTemplate(
  id: 't2',
  name: 'order_var',
  language: 'en',
  category: 'UTILITY',
  body: 'Hi {{1}}, your order is ready.',
  status: WaTemplateStatus.approved,
);

Widget _host(Widget Function(BuildContext) builder) {
  final state = AppState();
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<UploadApi>(create: (_) => UploadApi(ApiClient(state))),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: Builder(builder: builder)),
    ),
  );
}

void main() {
  testWidgets('model: variables, header kind, button inputs and fill helpers', (
    t,
  ) async {
    expect(_named.bodyVariables, ['first_name', 'order_id']);
    expect(_named.isNamed, isTrue);
    expect(_named.hasLocationHeader, isTrue);
    expect(_named.buttonInputs.single.isUrl, isTrue);
    expect(_named.needsSendInput, isTrue);
    expect(waTemplateVariables('Hi {{2}} and {{1}} and {{1}}'), ['1', '2']);
    expect(
      waFillTemplate(_named.body, {'first_name': 'Ravi'}),
      'Hi Ravi, your order {{order_id}} is ready.',
    );
    expect(_plainPositional.isNamed, isFalse);
    expect(_plainPositional.needsSendInput, isTrue);
    const input = WaTemplateSendInput(bodyValues: {'1': 'Sam'});
    expect(input.positionalParams(_plainPositional), ['Sam']);
    expect(input.namedParams(_plainPositional), isNull);
  });

  testWidgets(
    'named + location + dynamic link: Send waits for every input, then returns them',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      WaTemplateSendInput? result;
      await tester.pumpWidget(
        _host(
          (context) => TextButton(
            onPressed: () async {
              result = await showWhatsAppTemplateFillSheet(
                context,
                template: _named,
                prefill: const {'first_name': 'Ravi'},
              );
            },
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Send “visit_us”'), findsOneWidget);
      // Pre-filled from the contact, marked as auto-filled.
      final first = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey('template-fill-first_name')),
          matching: find.byType(TextField),
        ),
      );
      expect(first.controller!.text, 'Ravi');
      expect(find.byTooltip('Auto-filled from contact'), findsOneWidget);

      // Incomplete → Send flags the missing fields and stays open.
      await tester.tap(find.byKey(const ValueKey('template-fill-send')));
      await tester.pump();
      expect(find.text('Required'), findsWidgets);
      expect(find.text('Send “visit_us”'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('template-fill-order_id')),
        'ORD-7',
      );
      // A pasted "lat, lng" pair fills both coordinate fields.
      await tester.enterText(
        find.byKey(const ValueKey('template-fill-lat')),
        '26.9124, 75.7873',
      );
      await tester.enterText(
        find.byKey(const ValueKey('template-fill-loc-name')),
        'Anvatrix HQ',
      );
      await tester.enterText(
        find.byKey(const ValueKey('template-fill-loc-address')),
        'MI Road, Jaipur',
      );
      await tester.enterText(
        find.byKey(const ValueKey('template-fill-button-0')),
        'ORD-7',
      );
      await tester.pump();
      // Preview substitutes the filled values.
      expect(find.textContaining('ORD-7'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('template-fill-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(result, isNotNull);
      expect(result!.namedParams(_named), {
        'first_name': 'Ravi',
        'order_id': 'ORD-7',
      });
      expect(result!.location!.latitude, closeTo(26.9124, 1e-6));
      expect(result!.location!.longitude, closeTo(75.7873, 1e-6));
      expect(result!.location!.name, 'Anvatrix HQ');
      expect(result!.location!.address, 'MI Road, Jaipur');
      expect(result!.buttonParams(_named), ['ORD-7']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact width stays overflow-safe', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      _host(
        (context) => TextButton(
          onPressed: () =>
              showWhatsAppTemplateFillSheet(context, template: _named),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Location pin'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('template-fill-my-location')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
