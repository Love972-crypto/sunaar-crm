import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/anv_form_card.dart';
import 'package:anvatrix_crm/widgets/anv_searchable_select.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/phone_format.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/pages/app/lead_form_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/app_text_field_finders.dart';

/// Captures the args passed to create()/update() so a test can assert the exact
/// request body the form builds (e.g. dob as 'YYYY-MM-DD').
class _CapturingCustomerApi extends CustomerApi {
  _CapturingCustomerApi(super.client);

  Map<String, Object?>? lastCreate;
  Map<String, Object?>? lastUpdate;

  @override
  Future<CreateResult> create({
    required String name,
    String? phone,
    String? email,
    String? city,
    String stage = 'lead',
    String? temperature,
    String? source,
    String? notes,
    String? gender,
    DateTime? dob,
    DateTime? doa,
    String? maritalStatus,
    Map<String, dynamic>? customFields,
    String? idempotencyKey,
    String? assignedAgentId,
  }) async {
    lastCreate = {
      'assigned_agent_id': assignedAgentId,
      'name': name,
      'gender': gender,
      'dob': dob == null ? null : ymdString(dob),
      'doa': doa == null ? null : ymdString(doa),
      'marital': maritalStatus,
      'custom_fields': customFields,
    };
    return CreateResult(
      customer: Customer(id: 'new', name: name, lifecycleStage: stage),
      deduped: false,
    );
  }

  @override
  Future<Customer> update(
    String id, {
    required Customer original,
    required String name,
    String? phone,
    String? email,
    String? city,
    required String stage,
    String? temperature,
    String? notes,
    String? gender,
    DateTime? dob,
    DateTime? doa,
    String? maritalStatus,
    Map<String, dynamic>? customFields,
  }) async {
    lastUpdate = {
      'name': name,
      'gender': gender,
      'dob': dob == null ? null : ymdString(dob),
      'doa': doa == null ? null : ymdString(doa),
      'marital': maritalStatus,
      'custom_fields': customFields,
    };
    return Customer(id: id, name: name, lifecycleStage: stage);
  }

  // Industry custom-field schema the form fetches on open (default: none → section hidden).
  List<CustomFieldDef> fieldDefs = const [];
  @override
  Future<List<CustomFieldDef>> fetchFieldDefs() async => fieldDefs;
}

void main() {
  group('phonePreview', () {
    test('valid bare 10-digit mobile assumes +91 and groups it', () {
      expect(phonePreview('9358402382'), '+91 93584 02382');
    });
    test('Indian STD 0 + 10-digit (11 total) is stripped to +91 mobile', () {
      expect(phonePreview('09358402382'), '+91 93584 02382');
    });
    test('explicit + intl number is kept', () {
      expect(phonePreview('+1 415 555 2671'), '+14155552671');
    });
    test('00 international prefix becomes +', () {
      expect(phonePreview('0044 7911 123456'), '+447911123456');
    });
    test('empty / too short returns null', () {
      expect(phonePreview(''), isNull);
      expect(phonePreview('  '), isNull);
      expect(phonePreview('12'), isNull);
    });
    // Honesty guards — these must NOT show a confident "saved as" preview.
    test('10-digit not starting 6-9 (invalid mobile) → null', () {
      expect(phonePreview('5555555555'), isNull);
    });
    test('toll-free 1800… → null (backend rejects TOLL_FREE)', () {
      expect(phonePreview('1800123456'), isNull);
    });
    test('bare 10-digit starting with 0 → null', () {
      expect(phonePreview('0224123456'), isNull);
    });
    test('partial / incomplete 9-digit → null', () {
      expect(phonePreview('987654321'), isNull);
    });
    test('+91 with valid mobile groups correctly', () {
      expect(phonePreview('+91 93584 02382'), '+91 93584 02382');
    });
  });

  Widget wrap(Widget child, AppState appState, {CustomerApi? api}) {
    final notifApi = NotificationApi(ApiClient(appState));
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        // Default to the capturing mock so the form's on-open fetchFieldDefs() never
        // makes a real network call (a pending dio timer fails the widget test).
        Provider<CustomerApi>.value(
          value: api ?? _CapturingCustomerApi(ApiClient(appState)),
        ),
        ChangeNotifierProvider<LoadingController>(
          create: (_) => LoadingController(),
        ),
        Provider<NotificationApi>.value(value: notifApi),
        ChangeNotifierProvider<NotificationsController>(
          create: (_) => NotificationsController(notifApi, appState),
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
      ],
      child: MaterialApp(theme: buildAppTheme(), home: child),
    );
  }

  // Canonical overflow-hunting idiom: dpr=1.0 so logical == physical (the default
  // test dpr is 3.0, which would shrink the logical size and silently change layout).
  void useSize(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  testWidgets('create mode renders the frame\'s three cards, in its order', (
    tester,
  ) async {
    useSize(tester, const Size(1100, 1000));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();

    // 529:2856 — Basic info, then CRM, then Personal. The code used to build
    // them Basic info / Personal / CRM.
    final Rect basic = tester.getRect(find.text('Basic info'));
    final Rect crm = tester.getRect(find.text('CRM'));
    final Rect personal = tester.getRect(find.text('Personal'));
    expect(crm.top, greaterThan(basic.top));
    expect(personal.top, greaterThan(crm.top));

    // Undrawn but kept: Notes is REQUIRED, so a form without it could never be
    // submitted (`D-386`).
    expect(find.text('Notes'), findsWidgets);

    // 529:2884 — the frame calls the create action "Save lead", and adds a
    // Cancel the form never had.
    expect(find.widgetWithText(FilledButton, 'Save lead'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    expect(find.byType(AnvFormActionBar), findsOneWidget);

    // Source is create-only.
    expect(find.text('Source'), findsOneWidget);

    // The frame's helper sentences are its own copy; the form had none.
    expect(find.text('As it should appear on the record.'), findsOneWidget);
    expect(
      find.text('Used for calls, WhatsApp and duplicate checks.'),
      findsOneWidget,
    );
    expect(
      find.text('Moving a stage is recorded in the audit log.'),
      findsOneWidget,
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('the page title is drawn exactly ONCE in every band', (
    tester,
  ) async {
    // 532:2993 / 600:20861 put the title in the BODY above mobile; 4076:10159
    // puts it in the Top bar at 390, where the body title is hidden. Neither
    // band draws it twice — and AppShell renders a title of its own, so this
    // fails the moment both are asked for.
    useSize(tester, const Size(1100, 1000));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();
    expect(find.text('New lead'), findsOneWidget);

    useSize(tester, const Size(390, 900));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();
    expect(find.text('New lead'), findsOneWidget);
  });

  testWidgets('Basic info puts its four fields in TWO columns above 600', (
    tester,
  ) async {
    useSize(tester, const Size(1100, 1000));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();

    // 600:20866 — Full name / Phone left, Email / City right.
    final Rect name = tester.getRect(findAppTextField('Full name *'));
    final Rect phone = tester.getRect(findAppTextField('Phone *'));
    final Rect email = tester.getRect(findAppTextField('Email'));
    expect(phone.left, name.left);
    expect(phone.top, greaterThan(name.top));
    expect(email.left, greaterThan(name.right));
  });

  testWidgets('below 600 the fields become ONE column', (tester) async {
    useSize(tester, const Size(390, 1000));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();

    // 4076:10156 kept two 101px columns and its helpers overflowed by up to
    // 169px; `D-385` repaired the frame and one column is what both now draw.
    final Rect name = tester.getRect(findAppTextField('Full name *'));
    final Rect email = tester.getRect(findAppTextField('Email'));
    expect(email.left, name.left);
    expect(email.top, greaterThan(name.top));
  });

  testWidgets(
    'industry custom fields render in an "Industry details" section',
    (tester) async {
      final api = _CapturingCustomerApi(ApiClient(AppState()))
        ..fieldDefs = const [
          CustomFieldDef(
            key: 'budget_min',
            label: 'Budget Min',
            type: CustomFieldType.currencyInr,
          ),
          CustomFieldDef(
            key: 'configuration',
            label: 'Configuration',
            type: CustomFieldType.enumChoice,
            options: ['1BHK', '2BHK'],
          ),
          CustomFieldDef(
            key: 'loan_required',
            label: 'Loan Required',
            type: CustomFieldType.boolean,
          ),
        ];
      await tester.pumpWidget(wrap(const LeadFormPage(), AppState(), api: api));
      await tester.pump(); // let _loadFieldDefs() resolve
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Industry details'), findsOneWidget);
      expect(find.text('Budget Min'), findsOneWidget);
      expect(find.text('Configuration'), findsOneWidget);
      expect(find.text('Loan Required'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'edit mode displays prefilled industry values (no blank-fields race)',
    (tester) async {
      final lead = Customer(
        id: 'c1',
        name: 'Rohan',
        lifecycleStage: 'lead',
        customFields: const {
          'budget_min': 5000000,
          'configuration': '2BHK',
          'loan_required': true,
        },
      );
      final api = _CapturingCustomerApi(ApiClient(AppState()))
        ..fieldDefs = const [
          CustomFieldDef(
            key: 'budget_min',
            label: 'Budget Min',
            type: CustomFieldType.currencyInr,
          ),
          CustomFieldDef(
            key: 'configuration',
            label: 'Configuration',
            type: CustomFieldType.enumChoice,
            options: ['1BHK', '2BHK'],
          ),
          CustomFieldDef(
            key: 'loan_required',
            label: 'Loan Required',
            type: CustomFieldType.boolean,
          ),
        ];
      await tester.pumpWidget(
        wrap(LeadFormPage(initial: lead), AppState(), api: api),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Industry details'), findsOneWidget);
      expect(
        find.text('2BHK'),
        findsOneWidget,
      ); // enum value prefilled (not blank)
      expect(find.text('5000000'), findsOneWidget); // currency value prefilled
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('edit mode prefills + shows "Save changes" + hides Source', (
    tester,
  ) async {
    useSize(tester, const Size(800, 900));

    const lead = Customer(
      id: 'c1',
      name: 'Anu Bawa',
      phone: '+919358402382',
      email: 'anu@example.com',
      city: 'Bengaluru',
      lifecycleStage: 'opportunity',
      temperature: 'hot',
      notes: 'VIP',
    );

    await tester.pumpWidget(
      wrap(const LeadFormPage(initial: lead), AppState()),
    );
    await tester.pump();

    expect(find.text('Edit lead'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Save changes'), findsOneWidget);
    expect(find.text('Anu Bawa'), findsOneWidget); // prefilled name
    expect(find.text('Source'), findsNothing); // source hidden on edit
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'renders without overflow at narrow sheet (432) AND wide (1280)',
    (tester) async {
      for (final w in [432.0, 1280.0]) {
        useSize(tester, Size(w, 900));
        await tester.pumpWidget(
          wrap(const LeadFormPage(inSheet: true), AppState()),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'overflow at width $w');
        expect(find.text('Basic info'), findsOneWidget);
        expect(find.text('Personal'), findsOneWidget);
      }
    },
  );

  testWidgets('name field strips digits/symbols (inputFormatter)', (
    tester,
  ) async {
    useSize(tester, const Size(800, 900));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();

    await tester.enterText(findAppTextField('Full name *'), 'Rohan9!');
    await tester.pump();
    // The formatter dropped the digit and the symbol live.
    expect(find.text('Rohan'), findsOneWidget);
    expect(find.text('Rohan9!'), findsNothing);
  });

  testWidgets('phone field strips letters (inputFormatter)', (tester) async {
    useSize(tester, const Size(800, 900));
    await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
    await tester.pump();

    await tester.enterText(findAppTextField('Phone *'), 'abc123def');
    await tester.pump();
    expect(find.text('123'), findsOneWidget); // letters gone
  });

  testWidgets('valid international phone is accepted (not falsely rejected)', (
    tester,
  ) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));
    // Host behind a Navigator push so the success path can pop() instead of the
    // GoRouter fallback (a bare MaterialApp has no GoRouter).
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          ChangeNotifierProvider<LoadingController>(
            create: (_) => LoadingController(),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const LeadFormPage(),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(findAppTextField('Full name *'), 'Anita NRI');
    await tester.enterText(findAppTextField('Phone *'), '+1 415 555 2671');
    // City + Notes are now mandatory — fill them so the form can submit.
    await tester.enterText(findAppTextField('City *'), 'Dubai');
    await tester.enterText(findAppTextField('Notes *'), 'Overseas client');
    await tester.pump();

    final createBtn = find.widgetWithText(FilledButton, 'Save lead');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // The form must SUBMIT (no validator block) — the international number is one
    // phonePreview greenlights, so the validator must accept it too.
    expect(
      api.lastCreate,
      isNotNull,
      reason: 'international phone wrongly rejected by the validator',
    );
    expect(api.lastCreate!['name'], 'Anita NRI');
  });

  testWidgets(
    'name accepts accented letters and rejects punctuation-only garbage',
    (tester) async {
      useSize(tester, const Size(800, 900));
      await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
      await tester.pump();

      final nameField = findAppTextField('Full name *');
      // Accented name survives the formatter intact (José → José, not "Jos").
      await tester.enterText(nameField, 'José');
      await tester.pump();
      expect(find.text('José'), findsOneWidget);

      // Punctuation-after-one-letter garbage is typeable but the validator blocks it.
      await tester.enterText(nameField, 'A.....');
      await tester.pump();
      final createBtn = find.widgetWithText(FilledButton, 'Save lead');
      await tester.ensureVisible(createBtn);
      await tester.pumpAndSettle();
      await tester.tap(createBtn);
      await tester.pump();
      expect(find.text('Enter a valid name'), findsOneWidget);
    },
  );

  testWidgets(
    'selecting Married reveals the Anniversary field; clearing hides it',
    (tester) async {
      useSize(tester, const Size(800, 900));
      await tester.pumpWidget(wrap(const LeadFormPage(), AppState()));
      await tester.pump();

      expect(find.text('Anniversary'), findsNothing);

      // Open the Marital status dropdown and pick Married. The adopted Select
      // puts its label OUTSIDE the control (`34:61`), so the trigger is what
      // opens the panel — tapping the label does nothing.
      Finder maritalTrigger() => find.descendant(
        of: find.ancestor(
          of: find.text('Marital status'),
          matching: find.byType(AnvSearchableSelect<String>),
        ),
        matching: find.byType(AnvFieldTrigger),
      );

      await tester.ensureVisible(maritalTrigger());
      await tester.pumpAndSettle();
      await tester.tap(maritalTrigger());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Married').last);
      await tester.pumpAndSettle();
      expect(find.text('Anniversary'), findsOneWidget);

      // Switch to Single → it collapses away.
      await tester.ensureVisible(maritalTrigger());
      await tester.pumpAndSettle();
      await tester.tap(maritalTrigger());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Single').last);
      await tester.pumpAndSettle();
      expect(find.text('Anniversary'), findsNothing);
    },
  );

  testWidgets('edit-mode prefill of a married customer shows the anniversary', (
    tester,
  ) async {
    useSize(tester, const Size(800, 900));

    final lead = Customer(
      id: 'c2',
      name: 'Meera Iyer',
      lifecycleStage: 'customer',
      maritalStatus: 'married',
      doa: DateTime(2015, 6, 12),
    );

    await tester.pumpWidget(wrap(LeadFormPage(initial: lead), AppState()));
    await tester.pump();

    expect(find.text('Anniversary'), findsOneWidget);
    expect(find.text('12-Jun-2015'), findsOneWidget);
  });

  testWidgets('submit (edit) sends dob/doa as YYYY-MM-DD strings', (
    tester,
  ) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));

    final lead = Customer(
      id: 'c3',
      name: 'Karan Mehta',
      // phone / city / notes are now mandatory — present so the edit can Save.
      phone: '+919358402382',
      city: 'Pune',
      notes: 'Met at expo',
      lifecycleStage: 'lead',
      maritalStatus: 'married',
      gender: 'male',
      dob: DateTime(1990, 4, 7),
      doa: DateTime(2018, 11, 23),
    );

    // Host the form behind a Navigator push so its success path can pop(true)
    // (the form falls back to context.go only when there's no back-stack, and a
    // bare MaterialApp has no GoRouter → that fallback would throw in a test).
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          ChangeNotifierProvider<LoadingController>(
            create: (_) => LoadingController(),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LeadFormPage(initial: lead),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // The submit button is below the fold in a scroll view — bring it on-screen
    // before tapping (an off-screen widget can't be tapped).
    final saveBtn = find.widgetWithText(FilledButton, 'Save changes');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(api.lastUpdate, isNotNull);
    expect(api.lastUpdate!['dob'], '1990-04-07');
    expect(api.lastUpdate!['doa'], '2018-11-23');
    expect(api.lastUpdate!['gender'], 'male');
    expect(api.lastUpdate!['marital'], 'married');
    // The strings match the backend's date-only ISO_DATE regex.
    expect(
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch('${api.lastUpdate!['dob']}'),
      isTrue,
    );
  });

  testWidgets('editing a legacy landline lead (phone unchanged) still saves', (
    tester,
  ) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));

    // A server-valid Indian FIXED_LINE the mobile-only validator would reject —
    // but it's unchanged on edit, so Save must NOT be blocked.
    final lead = Customer(
      id: 'c9',
      name: 'Heritage Hotels',
      phone: '+911122334455', // landline
      city: 'Delhi',
      notes: 'Front desk contact',
      lifecycleStage: 'opportunity',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          ChangeNotifierProvider<LoadingController>(
            create: (_) => LoadingController(),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LeadFormPage(initial: lead),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Change an UNRELATED field, leave the landline phone untouched.
    await tester.enterText(findAppTextField('City *'), 'New Delhi');
    await tester.pump();

    final saveBtn = find.widgetWithText(FilledButton, 'Save changes');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Save must succeed — the unchanged server-valid landline isn't re-rejected.
    expect(find.text('Enter a valid phone number'), findsNothing);
    expect(api.lastUpdate, isNotNull);
  });

  // ── mandatory-field guards (Name / Phone / City / Notes required) ──────────
  testWidgets('empty Phone blocks submit', (tester) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));
    await tester.pumpWidget(wrap(const LeadFormPage(), appState, api: api));
    await tester.pump();

    await tester.enterText(findAppTextField('Full name *'), 'Rohan Sharma');
    await tester.enterText(findAppTextField('City *'), 'Pune');
    await tester.enterText(findAppTextField('Notes *'), 'Met at expo');
    // Phone left empty.
    final createBtn = find.widgetWithText(FilledButton, 'Save lead');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pump();

    expect(find.text('Phone is required'), findsOneWidget);
    expect(api.lastCreate, isNull); // submit was blocked
  });

  testWidgets('empty City blocks submit', (tester) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));
    await tester.pumpWidget(wrap(const LeadFormPage(), appState, api: api));
    await tester.pump();

    await tester.enterText(findAppTextField('Full name *'), 'Rohan Sharma');
    await tester.enterText(findAppTextField('Phone *'), '9358402382');
    await tester.enterText(findAppTextField('Notes *'), 'Met at expo');
    // City left empty.
    final createBtn = find.widgetWithText(FilledButton, 'Save lead');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pump();

    expect(find.text('City is required'), findsOneWidget);
    expect(api.lastCreate, isNull);
  });

  testWidgets('empty / whitespace Notes blocks submit', (tester) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));
    await tester.pumpWidget(wrap(const LeadFormPage(), appState, api: api));
    await tester.pump();

    await tester.enterText(findAppTextField('Full name *'), 'Rohan Sharma');
    await tester.enterText(findAppTextField('Phone *'), '9358402382');
    await tester.enterText(findAppTextField('City *'), 'Pune');
    // Whitespace-only notes must be rejected (trim-based validator).
    await tester.enterText(findAppTextField('Notes *'), '   ');
    final createBtn = find.widgetWithText(FilledButton, 'Save lead');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pump();

    expect(find.text('Notes are required'), findsOneWidget);
    expect(api.lastCreate, isNull);
  });

  testWidgets('fully-valid form submits', (tester) async {
    useSize(tester, const Size(800, 900));
    final appState = AppState();
    final api = _CapturingCustomerApi(ApiClient(appState));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          ChangeNotifierProvider<LoadingController>(
            create: (_) => LoadingController(),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const LeadFormPage(),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(findAppTextField('Full name *'), 'Rohan Sharma');
    await tester.enterText(findAppTextField('Phone *'), '9358402382');
    await tester.enterText(findAppTextField('City *'), 'Pune');
    await tester.enterText(findAppTextField('Notes *'), 'Met at expo');
    await tester.pump();

    final createBtn = find.widgetWithText(FilledButton, 'Save lead');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(api.lastCreate, isNotNull);
    expect(api.lastCreate!['name'], 'Rohan Sharma');
  });
}
