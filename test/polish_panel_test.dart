import 'dart:typed_data';

import 'package:echoscribe/widgets/home/transcription_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Polish panel displays polished result and enables copy',
      (tester) async {
    final transcript = ValueNotifier('rough transcript');
    final summary = ValueNotifier('a summary');
    final polish = ValueNotifier('Clean transcript.');
    final log = ValueNotifier('');
    final image = ValueNotifier<Uint8List?>(null);
    final duration = ValueNotifier(Duration.zero);
    var copied = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TranscriptionPanel(
          title: 'Polish',
          transcriptNotifier: transcript,
          summaryNotifier: summary,
          polishNotifier: polish,
          logTextNotifier: log,
          imageBytesNotifier: image,
          isGeneratingImage: false,
          supportsImage: false,
          isLoading: false,
          isRecording: false,
          recordDurationNotifier: duration,
          maxRecordDuration: const Duration(minutes: 10),
          isSummaryMode: false,
          isPolishMode: true,
          isDebugMode: false,
          onCopy: () => copied = true,
          onShare: () {},
          onPaste: () {},
          onClear: () {},
          onGenerateImage: () {},
        ),
      ),
    ));
    expect(find.text('Clean transcript.'), findsOneWidget);
    expect(find.text('rough transcript'), findsNothing);
    expect(find.text('a summary'), findsNothing);
    await tester.tap(find.byTooltip('Copy'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(copied, isTrue);
    transcript.dispose();
    summary.dispose();
    polish.dispose();
    log.dispose();
    image.dispose();
    duration.dispose();
  });
}
