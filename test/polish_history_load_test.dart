import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/models/transcription_item.dart';
import 'package:echoscribe/pages/history_page.dart';
import 'package:echoscribe/state/content_state.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('polish history restores raw transcript and selected output', () {
    final content = ContentState();
    final settings = SettingsState()..setProvider(AiProviderType.openai);
    final item = TranscriptionItem(
      id: 'polish-1',
      text: 'Ready to send.',
      transcript: 'Ready too send',
      rawTranscript: 'ready too send',
      polish: 'Ready to send.',
      mode: OutputMode.polish.name,
      createdAt: DateTime.utc(2026, 12, 18),
    );

    loadHistoryItemForProvider(
        content: content, settings: settings, item: item);

    expect(content.outputMode, OutputMode.polish);
    expect(content.currentTranscriptValue, 'Ready too send');
    expect(content.sourceTranscriptValue, 'ready too send');
    expect(content.currentPolishValue, 'Ready to send.');
    content.dispose();
    settings.dispose();
  });

  test('a saved summary remains selected when Polish is also cached', () {
    final content = ContentState();
    final settings = SettingsState()..setProvider(AiProviderType.openai);
    final item = TranscriptionItem(
      id: 'both',
      text: 'Short.',
      transcript: 'Um, ready to send.',
      polish: 'Ready to send.',
      summary: 'Short.',
      mode: OutputMode.summary.name,
      createdAt: DateTime.utc(2026, 12, 18),
    );
    loadHistoryItemForProvider(
        content: content, settings: settings, item: item);
    expect(content.outputMode, OutputMode.summary);
    expect(content.currentSummaryValue, 'Short.');
    expect(content.currentPolishValue, 'Ready to send.');
    content.dispose();
    settings.dispose();
  });

  test('empty cached results leave plain history in transcription mode', () {
    final content = ContentState();
    final settings = SettingsState()..setProvider(AiProviderType.openai);
    for (final mode in [null, OutputMode.transcription.name]) {
      content.setOutputMode(OutputMode.polish);
      final item = TranscriptionItem(
          id: 'plain',
          text: 'Original.',
          transcript: 'Original.',
          summary: '',
          mode: mode,
          createdAt: DateTime.utc(2026, 12, 18));
      loadHistoryItemForProvider(
          content: content, settings: settings, item: item);
      expect(content.outputMode, OutputMode.transcription);
      expect(content.currentTranscriptValue, 'Original.');
    }
    content.dispose();
    settings.dispose();
  });
}
