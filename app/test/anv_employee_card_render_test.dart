import 'package:anvatrix_crm/widgets/anv_employee_card.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the Team › Employees row card.
///
/// Measured from Tablet `121:1998` (list `121:2171`, card `121:2172`) and
/// Mobile `123:2228` (list `600:6928`, card `600:6929`) — name `121:2173`,
/// contact `121:2174`, posting `121:2175`, footer `121:2176`, status chip
/// `121:2069`, actions `288:14986` / `300:13476`.
void main() {
  Future<void> pump(
    WidgetTester tester, {
    double width = 786,
    bool dark = false,
    List<Widget> actions = const <Widget>[],
    VoidCallback? onTap,
  }) async {
    // MaterialApp on the OUTSIDE: `AnvPreview` carries no Navigator and no
    // Overlay, and every `IconButton` here has a tooltip that needs one.
    await tester.pumpWidget(
      MaterialApp(
        home: AnvPreview(
          brightness: dark ? Brightness.dark : Brightness.light,
          size: const Size(1024, 900),
          child: Center(
            child: SizedBox(
              width: width,
              child: AnvEmployeeCard(
                name: 'Priya Ramachandran',
                contact: 'EMP-04182  ·  priya.r@anvatrix.example',
                posting: 'Role Admin  ·  Branch Indiranagar',
                status: const Text('Active'),
                actions: actions,
                onTap: onTap,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('the card is radius 12 with a 1px border/subtle edge', (
    tester,
  ) async {
    await pump(tester);
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvEmployeeCard),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(d.borderRadius, BorderRadius.circular(12));
    expect((d.border! as Border).top.width, 1);
    expect(
      d.color,
      tester.element(find.byType(AnvEmployeeCard)).anv.colors.bgSurface,
    );
  });

  testWidgets('it pads 16/14 and stacks its lines 8 apart', (tester) async {
    await pump(tester);

    final Rect card = tester.getRect(find.byType(AnvEmployeeCard));
    final Rect name = tester.getRect(find.text('Priya Ramachandran'));
    final Rect contact = tester.getRect(
      find.text('EMP-04182  ·  priya.r@anvatrix.example'),
    );

    expect(name.left - card.left, 16);
    expect(name.top - card.top, 14);
    expect(contact.top - name.bottom, 8);
  });

  testWidgets('the three lines carry three different ramps', (tester) async {
    await pump(tester);
    final AnvColors c = tester.element(find.byType(AnvEmployeeCard)).anv.colors;

    // 16/24 Semi Bold, 12/16 Regular, 13/18 Regular — `121:2173` / `:2174` /
    // `:2175`. Three sizes, three colours, one card.
    final TextStyle name = tester
        .widget<Text>(find.text('Priya Ramachandran'))
        .style!;
    final TextStyle contact = tester
        .widget<Text>(find.text('EMP-04182  ·  priya.r@anvatrix.example'))
        .style!;
    final TextStyle posting = tester
        .widget<Text>(find.text('Role Admin  ·  Branch Indiranagar'))
        .style!;

    expect(name.fontSize, 16);
    expect(name.fontWeight, FontWeight.w600);
    expect(name.color, c.textPrimary);
    expect(contact.fontSize, 12);
    expect(contact.color, c.textTertiary);
    expect(posting.fontSize, 13);
    expect(posting.color, c.textSecondary);
  });

  testWidgets('there is no avatar — the frames draw none', (tester) async {
    await pump(tester);

    // `121:2172` and `600:6929` carry exactly four children and not one of them
    // is a tile or a circle. The shipped card drew a gradient avatar with a
    // glow; legacy widget styling is not an admissible source.
    expect(
      find.descendant(
        of: find.byType(AnvEmployeeCard),
        matching: find.byType(CircleAvatar),
      ),
      findsNothing,
    );
    final Iterable<BoxDecoration> decorations = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(AnvEmployeeCard),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((DecoratedBox d) => d.decoration)
        .whereType<BoxDecoration>();
    expect(
      decorations.where((BoxDecoration d) => d.gradient != null),
      isEmpty,
      reason: 'the gradient avatar is gone',
    );
    expect(
      decorations.where((BoxDecoration d) => d.shape == BoxShape.circle),
      isEmpty,
    );
  });

  testWidgets('an action is 40x40, and two of them sit 6 apart', (
    tester,
  ) async {
    await pump(
      tester,
      actions: <Widget>[
        IconButton(
          tooltip: 'Set salary',
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.payments_outlined, size: 20),
          onPressed: () {},
        ),
        IconButton(
          tooltip: 'Open employee',
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.chevron_right_rounded, size: 20),
          onPressed: () {},
        ),
      ],
    );

    final Rect a = tester.getRect(find.byTooltip('Set salary'));
    final Rect b = tester.getRect(find.byTooltip('Open employee'));
    // `288:14986` and `300:13476` are 40x40 in the FRAME — the card gets real
    // touch targets even where the table's ACTION column is drawn at 56.
    expect(a.size, const Size(40, 40));
    expect(b.size, const Size(40, 40));
    expect(b.left - a.right, 6);
  });

  testWidgets('the status chip sits left and the actions right', (
    tester,
  ) async {
    await pump(
      tester,
      actions: <Widget>[
        IconButton(
          tooltip: 'Open employee',
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.chevron_right_rounded, size: 20),
          onPressed: () {},
        ),
      ],
    );

    final Rect card = tester.getRect(find.byType(AnvEmployeeCard));
    final Rect status = tester.getRect(find.text('Active'));
    final Rect action = tester.getRect(find.byTooltip('Open employee'));
    expect(status.left - card.left, 16);
    expect(card.right - action.right, 16);
    expect(action.left, greaterThan(status.right));
  });

  testWidgets('the whole card is the tap target, not just the name', (
    tester,
  ) async {
    int taps = 0;
    await pump(tester, onTap: () => taps++);
    await tester.tap(find.text('Role Admin  ·  Branch Indiranagar'));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('a long name ellipsises instead of overflowing', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AnvPreview(
          size: const Size(390, 844),
          child: Center(
            child: SizedBox(
              width: 358,
              child: AnvEmployeeCard(
                name: 'Priyadarshini Ramachandran Venkataraghavan Subramanian',
                contact: 'EMP-04182  ·  a.very.long.address@anvatrix.example',
                posting: 'Role Admin  ·  Branch Indiranagar',
                status: const Text('Active'),
                actions: <Widget>[
                  IconButton(
                    tooltip: 'Open employee',
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.chevron_right_rounded, size: 20),
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('it renders in both modes without borrowing the other palette', (
    tester,
  ) async {
    for (final bool dark in <bool>[false, true]) {
      await pump(tester, dark: dark);
      final AnvColors c = tester
          .element(find.byType(AnvEmployeeCard))
          .anv
          .colors;
      expect(
        tester.widget<Text>(find.text('Priya Ramachandran')).style!.color,
        c.textPrimary,
      );
      expect(tester.takeException(), isNull);
    }
  });
}
