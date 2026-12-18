import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/widgets/home/output_mode_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [320.0, 600.0]) {
    testWidgets('all output modes fit at $width px', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      OutputMode? picked;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: OutputModeSelector(
            selected: OutputMode.transcription,
            supportsTextGeneration: true,
            onSelected: (mode) => picked = mode,
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.text('Transcription'), findsOneWidget);
      expect(find.text('Polish'), findsOneWidget);
      expect(find.text('Summary'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('output-mode-polish')));
      expect(picked, OutputMode.polish);
    });
  }

  testWidgets('unsupported provider disables generated text modes',
      (tester) async {
    OutputMode? picked;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: OutputModeSelector(
          selected: OutputMode.transcription,
          supportsTextGeneration: false,
          onSelected: (mode) => picked = mode,
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('output-mode-polish')));
    await tester.tap(find.byKey(const ValueKey('output-mode-summary')));
    expect(picked, isNull);
  });

  testWidgets('busy selector keeps the recording mode fixed', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: OutputModeSelector(
      selected: OutputMode.polish,
      busy: true,
      supportsTextGeneration: true,
      onSelected: (_) => fail('Changed output during recording'),
    ))));
    for (final mode in OutputMode.values) {
      await tester.tap(find.byKey(ValueKey('output-mode-${mode.name}')));
    }
  });
}
