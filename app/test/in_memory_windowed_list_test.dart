import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

Widget _host({
  required Object refreshKey,
  required InMemoryWindowController controller,
}) {
  return MaterialApp(
    home: Scaffold(
      body: InMemoryWindow<int>(
        items: List.generate(51, (index) => index),
        refreshKey: refreshKey,
        controller: controller,
        builder: (_, visible, hasMore, loadMore) => Column(
          children: [
            Text('Visible ${visible.length}'),
            if (hasMore)
              TextButton(onPressed: loadMore, child: const Text('Load next')),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'in-memory window reveals 50 to 51 and resets deterministically',
    (tester) async {
      final controller = InMemoryWindowController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(_host(refreshKey: 'all', controller: controller));
      expect(find.text('Visible 50'), findsOneWidget);

      await tester.tap(find.text('Load next'));
      await tester.pump();
      expect(find.text('Visible 51'), findsOneWidget);

      await tester.pumpWidget(
        _host(refreshKey: 'filtered', controller: controller),
      );
      expect(find.text('Visible 50'), findsOneWidget);

      await tester.tap(find.text('Load next'));
      await tester.pump();
      controller.reset();
      await tester.pump();
      expect(find.text('Visible 50'), findsOneWidget);
    },
  );
}
