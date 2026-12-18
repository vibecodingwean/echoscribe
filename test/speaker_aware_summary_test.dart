import 'package:echoscribe/config/prompts.dart';
import 'package:echoscribe/services/speakers/native_speaker_formatter.dart';
import 'package:echoscribe/services/speakers/speaker_aware_summary.dart';
import 'package:echoscribe/services/speakers/speaker_models.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NativeSpeakerFormatter', () {
    test('formats and merges consecutive same-speaker turns', () {
      final text = NativeSpeakerFormatter.format(const [
        SpeakerTurn(speaker: 'spk_1', text: 'Hello'),
        SpeakerTurn(speaker: 'spk_1', text: 'there'),
        SpeakerTurn(speaker: 'spk_2', text: 'Hi'),
        SpeakerTurn(speaker: 'Speaker 2', text: 'again'),
        SpeakerTurn(speaker: 'spk_1', text: 'Bye'),
      ]);

      expect(
        text,
        'Speaker 1: Hello there\nSpeaker 2: Hi again\nSpeaker 1: Bye',
      );
    });

    test('normalizes spk labels to Speaker N', () {
      expect(
          NativeSpeakerFormatter.normalizeSpeakerLabel('spk_3'), 'Speaker 3');
      expect(
        NativeSpeakerFormatter.normalizeSpeakerLabel('Speaker 4'),
        'Speaker 4',
      );
    });
  });

  group('SpeakerAwareSummary', () {
    test('default audio summary uses heading for one or more real topics', () {
      expect(kDefaultSummaryPrompt, contains('one heading'));
      expect(kDefaultSummaryPrompt, contains('2–4 short sections'));
      expect(kDefaultSummaryPrompt, contains('## <emoji> <1–3 word title>'));
      expect(kDefaultSummaryPrompt, isNot(contains('short paragraph instead')));
      expect(kDefaultSummaryPrompt, contains('Use only information'));
      expect(kDefaultSummaryPrompt,
          contains('A text transcript does not establish'));
      expect(kDefaultSummaryPrompt, contains('die sprechende Person'));
    });

    test('native speaker summary keeps attribution and thematic sections', () {
      expect(kNativeSpeakerSummaryPrompt, contains('2–4 short sections'));
      expect(
          kNativeSpeakerSummaryPrompt, contains('## <emoji> <1–3 word title>'));
      expect(kNativeSpeakerSummaryPrompt, contains('PRESERVE'));
    });

    test('stored legacy default upgrades while custom prompt stays intact', () {
      final settings = SettingsState();
      settings.setSummaryPrompt(kLegacySummaryPrompt);
      expect(settings.summaryPrompt, kDefaultSummaryPrompt);
      settings.setSummaryPrompt(kPreviousDefaultSummaryPrompt);
      expect(settings.summaryPrompt, kDefaultSummaryPrompt);
      settings.setSummaryPrompt(kPreviousGenderSafeSummaryPrompt);
      expect(settings.summaryPrompt, kDefaultSummaryPrompt);
      settings.setSummaryPrompt('Use exactly three bullets.');
      expect(settings.summaryPrompt, 'Use exactly three bullets.');
    });

    test('keeps default synthetic prompt when no native labels', () {
      final prompt = SpeakerAwareSummary.resolvePrompt(
        text: 'Just a monologue without labels.',
        summaryPrompt: kDefaultSummaryPrompt,
      );
      expect(prompt, kDefaultSummaryPrompt);
    });

    test('uses native preserve prompt for default + Speaker N labels', () {
      final prompt = SpeakerAwareSummary.resolvePrompt(
        text: 'Speaker 1: Hello\nSpeaker 2: Hi',
        summaryPrompt: kDefaultSummaryPrompt,
      );
      expect(prompt, kNativeSpeakerSummaryPrompt);
      expect(prompt.contains('PRESERVE'), isTrue);
      expect(prompt.toLowerCase().contains('do not invent extra speakers'),
          isTrue);
    });

    test('previous default uses neutral native preserve prompt', () {
      final prompt = SpeakerAwareSummary.resolvePrompt(
        text: 'Speaker 1: Hallo',
        summaryPrompt: kPreviousDefaultSummaryPrompt,
      );
      expect(prompt, kNativeSpeakerSummaryPrompt);
      expect(prompt, contains('die sprechende Person'));
    });

    test('Internal119 stored default uses new native heading prompt', () {
      final prompt = SpeakerAwareSummary.resolvePrompt(
        text: 'Speaker 1: Hallo',
        summaryPrompt: kPreviousGenderSafeSummaryPrompt,
      );
      expect(prompt, kNativeSpeakerSummaryPrompt);
      expect(prompt, contains('one heading'));
    });

    test('uses native prompt when source is nativeApi even without labels', () {
      final prompt = SpeakerAwareSummary.resolvePrompt(
        text: 'Hello there',
        summaryPrompt: null,
        source: SpeakerSource.nativeApi,
      );
      expect(prompt, kNativeSpeakerSummaryPrompt);
    });

    test('appends instruction for customized prompt with labels', () {
      const custom = 'Be witty and short.';
      final prompt = SpeakerAwareSummary.resolvePrompt(
        text: 'Speaker 1: Hello',
        summaryPrompt: custom,
      );
      expect(prompt.startsWith(custom), isTrue);
      expect(prompt.contains(kNativeSpeakerInstruction), isTrue);
    });
  });

  group('modelSupportsNativeSpeakers', () {
    test('true only for dedicated file STT model', () {
      expect(modelSupportsNativeSpeakers('gemini-transcribe-1'), isTrue);
      expect(modelSupportsNativeSpeakers('gemini-3.5-transcribe'), isTrue);
      expect(modelSupportsNativeSpeakers('models/gemini-transcribe-1'), isTrue);
      expect(modelSupportsNativeSpeakers('custom-gemini-transcribe-1'), isFalse);
      expect(
        modelSupportsNativeSpeakers('gemini-transcribe-live-1'),
        isFalse,
      );
      expect(modelSupportsNativeSpeakers('gemini-3.7-flash'), isFalse);
    });
  });
}
