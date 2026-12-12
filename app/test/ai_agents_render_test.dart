import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/ai_agent.dart';
import 'package:anvatrix_crm/pages/app/ai_agents_page.dart';
import 'package:anvatrix_crm/services/ai_agent_api.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// AI Agents (22-Aug-2026) render smoke: list cards with status / usage, the empty state, the
// editor sheet (provider select, key field, presets) and overflow safety across the breakpoints.
//
// Band coverage (D-401, 14-Sep-2026): the page body now reads the shared W4/W5 gutter contract
// (`context.workforceHeaderPadding` / `workforceBodyPadding`), banded by `anvBandFor` at 600 and
// 1024 — 28 / 24 across and down from 600 up, 16 / 16 below it, section gap 16 / 12.
//
// The pair that matters is 700 and 1000. The old body switched on `Responsive`, whose edge is 900,
// so a 700px window was handed a phone's inset and a 1000px window a desktop's — both wrong against
// the contract's 600 and 1024 edges. A test that only sampled 320 / 390 / 1280 would stay green
// through that bug.
//
// Reading the `Padding`'s `.padding` proves the getter was called, not that the page renders at
// that inset: an ancestor can add a second gutter no such assertion can see. `expectReachesRightEdge`
// closes that hole, and it is the right helper here because nothing above this page caps its width —
// AppShell's wide body only insets the LEFT edge by the collapsed rail, so the keyed blocks must
// still end exactly at the window's right edge on every band.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _catalogJson = {
  'providers': [
    {
      'id': 'openai',
      'label': 'OpenAI',
      'key_hint': 'sk-…',
      'custom': false,
      'embeddings': true,
      'presets': [
        {
          'tier': 'best',
          'model': 'gpt-5.6-sol',
          'price': {'input': 4, 'output': 20},
        },
        {
          'tier': 'balanced',
          'model': 'gpt-5.6-terra',
          'price': {'input': 2, 'output': 12},
        },
        {
          'tier': 'cheapest',
          'model': 'gpt-5.6-luna',
          'price': {'input': 0.2, 'output': 1.2},
        },
      ],
      'models': [
        {
          'id': 'gpt-5.6-sol',
          'name': 'gpt-5.6-sol',
          'price': {'input': 4, 'output': 20},
          'embedding': false,
        },
        {
          'id': 'gpt-5.6-luna',
          'name': 'gpt-5.6-luna',
          'price': {'input': 0.2, 'output': 1.2},
          'embedding': false,
        },
      ],
    },
    {
      'id': 'ollama',
      'label': 'Ollama (self-hosted)',
      'key_hint': 'optional',
      'custom': true,
      'embeddings': true,
      'presets': [],
      'models': [],
    },
  ],
  'tones': ['friendly', 'professional', 'concise', 'warm', 'playful'],
  'channels': ['whatsapp', 'facebook', 'instagram'],
  'usd_inr_rate': 88,
  'enabled': true,
  'encryption_ready': true,
};

const _agentJson = {
  'id': 'agent-1',
  'name': 'Sunaar assistant',
  'enabled': true,
  'provider': 'openai',
  'model': 'gpt-5.6-luna',
  'api_key_set': true,
  // Audit 26-Aug-2026 (P0-4): 'Live' now requires EVIDENCE - a successful Test connection for the
  // current key/endpoint/model. Without this the healthy fixture correctly reads 'Not verified'.
  'last_validated_at': '2026-08-26T09:00:00.000Z',
  'instructions': 'We sell gold jewellery.',
  'tone': 'friendly',
  'language': 'auto',
  'business_name': 'Sunaar',
  'channels': [
    {
      'id': 'c1',
      'channel': 'whatsapp',
      'account_external_id': null,
      'enabled': true,
    },
  ],
  'usage_month': {'replies': 12, 'tokens': 5400, 'cost_inr': 4.2},
  'created_at': '2026-08-22T10:00:00.000Z',
};

class _FakeAiAgentApi extends AiAgentApi {
  _FakeAiAgentApi(this._agents, {this.encryptionReady = true})
    : super(_DummyClient());
  final List<AiAgent> _agents;

  // Drives the "provider keys cannot be saved yet" banner at the top of the body.
  final bool encryptionReady;

  @override
  Future<List<AiAgent>> list() async => _agents;

  int knowledgeCalls = 0;

  @override
  Future<AiKnowledgePage> knowledgeList() async {
    knowledgeCalls += 1;
    return _knowledgePage;
  }

  static const _knowledgePage = AiKnowledgePage(
    documents: [
      AiKnowledgeDoc(
        id: 'doc-1',
        sourceType: 'faq',
        title: 'Delivery FAQ',
        status: 'ready',
        chunkCount: 3,
      ),
    ],
    storageReady: true,
    fileTypes: ['text/plain', 'application/pdf'],
  );

  @override
  Future<AiProviderCatalog> providers() async => AiProviderCatalog.fromJson(
    Map<String, dynamic>.from(_catalogJson)
      ..['encryption_ready'] = encryptionReady,
  );

  @override
  Future<List<AiActivityRow>> activity({
    String? channel,
    String? agentId,
  }) async => [
    AiActivityRow.fromJson(const {
      'id': 'job-1',
      'channel': 'whatsapp',
      'created_at': '2026-08-23T06:30:00.000Z',
      'agent_name': 'Sunaar assistant',
      'customer_name': 'Ravi Kumar',
      'customer_phone': '+919855022236',
      'customer_city': 'Delhi',
      'inbound_text': 'Price list bhejo, main Jaipur se hoon',
      'reply_text': 'Ji bilkul, bhej raha hoon.',
      'captured': {
        'city': 'Jaipur',
        'email': 'ravi@example.com',
        '_saved': ['city'],
      },
      'action': {
        'type': 'template',
        'name': 'price_list',
        'status': 'skipped',
        'reason': 'blocked: quiet_hours',
      },
      'reply_source': 'model',
      'cost_inr': 0.031,
    }),
  ];
}

Widget _wrap(
  List<AiAgent> agents, {
  ThemeMode themeMode = ThemeMode.light,
  bool encryptionReady = true,
}) => _wrapWith(
  _FakeAiAgentApi(agents, encryptionReady: encryptionReady),
  themeMode: themeMode,
);

Widget _wrapWith(AiAgentApi api, {ThemeMode themeMode = ThemeMode.light}) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AiAgentApi>.value(value: api),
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
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const AiAgentsPage(),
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
  final agent = AiAgent.fromJson(Map<String, dynamic>.from(_agentJson));

  // Audit 26-Aug-2026 (P0-4). isLive was `enabled && any enabled channel` - two switches, no
  // evidence - so an agent whose key was revoked or replaced still read Live while every customer
  // message failed. The backend clears last_validated_at on any key/endpoint change, so a null
  // value is the honest "never proved to work".
  testWidgets('an unverified agent reads Not verified, never Live', (t) async {
    _size(t, 1200, 900);
    final unverified = AiAgent.fromJson(
      Map<String, dynamic>.from(_agentJson)..remove('last_validated_at'),
    );
    expect(unverified.enabled, isTrue);
    expect(
      unverified.hasEnabledChannel,
      isTrue,
      reason: 'both switches are still on',
    );
    expect(unverified.isVerified, isFalse);
    expect(
      unverified.isLive,
      isFalse,
      reason: 'switched on is not the same as proven to work',
    );

    await t.pumpWidget(_wrap([unverified]));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    expect(find.text('Not verified'), findsOneWidget);
    expect(find.text('Live'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('list renders the agent card with status, model and usage', (
    t,
  ) async {
    _size(t, 1200, 900);
    await t.pumpWidget(_wrap([agent]));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    expect(find.text('AI Agents'), findsWidgets);
    expect(find.text('Sunaar assistant'), findsOneWidget);
    expect(find.text('Live'), findsOneWidget);
    expect(find.textContaining('gpt-5.6-luna'), findsWidgets);
    expect(find.textContaining('12 replies'), findsOneWidget);
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-agents-new')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('empty state invites the first agent', (t) async {
    _size(t, 390, 900);
    await t.pumpWidget(_wrap(const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('No AI agents yet'), findsOneWidget);
    expect(find.text('Create your first agent'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('editor opens with provider, key, presets and instructions', (
    t,
  ) async {
    _size(t, 1200, 900);
    await t.pumpWidget(_wrap([agent]));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    await t.tap(find.byKey(const ValueKey('ai-agents-new')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));

    expect(find.text('Create AI agent'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-agent-name')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-agent-provider')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-agent-api-key')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ai-agent-preset-cheapest')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('ai-agent-instructions')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-agent-save')), findsOneWidget);
    // The model field is a searchable dropdown from the first paint (catalogue), never free text.
    expect(find.byKey(const ValueKey('ai-agent-model-select')), findsOneWidget);
    // The free-answer switch is part of the editor (owner: 'client ka paisa bachao').
    await t.dragUntilVisible(
      find.byKey(const ValueKey('ai-agent-faq-direct')),
      find.byType(SingleChildScrollView).last,
      const Offset(0, -250),
    );
    expect(find.byKey(const ValueKey('ai-agent-faq-direct')), findsOneWidget);
    expect(find.text('Answer FAQs without the model'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-agent-model-text')), findsNothing);

    // A preset pick fills the model id.
    await t.ensureVisible(
      find.byKey(const ValueKey('ai-agent-preset-cheapest')),
    );
    await t.tap(find.byKey(const ValueKey('ai-agent-preset-cheapest')));
    await t.pump();
    expect(find.textContaining('gpt-5.6-luna'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('list stays overflow-safe at required widths in ${mode.name}', (
      t,
    ) async {
      for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
        t.view.physicalSize = Size(width, 900);
        t.view.devicePixelRatio = 1;
        await t.pumpWidget(_wrap([agent], themeMode: mode));
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        expect(find.text('Sunaar assistant'), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-agents-kpis')), findsOneWidget);
        expect(find.text('Live agents'), findsOneWidget);
        expect(t.takeException(), isNull, reason: 'width $width, ${mode.name}');
      }
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
  }

  testWidgets('knowledge panel lists sources and opens the text sheet', (
    t,
  ) async {
    final agent = AiAgent.fromJson(Map<String, dynamic>.from(_agentJson));
    await t.pumpWidget(_wrap([agent]));
    await t.pumpAndSettle();
    await t.dragUntilVisible(
      find.byKey(const ValueKey('ai-knowledge-panel')),
      find.byType(ListView).first,
      const Offset(0, -300),
    );
    await t.pumpAndSettle();
    expect(find.text('Knowledge base'), findsOneWidget);
    expect(find.text('Delivery FAQ'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ai-knowledge-doc-doc-1')),
      findsOneWidget,
    );
    await t.ensureVisible(find.byKey(const ValueKey('ai-knowledge-add-text')));
    await t.tap(find.byKey(const ValueKey('ai-knowledge-add-text')));
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai-knowledge-text-title')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('ai-knowledge-text-save')),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('knowledge test sheet opens from the panel when sources exist', (
    t,
  ) async {
    final agent = AiAgent.fromJson(Map<String, dynamic>.from(_agentJson));
    _size(t, 1200, 900);
    await t.pumpWidget(_wrap([agent]));
    await t.pumpAndSettle();
    await t.dragUntilVisible(
      find.byKey(const ValueKey('ai-knowledge-panel')),
      find.byType(ListView).first,
      const Offset(0, -300),
    );
    await t.pumpAndSettle();
    // The action strip scrolls sideways — bring the last action into view before tapping.
    await t.ensureVisible(find.byKey(const ValueKey('ai-knowledge-test')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ai-knowledge-test')));
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai-knowledge-test-query')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('ai-knowledge-test-run')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('keeps the knowledge panel alive across the 1024 switch', (
    t,
  ) async {
    final agent = AiAgent.fromJson(Map<String, dynamic>.from(_agentJson));
    final api = _FakeAiAgentApi([agent]);
    t.view.physicalSize = const Size(1000, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(_wrapWith(api));
    await t.pumpAndSettle();
    expect(api.knowledgeCalls, 1);
    // Grow past the desktop breakpoint: the SAME tree re-lays out as two columns.
    t.view.physicalSize = const Size(1300, 900);
    await t.pump();
    await t.pumpAndSettle();
    expect(find.text('Delivery FAQ'), findsOneWidget);
    expect(
      api.knowledgeCalls,
      1,
      reason: 'panel State survived the Row/Column switch',
    );
    expect(t.takeException(), isNull);
  });

  // ── structured output (23-Aug-2026) ───────────────────────────────────────────────────────────
  testWidgets('editor collects details and keeps Advanced behind its toggle', (
    t,
  ) async {
    _size(t, 1200, 900);
    await t.pumpWidget(_wrap([agent]));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(find.byKey(const ValueKey('ai-agents-new')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));

    final scroller = find.byType(SingleChildScrollView).last;
    await t.dragUntilVisible(
      find.byKey(const ValueKey('ai-agent-capture-city')),
      scroller,
      const Offset(0, -120),
    );
    await t.pump();
    // Advanced is collapsed until the admin asks for it.
    expect(
      find.byKey(const ValueKey('ai-agent-advanced-toggle')),
      findsOneWidget,
    );
    expect(
      find.text('Minutes the agent stays quiet after a person replies'),
      findsNothing,
    );

    await t.tap(find.byKey(const ValueKey('ai-agent-capture-city')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('ai-agent-advanced-toggle')));
    await t.pump();
    await t.dragUntilVisible(
      find.text('Minutes the agent stays quiet after a person replies'),
      scroller,
      const Offset(0, -120),
    );
    expect(
      find.text('Minutes the agent stays quiet after a person replies'),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('activity separates what was saved from what was only heard', (
    t,
  ) async {
    _size(t, 1200, 900);
    await t.pumpWidget(_wrap([agent]));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    await t.tap(find.byKey(const ValueKey('ai-agents-activity')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('Ravi Kumar'), findsWidgets);
    expect(find.text('city: Jaipur'), findsOneWidget);
    expect(find.text('email: ravi@example.com'), findsOneWidget);
    // Honest: only 'city' actually reached the record.
    expect(find.byTooltip('Saved to the customer record'), findsOneWidget);
    expect(
      find.byTooltip('Heard, but not saved to the record'),
      findsOneWidget,
    );
    // A template that did not go out says so, with the reason behind it.
    expect(find.text('Template not sent: price_list'), findsOneWidget);
    expect(find.byTooltip('blocked: quiet_hours'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-activity-export')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  // ── W5 body contract (`D-401`) ────────────────────────────────────────────────────────────────
  // Ten widths, and the padding edge that moves is 599 -> 600. 700 and 1000 are the decisive pair:
  // they sit on opposite sides of `Responsive`'s 900 edge but on the SAME side of both contract
  // edges, so the old expression answered them differently and the contract answers them alike.
  testWidgets('page gutter follows the contract bands at every asserted width', (
    t,
  ) async {
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    // Collected, not asserted per width: `expect` throws on the first mismatch, so a per-width
    // assertion would stop at 600 and never say what 700 or 1000 did. Comparing the whole map at
    // the end names every band that drifted in one run.
    final expectedHeader = <double, EdgeInsets>{
      320.0: EdgeInsets.fromLTRB(16, 16, 16, 12),
      390.0: EdgeInsets.fromLTRB(16, 16, 16, 12),
      599.0: EdgeInsets.fromLTRB(16, 16, 16, 12),
      600.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
      700.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
      834.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
      1000.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
      1023.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
      1024.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
      1280.0: EdgeInsets.fromLTRB(28, 24, 28, 16),
    };
    // The header already spent the top pad, so the body opens at 0 and closes with the contract's
    // bottom pad plus the 96px clearance the extended "New AI agent" FAB needs.
    final expectedBody = <double, EdgeInsets>{
      320.0: EdgeInsets.fromLTRB(16, 0, 16, 16 + 96),
      390.0: EdgeInsets.fromLTRB(16, 0, 16, 16 + 96),
      599.0: EdgeInsets.fromLTRB(16, 0, 16, 16 + 96),
      600.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
      700.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
      834.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
      1000.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
      1023.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
      1024.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
      1280.0: EdgeInsets.fromLTRB(28, 0, 28, 24 + 96),
    };
    final actualHeader = <double, EdgeInsets>{};
    final actualBody = <double, EdgeInsets>{};

    for (final width in expectedHeader.keys) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap([agent]));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 120));
      }

      // Non-vacuity, checked before anything is measured: while `_loading` is true the page is a
      // BrandLoadingView spinner captioned 'Loading AI agents' — no KPI tiles, no agent cards and
      // no keyed gutter blocks exist on it, so neither of these can pass on an unfinished load.
      expect(find.text('Live agents'), findsOneWidget, reason: 'width $width');
      expect(
        find.text('Sunaar assistant'),
        findsOneWidget,
        reason: 'width $width',
      );

      // An ancestor gutter is invisible to a `.padding` read, so measure the rendered block too.
      // AppShell's wide body insets only the LEFT edge (the collapsed rail), and nothing above
      // this page caps its width, so both keyed blocks must still end at the window's right edge.
      expectReachesRightEdge(t, aiAgentsHeaderKey, width);
      expectReachesRightEdge(t, aiAgentsBodyKey, width);

      actualHeader[width] = t
          .widget<Padding>(find.byKey(aiAgentsHeaderKey))
          .padding
          .resolve(TextDirection.ltr);
      actualBody[width] = t
          .widget<Padding>(find.byKey(aiAgentsBodyKey))
          .padding
          .resolve(TextDirection.ltr);
      expect(t.takeException(), isNull, reason: 'width $width');
    }

    expect(actualHeader, expectedHeader, reason: 'header inset per width');
    expect(actualBody, expectedBody, reason: 'body inset per width');
    expect(t.takeException(), isNull);
  });

  // The conversion moved one value beyond the two keyed gutters: the gap under the
  // encryption banner, which used to be a flat spacing-scale constant and is now the
  // contract's own section gap. Asserted here because a change wider than its assertions is
  // an untested change.
  testWidgets('the encryption banner sits on the contract section gap', (
    t,
  ) async {
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    for (final (width, gap) in const <(double, double)>[
      (390, 12),
      (700, 16),
      (1280, 16),
    ]) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap([agent], encryptionReady: false));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 120));
      }
      // Non-vacuity again: the spinner carries no KPI tiles and no banner.
      expect(find.text('Live agents'), findsOneWidget, reason: 'width $width');
      expect(
        find.textContaining('Encryption is not configured'),
        findsOneWidget,
        reason: 'width $width',
      );
      expect(
        t.widget<Padding>(find.byKey(aiAgentsNoticeKey)).padding,
        EdgeInsets.only(bottom: gap),
        reason: 'banner gap at ${width}px',
      );
      expect(t.takeException(), isNull, reason: 'width $width');
    }
    expect(t.takeException(), isNull);
  });
}
