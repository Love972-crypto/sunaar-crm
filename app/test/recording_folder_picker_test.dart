import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/widgets/recording_folder_picker.dart';

class _FolderBridge extends CallLogBridge {
  _FolderBridge({this.chooseFailures = 0});

  int chooseFailures;
  int chooseCalls = 0;

  @override
  Future<RecordingFolderSelection?> chooseRecordingFolder() async {
    chooseCalls++;
    if (chooseFailures > 0) {
      chooseFailures--;
      throw PlatformException(code: 'folder_save_failed');
    }
    return const RecordingFolderSelection(
      uri:
          'content://com.android.externalstorage.documents/tree/primary%3ARecordings',
      label: 'Call recordings',
    );
  }
}

Widget _host(
  _FolderBridge bridge, {
  ThemeMode themeMode = ThemeMode.light,
  ValueChanged<RecordingFolderSelection?>? onPicked,
  String? currentLabel,
}) {
  return MaterialApp(
    theme: buildLightTheme(),
    darkTheme: buildDarkTheme(),
    themeMode: themeMode,
    home: HrmsClayScope(
      child: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                final picked = await showRecordingFolderPicker(
                  context,
                  bridge,
                  currentLabel: currentLabel,
                );
                onPicked?.call(picked);
              },
              child: const Text('Open picker'),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('SAF launch errors remain visible and retryable', (tester) async {
    final bridge = _FolderBridge(chooseFailures: 1);
    await tester.pumpWidget(_host(bridge));

    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open Android picker'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('could not save access to that folder'),
      findsOneWidget,
    );
    expect(bridge.chooseCalls, 1);

    await tester.tap(find.text('Open Android picker'));
    await tester.pumpAndSettle();
    expect(bridge.chooseCalls, 2);
    expect(find.text('Choose recording folder'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a set folder is shown and the picker reads as Change, not a blank Choose',
    (tester) async {
      final bridge = _FolderBridge();
      await tester.pumpWidget(_host(bridge, currentLabel: 'Recordings/Call'));

      await tester.tap(find.text('Open picker'));
      await tester.pumpAndSettle();

      // Re-opening over an existing selection reads as a deliberate change and shows what's set.
      expect(find.text('Change recording folder'), findsOneWidget);
      expect(find.text('Current folder'), findsOneWidget);
      expect(find.text('Recordings/Call'), findsOneWidget);
      expect(find.text('Choose recording folder'), findsNothing);
      expect(find.text('Open Android picker'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 1024.0]) {
      testWidgets(
        'SAF picker returns its safe selection at ${width.toInt()} in ${mode.name}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 720);
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          final bridge = _FolderBridge();
          RecordingFolderSelection? picked;
          await tester.pumpWidget(
            _host(bridge, themeMode: mode, onPicked: (value) => picked = value),
          );

          await tester.tap(find.text('Open picker'));
          await tester.pumpAndSettle();
          expect(find.text('Choose recording folder'), findsOneWidget);
          expect(find.textContaining('secure folder picker'), findsOneWidget);
          expect(find.byType(BottomSheet), findsNothing);
          expect(tester.takeException(), isNull);

          await tester.tap(find.text('Open Android picker'));
          await tester.pumpAndSettle();
          expect(picked?.label, 'Call recordings');
          expect(picked?.uri, startsWith('content://'));
          expect(bridge.chooseCalls, 1);
          expect(find.text('Choose recording folder'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
