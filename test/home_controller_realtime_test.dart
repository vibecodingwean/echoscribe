import 'dart:async';
import 'dart:io';

import 'package:echoscribe/config/prompts.dart';
import 'package:echoscribe/controllers/home_controller.dart';
import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/models/transcription_item.dart';
import 'package:echoscribe/services/ai/ai_provider.dart';
import 'package:echoscribe/services/ai/ai_provider_factory.dart';
import 'package:echoscribe/services/ai/realtime_transcription_client.dart';
import 'package:echoscribe/services/gemini_service.dart';
import 'package:echoscribe/services/image_service.dart';
import 'package:echoscribe/services/local_ai_health_service.dart';
import 'package:echoscribe/services/recorder_service.dart';
import 'package:echoscribe/services/provider_consent_service.dart';
import 'package:echoscribe/services/summary_service.dart';
import 'package:echoscribe/services/translation_service.dart';
import 'package:echoscribe/services/tts_service.dart';
import 'package:echoscribe/services/whisper_service.dart';
import 'package:echoscribe/services/xai_speech_service.dart';
import 'package:echoscribe/state/content_state.dart';
import 'package:echoscribe/state/playback_state.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in <String>{
      'com.llfbandit.record/messages',
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    }) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (_) async => null,
      );
    }
  });

  test('polish keeps raw transcript and caches a separate result', () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setCurrentTranscript('Raw dictated text', isSource: true)
      ..setOutputMode(OutputMode.polish);
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setDictationPrompt('Make this clear and kind.');
    final provider = TrackingAiProvider();
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
      settings.dispose();
    });

    await controller.polishCurrentTranscript();

    expect(content.sourceTranscriptValue, 'Raw dictated text');
    expect(content.currentTranscriptValue, 'Raw dictated text');
    expect(content.currentPolishValue, 'summary');
    expect(content.currentPlaybackText, 'summary');
    expect(provider.lastSummaryPrompt, settings.dictationPrompt);
    expect(provider.lastPolish, isTrue);
    expect(content.clipboardWrites, 1);
  });

  test('a replaced document discards an in-flight polish result', () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setCurrentTranscript('Old text', isSource: true);
    final provider = PausingPolishAiProvider();
    final controller = buildController(
      settings: SettingsState()..setOpenAiKey('session-key'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
    });

    final pending = controller.polishCurrentTranscript();
    await provider.summaryEntered.future;
    content.clearTranscription();
    content.setCurrentTranscript('New text', isSource: true);
    provider.completeSummary();
    await pending;

    expect(content.currentPolishValue, isEmpty);
    expect(content.currentTranscriptValue, 'New text');
    expect(content.clipboardWrites, 0);
  });

  test('cancelling Polish releases progress and ignores the late reply',
      () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setCurrentTranscript('Original', isSource: true);
    final provider = PausingPolishAiProvider();
    final controller = buildController(
      settings: SettingsState()..setOpenAiKey('session-key'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
    });

    final pending = controller.polishCurrentTranscript();
    await provider.summaryEntered.future;
    controller.cancelActiveOperations();
    expect(content.isTranscribing, isFalse);
    provider.completeSummary();
    await pending;
    expect(content.currentPolishValue, isEmpty);
    expect(content.clipboardWrites, 0);
  });

  test('retranslation regenerates Polish and replaces stored cache', () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setCurrentTranscript('Old text', isSource: true)
      ..setCurrentPolish('Old polish')
      ..setOutputMode(OutputMode.polish);
    await content.addHistoryAndPersist(
      TranscriptionItem(
        id: 'one',
        text: 'Old polish',
        createdAt: DateTime(2026),
        transcript: 'Old text',
        rawTranscript: 'Old text',
        polish: 'Old polish',
        mode: OutputMode.polish.name,
      ),
      setActive: true,
    );
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setTargetLanguageCode('de');
    final provider = TrackingAiProvider();
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
      settings.dispose();
    });

    await controller.reprocessOriginalTranscript();

    expect(content.currentPolishValue, 'summary');
    expect(content.history.single.polish, 'summary');
    expect(content.history.single.mode, OutputMode.polish.name);
    expect(content.history.single.text, 'summary');
    expect(content.clipboardWrites, 1);
  });

  test('late Summary cannot overwrite another history item', () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setCurrentTranscript('First text', isSource: true);
    await content.addHistoryAndPersist(
      TranscriptionItem(
          id: 'first',
          text: 'First text',
          createdAt: DateTime(2026),
          transcript: 'First text'),
      setActive: true,
    );
    final provider = PausingSummaryAiProvider();
    final controller = buildController(
      settings: SettingsState()..setOpenAiKey('session-key'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
    });

    final pending = controller.summarizeCurrentTranscript();
    await provider.summaryEntered.future;
    await content.addHistoryAndPersist(
      TranscriptionItem(
          id: 'second',
          text: 'Second text',
          createdAt: DateTime(2026),
          transcript: 'Second text'),
      setActive: true,
    );
    content.setCurrentTranscript('Second text', isSource: true);
    provider.completeSummary();
    await pending;

    expect(content.currentSummaryValue, isEmpty);
    expect(content.history.first.summary, isNull);
    expect(content.history.last.summary, isNull);
    expect(content.clipboardWrites, 0);
  });

  test('translation clears stored Polish when transcript mode is selected',
      () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setCurrentTranscript('Old text', isSource: true)
      ..setOutputMode(OutputMode.transcription);
    await content.addHistoryAndPersist(
      TranscriptionItem(
        id: 'old',
        text: 'Old polish',
        createdAt: DateTime(2026),
        transcript: 'Old text',
        rawTranscript: 'Old text',
        polish: 'Old polish',
        mode: OutputMode.polish.name,
      ),
      setActive: true,
    );
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setTargetLanguageCode('de');
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(TrackingAiProvider()),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
      settings.dispose();
    });

    await controller.reprocessOriginalTranscript();

    expect(content.history.single.polish, isNull);
    expect(content.history.single.mode, OutputMode.transcription.name);
    expect(content.history.single.text, 'Old text');
  });

  test('reprocessing stops when its page is disposed during translation',
      () async {
    final content = ContentState()..setSourceTranscript('Original note');
    final provider = PausingTranslationAiProvider();
    final controller = buildController(
      settings: SettingsState()
        ..setOpenAiKey('session-key')
        ..setTargetLanguageCode('de'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );

    final reprocessing = controller.reprocessOriginalTranscript();
    await provider.translationEntered.future;
    controller.dispose();
    content.dispose();
    provider.completeTranslation();

    await expectLater(reprocessing, completes);
  });

  test('new shared text supersedes an in-flight language reprocess', () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setSourceTranscript('Old note');
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setTargetLanguageCode('de');
    final provider = PausingTranslationAiProvider();
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );

    final reprocessing = controller.reprocessOriginalTranscript();
    await provider.translationEntered.future;
    settings.setTargetLanguageCode('auto');
    expect(await controller.processSharedText('New shared note'), isTrue);
    provider.completeTranslation();
    await reprocessing;

    expect(content.sourceTranscriptValue, 'New shared note');
    expect(content.currentTranscriptValue, 'New shared note');
    expect(content.history.single.transcript, 'New shared note');
    expect(content.currentSummaryValue, 'summary');
    expect(content.clipboardWrites, 1);
    expect(content.isTranscribing, isFalse);
  });

  test('new shared text supersedes the reprocess completion delay', () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setSourceTranscript('Old note');
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setTargetLanguageCode('de');
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(TrackingAiProvider()),
    );

    final reprocessing = controller.reprocessOriginalTranscript();
    await Future<void>.delayed(Duration.zero);
    expect(content.currentTranscriptValue,
        contains('Translation completed successfully'));
    settings.setTargetLanguageCode('auto');
    expect(await controller.processSharedText('New shared note'), isTrue);
    await reprocessing;

    expect(content.sourceTranscriptValue, 'New shared note');
    expect(content.currentTranscriptValue, 'New shared note');
    expect(content.history.single.transcript, 'New shared note');
    expect(content.clipboardWrites, 1);
  });

  test('a URL document replacement bypassing the controller stops reprocess',
      () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setSourceTranscript('Old note');
    final provider = PausingTranslationAiProvider();
    final controller = buildController(
      settings: SettingsState()
        ..setOpenAiKey('session-key')
        ..setTargetLanguageCode('de'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );

    final reprocessing = controller.reprocessOriginalTranscript();
    await provider.translationEntered.future;
    final oldRevision = content.documentRevision;
    content.clearTranscription(); // URL handler starts a new document directly.
    content.setTranscribing(true);
    content.setCurrentTranscript('https://example.test/article');
    content.setSourceTranscript('New URL article');
    expect(content.documentRevision, greaterThan(oldRevision));
    provider.completeTranslation();
    await reprocessing;

    expect(content.sourceTranscriptValue, 'New URL article');
    expect(content.currentTranscriptValue, 'https://example.test/article');
    expect(content.isTranscribing, isTrue);
    expect(content.clipboardWrites, 0);
  });

  test('explicit Clear releases progress while reprocessing is pending',
      () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setSourceTranscript('Old note');
    final provider = PausingTranslationAiProvider();
    final controller = buildController(
      settings: SettingsState()
        ..setOpenAiKey('session-key')
        ..setTargetLanguageCode('de'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );

    final reprocessing = controller.reprocessOriginalTranscript();
    await provider.translationEntered.future;
    expect(content.isTranscribing, isTrue);
    controller.cancelActiveOperations(); // HomePage Clear path.
    content.clearTranscription();
    expect(content.isTranscribing, isFalse);
    provider.completeTranslation();
    await reprocessing;
    expect(content.currentTranscriptValue, isEmpty);
    expect(content.isTranscribing, isFalse);
    expect(content.clipboardWrites, 0);
  });

  test('a newer language reprocess keeps ownership of the progress state',
      () async {
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setSourceTranscript('Original note');
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setTargetLanguageCode('de');
    final provider = SequencedTranslationAiProvider();
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
    );

    final first = controller.reprocessOriginalTranscript();
    await provider.firstEntered.future;
    settings.setTargetLanguageCode('fr');
    final second = controller.reprocessOriginalTranscript();
    await provider.secondEntered.future;
    provider.completeFirst();
    await first;
    expect(content.isTranscribing, isTrue);
    expect(content.currentTranscriptValue, contains('fr'));

    provider.completeSecond();
    await second;
    expect(content.currentTranscriptValue, 'Second translation');
    expect(content.clipboardWrites, 1);
    expect(content.isTranscribing, isFalse);
  });

  test('iOS denies realtime connection before provider consent', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final client = FakeRealtimeClient();
    final recorder = FakeRecorder();
    final errors = <String>[];
    final controller = buildController(
      settings: SettingsState()
        ..setOpenAiKey('session-key')
        ..setOpenAiRealtime(true),
      content: ContentState(),
      recorder: recorder,
      realtimeClient: client,
      consent: ProviderConsentService(requestPermission: (_) async => false),
      errors: errors,
    );
    addTearDown(controller.dispose);

    await controller.startRecording();

    expect(client.connectCalls, 0);
    expect(recorder.startAudioStreamCalls, 0);
    expect(errors, contains('AI sharing permission was not granted.'));
  });

  test('iOS withdrawal stops live audio before another chunk is sent',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final consent =
        ProviderConsentService(requestPermission: (_) async => true);
    final client = FakeRealtimeClient();
    final recorder = FakeRecorder();
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState()
        ..setOpenAiKey('session-key')
        ..setOpenAiRealtime(true),
      content: content,
      recorder: recorder,
      realtimeClient: client,
      consent: consent,
    );
    addTearDown(controller.dispose);

    await controller.startRecording();
    expect(client.connectCalls, 1);
    recorder.emitAudio(<int>[1]);
    await pumpEventQueue();
    expect(client.sentChunks, hasLength(1));

    await consent.revoke(AiProviderType.openai);
    recorder.emitAudio(<int>[2]);
    await pumpEventQueue();
    expect(client.sentChunks, hasLength(1));
    expect(content.isRecording, isFalse);
  });

  test(
    'disconnect during microphone startup cannot leave realtime recording active',
    () async {
      final recorder = FakeRecorder(pauseAudioStreamStartup: true);
      final client = FakeRealtimeClient();
      final content = ContentState();
      final controller = buildController(
        settings: SettingsState()
          ..setProvider(AiProviderType.elevenLabs)
          ..setElevenLabsKey('session-key')
          ..setElevenLabsRealtime(true),
        content: content,
        recorder: recorder,
        realtimeClient: client,
      );

      final start = controller.startRecording();
      await recorder.audioStreamStartupEntered.future;
      client.disconnect();
      recorder.completeAudioStreamStartup();
      await start;

      expect(content.isRecording, isFalse);
      expect(recorder.isStreaming, isFalse);
      recorder.emitAudio(<int>[1, 2, 3]);
      await pumpEventQueue();
      expect(client.sentChunks, isEmpty);
    },
  );

  for (final code in ['', '  ', 'unknown', 'auto', 'de']) {
    test('OpenAI realtime uses the selected language for ${code.codeUnits}',
        () async {
      final client = FakeRealtimeClient(transcript: 'hello world');
      final content = ContentState();
      final errors = <String>[];
      final controller = buildController(
        settings: SettingsState()
          ..setOpenAiKey('session-key')
          ..setOpenAiRealtime(true)
          ..setTargetLanguageCode(code),
        content: content,
        recorder: FakeRecorder(),
        realtimeClient: client,
        errors: errors,
      );
      addTearDown(controller.dispose);

      await controller.startRecording();
      final translation = code == 'de';
      expect(client.lastTargetLanguageCode, translation ? 'de' : 'auto');
      expect(
          client.lastModel,
          translation
              ? AiModelConfig.openAiRealtimeTranslation
              : AiModelConfig.openAiRealtimeTranscription);
      client.completeTranscript('hello world');
      await controller.stopAndTranscribe();
      expect(content.currentTranscriptValue, 'hello world');
      expect(content.isRecording, isFalse);
      expect(errors, isEmpty);
    });
  }

  test('ElevenLabs microphone uses Scribe v2 Realtime', () async {
    final client = FakeRealtimeClient(transcript: 'hello');
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: ContentState(),
      recorder: FakeRecorder(),
      realtimeClient: client,
    );

    await controller.startRecording();
    expect(client.lastModel, 'scribe_v2_realtime');
    await controller.stopAndTranscribe();
  });

  test('ElevenLabs microphone uses file STT when realtime is off', () async {
    final client = FakeRealtimeClient();
    final controller = buildController(
      settings: elevenLabsSettings(realtime: false),
      content: ContentState(),
      recorder: FakeRecorder(),
      realtimeClient: client,
    );

    await controller.startRecording();
    expect(client.connectCalls, 0);
    expect(client.lastModel, isNull);
    await controller.stopAndTranscribe();
  });

  test('ElevenLabs shared audio uses batch Scribe v2', () async {
    final dir = await Directory.systemTemp.createTemp('el-share');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/audio.wav');
    await file.writeAsBytes(const <int>[1, 2, 3, 4]);
    final provider = TrackingAiProvider();
    final content = ContentState();
    final errors = <String>[];
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      aiFactory: FixedAiProviderFactory(provider),
      errors: errors,
    );

    final ok = await controller.processSharedAudio(
      path: file.path,
      filename: 'audio.wav',
      mimeType: 'audio/wav',
      mode: 'transcription',
    );

    expect(ok, isTrue);
    expect(errors, isEmpty);
    expect(provider.lastTranscribeModel, 'scribe_v2');
    expect(content.currentTranscriptValue, contains('transcript'));
  });

  test('provider change cannot bypass realtime finish and cleanup', () async {
    final settings = SettingsState()
      ..setProvider(AiProviderType.elevenLabs)
      ..setElevenLabsKey('session-key')
      ..setElevenLabsRealtime(true);
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient(transcript: 'hello world');
    final content = ContentState();
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    await controller.startRecording();
    expect(content.isRecording, isTrue);

    settings
      ..setProvider(AiProviderType.anthropic)
      ..setAnthropicKey('different-key');
    await controller.stopAndTranscribe();

    expect(client.finishAudioCalls, 1);
    expect(client.closeCalls, greaterThanOrEqualTo(1));
    expect(content.isRecording, isFalse);
    expect(recorder.isStreaming, isFalse);
  });

  test('dispose during playback stop prevents recording startup', () async {
    final playback = PausingPlaybackState();
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient();
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState()
        ..setProvider(AiProviderType.elevenLabs)
        ..setElevenLabsKey('session-key')
        ..setElevenLabsRealtime(true),
      content: content,
      recorder: recorder,
      realtimeClient: client,
      playback: playback,
    );

    final start = controller.startRecording();
    await playback.stopEntered.future;
    controller.dispose();
    playback.completeStop();
    await start;

    expect(client.connectCalls, 0);
    expect(recorder.startAudioStreamCalls, 0);
    expect(content.isRecording, isFalse);
  });

  test('mode lock is observable while realtime connection is pending',
      () async {
    final client = FakeRealtimeClient(pauseConnect: true);
    final content = ContentState();
    final settings = SettingsState()
      ..setProvider(AiProviderType.openai)
      ..setOpenAiKey('session-key')
      ..setOpenAiRealtime(true);
    final controller = buildController(
        settings: settings,
        content: content,
        recorder: FakeRecorder(),
        realtimeClient: client);
    addTearDown(() {
      controller.dispose();
      content.dispose();
      settings.dispose();
    });
    final locks = <bool>[];
    controller.addListener(() => locks.add(controller.outputModeLocked));
    expect(controller.outputModeLocked, isFalse);
    final start = controller.startRecording();
    await client.connectEntered.future;
    expect(content.isRecording, isFalse);
    expect(locks, contains(true));
    expect(controller.outputModeLocked, isTrue);
    client.completeConnect();
    await start;
    expect(controller.outputModeLocked, isTrue);
  });

  test('dispose during realtime connect prevents microphone startup', () async {
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient(pauseConnect: true);
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState()
        ..setProvider(AiProviderType.elevenLabs)
        ..setElevenLabsKey('session-key')
        ..setElevenLabsRealtime(true),
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    final start = controller.startRecording();
    await client.connectEntered.future;
    controller.dispose();
    client.completeConnect();
    await start;

    expect(recorder.startAudioStreamCalls, 0);
    expect(content.isRecording, isFalse);
  });

  test('dispose during audio startup stops the late microphone stream',
      () async {
    final recorder = FakeRecorder(pauseAudioStreamStartup: true);
    final client = FakeRealtimeClient();
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState()
        ..setProvider(AiProviderType.elevenLabs)
        ..setElevenLabsKey('session-key')
        ..setElevenLabsRealtime(true),
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    final start = controller.startRecording();
    await recorder.audioStreamStartupEntered.future;
    controller.dispose();
    recorder.completeAudioStreamStartup();
    await start;

    expect(content.isRecording, isFalse);
    expect(recorder.isStreaming, isFalse);
  });

  test('audio subscription cancellation failure still cleans realtime state',
      () async {
    final recorder = FakeRecorder(throwOnAudioCancel: true);
    final client = FakeRealtimeClient(transcript: 'hello');
    final content = ContentState();
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    await controller.startRecording();
    await controller.stopAndTranscribe();

    expect(recorder.stopRecordingCalls, greaterThanOrEqualTo(1));
    expect(client.closeCalls, greaterThanOrEqualTo(1));
    expect(content.isRecording, isFalse);
  });

  test('recorder stop failure still closes realtime client and resets state',
      () async {
    final recorder = FakeRecorder(throwOnStop: true);
    final client = FakeRealtimeClient(transcript: 'hello');
    final content = ContentState();
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    await controller.startRecording();
    await controller.stopAndTranscribe();

    expect(client.closeCalls, greaterThanOrEqualTo(1));
    expect(content.isRecording, isFalse);
  });

  test('finishAudio failure still closes realtime client and resets state',
      () async {
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient(
      transcript: 'hello',
      throwOnFinishAudio: true,
    );
    final content = ContentState();
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    await controller.startRecording();
    await controller.stopAndTranscribe();

    expect(client.closeCalls, greaterThanOrEqualTo(1));
    expect(content.isRecording, isFalse);
  });

  test('finalization delay failure still closes realtime client', () async {
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient(transcript: 'hello');
    final content = ContentState();
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
      waitForRealtimeFinalization: (_) => Future<void>.error('delay failed'),
    );

    await controller.startRecording();
    await controller.stopAndTranscribe();

    expect(client.closeCalls, greaterThanOrEqualTo(1));
    expect(content.isRecording, isFalse);
  });

  test('client close failure cannot prevent realtime state reset', () async {
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient(
      transcript: 'hello',
      throwOnClose: true,
    );
    final content = ContentState();
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
    );

    await controller.startRecording();
    await controller.stopAndTranscribe();

    expect(client.closeCalls, greaterThanOrEqualTo(1));
    expect(content.isRecording, isFalse);
    expect(recorder.isStreaming, isFalse);
  });

  test('a second start is rejected while the first start is in progress',
      () async {
    final recorder = FakeRecorder();
    final client = FakeRealtimeClient(pauseConnect: true);
    final content = ContentState();
    final errors = <String>[];
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
      errors: errors,
    );

    final firstStart = controller.startRecording();
    await client.connectEntered.future;
    final secondStart = controller.startRecording();
    await pumpEventQueue();
    client.completeConnect();
    await Future.wait(<Future<void>>[firstStart, secondStart]);

    expect(client.connectCalls, 1);
    expect(recorder.startAudioStreamCalls, 1);
    expect(errors, contains('Recording is already starting or active.'));
  });

  test('Local AI startup preflight uses the frozen session configuration',
      () async {
    final settings = SettingsState()
      ..setProvider(AiProviderType.localAi)
      ..setLocalAiWhisperUrl('http://original-whisper.test/transcribe')
      ..setLocalAiWhisperModel('original-whisper-model')
      ..setLocalAiLlmUrl('http://original-llm.test/generate')
      ..setLocalAiLlmModel('original-llm-model');
    final recorder = FakeRecorder();
    final checks = <(String, String, String)>[];
    final controller = buildController(
      settings: settings,
      content: ContentState(),
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
      localAiWhisperCheck: ({required endpoint, required model}) async {
        checks.add(('whisper', endpoint, model));
        settings
          ..setProvider(AiProviderType.elevenLabs)
          ..setLocalAiWhisperUrl('http://changed-whisper.test/transcribe')
          ..setLocalAiWhisperModel('changed-whisper-model')
          ..setLocalAiLlmUrl('http://changed-llm.test/generate')
          ..setLocalAiLlmModel('changed-llm-model');
        return const LocalAiCheckResult(message: 'whisper ok');
      },
      localAiLlmCheck: ({required endpoint, required model}) async {
        checks.add(('llm', endpoint, model));
        return const LocalAiCheckResult(message: 'llm ok');
      },
    );

    await controller.startRecording();

    expect(checks, <(String, String, String)>[
      (
        'whisper',
        'http://original-whisper.test/transcribe',
        'original-whisper-model',
      ),
      (
        'llm',
        'http://original-llm.test/generate',
        'original-llm-model',
      ),
    ]);
    expect(recorder.startRecordingCalls, 1);
  });

  test('dispose after Local AI Whisper check cancels before the LLM check',
      () async {
    final recorder = FakeRecorder();
    var llmChecks = 0;
    late HomeController controller;
    controller = buildController(
      settings: SettingsState()
        ..setProvider(AiProviderType.localAi)
        ..setLocalAiWhisperUrl('http://whisper.test/transcribe')
        ..setLocalAiLlmUrl('http://llm.test/generate'),
      content: ContentState(),
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
      localAiWhisperCheck: ({required endpoint, required model}) async {
        controller.dispose();
        return const LocalAiCheckResult(message: 'whisper ok');
      },
      localAiLlmCheck: ({required endpoint, required model}) async {
        llmChecks++;
        return const LocalAiCheckResult(message: 'llm ok');
      },
    );

    await controller.startRecording();
    await pumpEventQueue();

    expect(llmChecks, 0);
    expect(recorder.startRecordingCalls, 0);
  });

  test('dispose during Local AI LLM check cancels before recorder startup',
      () async {
    final recorder = FakeRecorder();
    late HomeController controller;
    controller = buildController(
      settings: SettingsState()
        ..setProvider(AiProviderType.localAi)
        ..setLocalAiWhisperUrl('http://whisper.test/transcribe')
        ..setLocalAiLlmUrl('http://llm.test/generate'),
      content: ContentState(),
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
      localAiWhisperCheck: ({required endpoint, required model}) async =>
          const LocalAiCheckResult(message: 'whisper ok'),
      localAiLlmCheck: ({required endpoint, required model}) async {
        controller.dispose();
        return const LocalAiCheckResult(message: 'llm ok');
      },
    );

    await controller.startRecording();
    await pumpEventQueue();

    expect(recorder.startRecordingCalls, 0);
  });

  test('non-realtime startRecording failure stops acquired recorder', () async {
    final recorder = FakeRecorder(throwOnStart: true);
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState(),
      content: content,
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
    );

    await controller.startRecording();

    expect(recorder.startRecordingCalls, 1);
    expect(recorder.stopRecordingCalls, 1);
    expect(content.isRecording, isFalse);
  });

  test('non-realtime isRecording failure stops acquired recorder', () async {
    final recorder = FakeRecorder(isRecordingResult: false);
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState(),
      content: content,
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
    );

    await controller.startRecording();

    expect(recorder.startRecordingCalls, 1);
    expect(recorder.stopRecordingCalls, 1);
    expect(content.isRecording, isFalse);
  });

  test('non-realtime amplitude setup failure stops acquired recorder',
      () async {
    final recorder = FakeRecorder(throwOnLevelListen: true);
    final content = ContentState();
    final controller = buildController(
      settings: SettingsState(),
      content: content,
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
    );

    await controller.startRecording();

    expect(recorder.startRecordingCalls, 1);
    expect(recorder.stopRecordingCalls, 1);
    expect(content.isRecording, isFalse);
  });

  test('non-realtime post-amplitude failure cancels its subscription',
      () async {
    final recorder = FakeRecorder();
    final content = ThrowingRecordingLogContentState();
    final controller = buildController(
      settings: SettingsState(),
      content: content,
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
    );

    await controller.startRecording();

    expect(recorder.stopRecordingCalls, 1);
    expect(recorder.amplitudeCancelCalls, 1);
    expect(content.isRecording, isFalse);
  });

  test('non-realtime stop failure still cancels amplitude and resets state',
      () async {
    final recorder = FakeRecorder(throwOnStop: true);
    final content = ContentState();
    final errors = <String>[];
    final controller = buildController(
      settings: SettingsState(),
      content: content,
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
      errors: errors,
    );

    await controller.startRecording();
    recorder.emitLevel(0.8);
    await pumpEventQueue();
    expect(controller.levelNotifier.value, 0.8);

    await controller.stopAndTranscribe();

    expect(recorder.amplitudeCancelCalls, 1);
    expect(controller.levelNotifier.value, 0);
    expect(controller.smoothedLevelNotifier.value, 0);
    expect(content.isRecording, isFalse);
    expect(content.isTranscribing, isFalse);
    expect(errors, contains('Transcription failed'));
  });

  test('non-realtime cleanup failures are isolated from state reset', () async {
    final recorder = FakeRecorder(
      throwOnStop: true,
      throwOnAmplitudeCancel: true,
    );
    final content = ContentState();
    final errors = <String>[];
    final controller = buildController(
      settings: SettingsState(),
      content: content,
      recorder: recorder,
      realtimeClient: FakeRealtimeClient(),
      errors: errors,
    );

    await controller.startRecording();
    await controller.stopAndTranscribe();

    expect(recorder.amplitudeCancelCalls, 1);
    expect(content.isRecording, isFalse);
    expect(content.isTranscribing, isFalse);
    expect(errors, contains('Transcription failed'));
  });

  test('realtime finalization rejects starts until summary work is finished',
      () async {
    final recorder = FakeRecorder();
    final content = ContentState()..setOutputMode(OutputMode.summary);
    final client = FakeRealtimeClient(transcript: 'session transcript');
    final provider = PausingSummaryAiProvider();
    final errors = <String>[];
    final controller = buildController(
      settings: SettingsState()
        ..setOpenAiKey('session-key')
        ..setOpenAiRealtime(true),
      content: content,
      recorder: recorder,
      realtimeClient: client,
      aiFactory: FixedAiProviderFactory(provider),
      errors: errors,
    );

    await controller.startRecording();
    final finalization = controller.stopAndTranscribe();
    await provider.summaryEntered.future;

    await controller.startRecording();
    final startsDuringFinalization = recorder.startAudioStreamCalls;

    provider.completeSummary();
    await finalization;
    if (startsDuringFinalization != 1) {
      await controller.stopAndTranscribe();
    }

    expect(startsDuringFinalization, 1);
    expect(errors, contains('Recording is already starting or active.'));

    await controller.startRecording();
    expect(recorder.startAudioStreamCalls, 2);
    expect(content.isRecording, isTrue);
    await controller.stopAndTranscribe();
  });

  test('selected Polish mode processes a recording with its starting prompt',
      () async {
    final settings = SettingsState()
      ..setOpenAiKey('session-key')
      ..setOpenAiRealtime(true)
      ..setDictationPrompt('Original polish rule');
    final content = ClipboardCountingContentState(historyWriter: (_) async {})
      ..setOutputMode(OutputMode.polish);
    final provider = TrackingAiProvider();
    final client = FakeRealtimeClient();
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: client,
      aiFactory: FixedAiProviderFactory(provider),
    );
    addTearDown(() {
      controller.dispose();
      content.dispose();
      settings.dispose();
    });

    await controller.startRecording();
    client.completeTranscript('Spoken sentence');
    settings.setDictationPrompt('Changed during recording');
    await controller.stopAndTranscribe();

    expect(content.sourceTranscriptValue, 'Spoken sentence');
    expect(content.currentTranscriptValue, 'Spoken sentence');
    expect(content.currentPolishValue, 'summary');
    expect(content.history.single.rawTranscript, 'Spoken sentence');
    expect(content.history.single.polish, 'summary');
    expect(content.history.single.mode, OutputMode.polish.name);
    expect(provider.lastSummaryPrompt, 'Original polish rule');
    expect(provider.lastPolish, isTrue);
  });

  test('simultaneous realtime stops share one finalization', () async {
    final persistenceEntered = Completer<void>();
    final allowPersistence = Completer<void>();
    var persistenceWrites = 0;
    final recorder = FakeRecorder();
    final content = ClipboardCountingContentState(
      historyWriter: (encoded) async {
        persistenceWrites++;
        if (!persistenceEntered.isCompleted) persistenceEntered.complete();
        await allowPersistence.future;
      },
    );
    final client = FakeRealtimeClient(transcript: 'session transcript');
    final errors = <String>[];
    final controller = buildController(
      settings: elevenLabsSettings(),
      content: content,
      recorder: recorder,
      realtimeClient: client,
      errors: errors,
    );

    await controller.startRecording();
    final firstStop = controller.stopAndTranscribe();
    final secondStop = controller.stopAndTranscribe();
    var stopCompleted = false;
    unawaited(firstStop.whenComplete(() => stopCompleted = true));
    final sharedFuture = identical(firstStop, secondStop);
    await persistenceEntered.future;
    await pumpEventQueue();
    final completedBeforePersistence = stopCompleted;

    await controller.startRecording();
    final startsDuringPersistence = recorder.startAudioStreamCalls;
    final rejectedDuringPersistence =
        errors.contains('Recording is already starting or active.');

    allowPersistence.complete();
    await Future.wait(<Future<void>>[firstStop, secondStop]);
    if (startsDuringPersistence != 1) {
      await controller.stopAndTranscribe();
    }

    expect(startsDuringPersistence, 1);
    expect(rejectedDuringPersistence, isTrue);
    expect(completedBeforePersistence, isFalse);
    expect(sharedFuture, isTrue);
    expect(client.finishAudioCalls, 1);
    expect(persistenceWrites, 1);
    expect(content.history, hasLength(1));
    expect(content.clipboardWrites, 1);

    await controller.startRecording();
    expect(recorder.startAudioStreamCalls, 2);
    await controller.stopAndTranscribe();
  });

  test('Local AI finalization uses endpoints frozen at recording start',
      () async {
    final settings = SettingsState()
      ..setProvider(AiProviderType.localAi)
      ..setLocalAiLlmUrl('http://original-llm.test/api/generate')
      ..setLocalAiWhisperUrl(
        'http://original-whisper.test/v1/audio/transcriptions',
      );
    final recorder = FakeRecorder(recordingPath: '/tmp/recording.m4a');
    final client = FakeRealtimeClient();
    final factory = TrackingAiProviderFactory();
    final content = ContentState()..setOutputMode(OutputMode.summary);
    final checkedEndpoints = <String>[];
    final controller = buildController(
      settings: settings,
      content: content,
      recorder: recorder,
      realtimeClient: client,
      aiFactory: factory,
      localAiWhisperCheck: ({required endpoint, required model}) async {
        checkedEndpoints.add(endpoint);
        return const LocalAiCheckResult(message: 'whisper ok');
      },
      localAiLlmCheck: ({required endpoint, required model}) async {
        checkedEndpoints.add(endpoint);
        return const LocalAiCheckResult(message: 'llm ok');
      },
    );

    await controller.startRecording();
    settings
      ..setLocalAiLlmUrl('http://changed-llm.test/api/generate')
      ..setLocalAiWhisperUrl(
        'http://changed-whisper.test/v1/audio/transcriptions',
      );
    await controller.stopAndTranscribe();

    expect(
      factory.localAiRoutes,
      isNotEmpty,
    );
    expect(
      factory.localAiRoutes,
      everyElement(
        const (
          'http://original-llm.test/api/generate',
          'http://original-whisper.test/v1/audio/transcriptions',
        ),
      ),
    );
    expect(checkedEndpoints, isNot(contains(contains('changed-'))));
    expect(content.currentSummaryValue, 'summary');
  });
  test('failed speech request clears the progress toast', () async {
    final content = ContentState()..setCurrentTranscript('Read this text');
    final playback = ThrowingPlaybackState();
    final controller = buildController(
      settings: SettingsState()..setOpenAiKey('unit-test-key'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      playback: playback,
    );
    addTearDown(controller.dispose);
    addTearDown(playback.dispose);
    addTearDown(content.dispose);
    var shown = 0;
    var hidden = 0;

    await expectLater(
      controller.togglePlayback(
        tts: TtsService(),
        showProgressToast: (_) => shown++,
        hideProgressToast: () => hidden++,
        replaceProgressToast: (_) {},
        showSuccess: (_) {},
      ),
      throwsStateError,
    );
    expect(shown, 1);
    expect(hidden, 1);
  });

  test('play action sends cleaned transcript and summary to speech playback',
      () async {
    final content = ContentState()..setCurrentTranscript('''#### URL:
[https://example.com/article?token=private](https://example.com/article?token=private)

........................................

#### EXTRACTED TEXT:

> Der Artikeltext.''');
    final playback = CapturingPlaybackState();
    final controller = buildController(
      settings: SettingsState()..setOpenAiKey('unit-test-key'),
      content: content,
      recorder: FakeRecorder(),
      realtimeClient: FakeRealtimeClient(),
      playback: playback,
    );
    addTearDown(controller.dispose);
    addTearDown(playback.dispose);
    addTearDown(content.dispose);

    Future<void> play() => controller.togglePlayback(
          tts: TtsService(),
          showProgressToast: (_) {},
          hideProgressToast: () {},
          replaceProgressToast: (_) {},
          showSuccess: (_) {},
        );

    await play();
    content
      ..setCurrentSummary(
          '## Wichtig\n> [Die Kursseite](https://example.com) hilft.')
      ..setOutputMode(OutputMode.summary);
    await play();

    expect(playback.spokenTexts,
        ['Der Artikeltext.', 'Wichtig Die Kursseite hilft.']);
  });
}

SettingsState elevenLabsSettings({bool realtime = true}) => SettingsState()
  ..setProvider(AiProviderType.elevenLabs)
  ..setElevenLabsKey('session-key')
  ..setElevenLabsRealtime(realtime);

HomeController buildController({
  required SettingsState settings,
  required ContentState content,
  required FakeRecorder recorder,
  required FakeRealtimeClient realtimeClient,
  PlaybackState? playback,
  Future<void> Function(Duration)? waitForRealtimeFinalization,
  List<String>? errors,
  AiProviderFactory? aiFactory,
  ProviderConsentService? consent,
  Future<LocalAiCheckResult> Function({
    required String endpoint,
    required String model,
  })? localAiWhisperCheck,
  Future<LocalAiCheckResult> Function({
    required String endpoint,
    required String model,
  })? localAiLlmCheck,
}) {
  return HomeController(
    settings: settings,
    content: content,
    playback: playback ?? PlaybackState(),
    recorder: recorder,
    aiFactory: aiFactory ??
        AiProviderFactory(
          whisper: WhisperService(),
          gemini: GeminiService(),
          summary: SummaryService(),
          translation: TranslationService(),
          image: ImageService(),
          xaiSpeech: XaiSpeechService(),
        ),
    consent: consent,
    showError: (message) => errors?.add(message),
    showSuccess: (_) {},
    realtimeClientFactory: (_) => realtimeClient,
    waitForRealtimeFinalization: waitForRealtimeFinalization ?? (_) async {},
    localAiWhisperCheck: localAiWhisperCheck,
    localAiLlmCheck: localAiLlmCheck,
  );
}

class FakeRecorder extends RecorderService {
  FakeRecorder({
    this.pauseAudioStreamStartup = false,
    this.throwOnAudioCancel = false,
    this.throwOnStop = false,
    this.throwOnStart = false,
    this.throwOnLevelListen = false,
    this.throwOnAmplitudeCancel = false,
    this.isRecordingResult,
    this.recordingPath,
  }) {
    _levels = StreamController<double>.broadcast(
      onCancel: () => amplitudeCancelCalls++,
    );
  }

  final bool pauseAudioStreamStartup;
  final bool throwOnAudioCancel;
  final bool throwOnStop;
  final bool throwOnStart;
  final bool throwOnLevelListen;
  final bool throwOnAmplitudeCancel;
  final bool? isRecordingResult;
  final String? recordingPath;
  final StreamController<List<int>> _audio =
      StreamController<List<int>>.broadcast();
  late final StreamController<double> _levels;
  final Completer<void> audioStreamStartupEntered = Completer<void>();
  final Completer<void> _allowAudioStreamStartup = Completer<void>();
  bool isStreaming = false;
  int startAudioStreamCalls = 0;
  int startRecordingCalls = 0;
  int stopRecordingCalls = 0;
  int amplitudeCancelCalls = 0;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> isRecording() async => isRecordingResult ?? isStreaming;

  @override
  Future<String?> startRecording() async {
    startRecordingCalls++;
    if (throwOnStart) throw StateError('start');
    isStreaming = true;
    return null;
  }

  @override
  Future<Stream<List<int>>?> startAudioStream({int sampleRate = 24000}) async {
    startAudioStreamCalls++;
    if (!audioStreamStartupEntered.isCompleted) {
      audioStreamStartupEntered.complete();
    }
    if (pauseAudioStreamStartup) await _allowAudioStreamStartup.future;
    isStreaming = true;
    return throwOnAudioCancel
        ? CancelThrowingStream<List<int>>(_audio.stream)
        : _audio.stream;
  }

  void completeAudioStreamStartup() {
    if (!_allowAudioStreamStartup.isCompleted) {
      _allowAudioStreamStartup.complete();
    }
  }

  void emitAudio(List<int> chunk) => _audio.add(chunk);

  void emitLevel(double level) => _levels.add(level);

  @override
  Stream<double> levelStream({
    Duration interval = const Duration(milliseconds: 120),
  }) =>
      throwOnLevelListen
          ? ThrowingListenStream<double>()
          : throwOnAmplitudeCancel
              ? CancelThrowingStream<double>(_levels.stream)
              : _levels.stream;

  @override
  Future<String?> stopRecording() async {
    stopRecordingCalls++;
    if (throwOnStop) throw StateError('stop');
    isStreaming = false;
    return recordingPath;
  }
}

class ThrowingListenStream<T> extends Stream<T> {
  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    throw StateError('listen');
  }
}

class ThrowingRecordingLogContentState extends ContentState {
  @override
  void appendLogLine(String line) {
    if (line == '🎙️ Recording started...') {
      throw StateError('recording log');
    }
    super.appendLogLine(line);
  }
}

class ClipboardCountingContentState extends ContentState {
  ClipboardCountingContentState({super.historyWriter});

  int clipboardWrites = 0;

  @override
  Future<void> addToClipboard(String text) async {
    clipboardWrites++;
  }
}

class FakeRealtimeClient implements RealtimeTranscriptionClient {
  FakeRealtimeClient({
    this.transcript = '',
    this.pauseConnect = false,
    this.throwOnFinishAudio = false,
    this.throwOnClose = false,
  });

  final String transcript;
  final bool pauseConnect;
  final bool throwOnFinishAudio;
  final bool throwOnClose;
  VoidCallback? _onDisconnected;
  final List<List<int>> sentChunks = <List<int>>[];
  final Completer<void> connectEntered = Completer<void>();
  final Completer<void> _allowConnect = Completer<void>();
  int connectCalls = 0;
  int finishAudioCalls = 0;
  int closeCalls = 0;
  String? lastModel;
  String? lastTargetLanguageCode;
  ValueChanged<String>? _onTranscriptCompleted;

  @override
  Future<void> connect({
    required String apiKey,
    required String model,
    required String targetLanguageCode,
    required ValueChanged<String> onTranscriptDelta,
    required ValueChanged<String> onTranscriptCompleted,
    required ValueChanged<String> onError,
    required VoidCallback onConnected,
    required VoidCallback onDisconnected,
  }) async {
    connectCalls++;
    lastModel = model;
    lastTargetLanguageCode = targetLanguageCode;
    _onTranscriptCompleted = onTranscriptCompleted;
    if (!connectEntered.isCompleted) connectEntered.complete();
    if (pauseConnect) await _allowConnect.future;
    _onDisconnected = onDisconnected;
    onConnected();
    if (transcript.isNotEmpty) onTranscriptCompleted(transcript);
  }

  void completeTranscript(String text) => _onTranscriptCompleted?.call(text);

  void completeConnect() {
    if (!_allowConnect.isCompleted) _allowConnect.complete();
  }

  void disconnect() => _onDisconnected?.call();

  @override
  void sendAudioChunk(List<int> chunk) => sentChunks.add(List<int>.from(chunk));

  @override
  Future<void> finishAudio() async {
    finishAudioCalls++;
    if (throwOnFinishAudio) throw StateError('finishAudio');
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (throwOnClose) throw StateError('close');
  }
}

class PausingPlaybackState extends PlaybackState {
  final Completer<void> stopEntered = Completer<void>();
  final Completer<void> _allowStop = Completer<void>();

  @override
  bool get isPlaying => true;

  @override
  Future<void> stopAudio() async {
    if (!stopEntered.isCompleted) stopEntered.complete();
    await _allowStop.future;
  }

  void completeStop() {
    if (!_allowStop.isCompleted) _allowStop.complete();
  }
}

class ThrowingPlaybackState extends PlaybackState {
  @override
  Future<void> playSummary({
    required TtsService tts,
    required String text,
    required AiProviderType provider,
    required String activeApiKey,
    String openAiVoice = 'alloy',
    String geminiVoice = 'Zephyr',
    String xaiVoice = 'eve',
    String elevenLabsVoice = AiModelConfig.elevenLabsTtsVoice,
    String languageCode = 'en',
  }) async {
    throw StateError('speech failed');
  }
}

class CapturingPlaybackState extends PlaybackState {
  final List<String> spokenTexts = [];

  @override
  Future<void> playSummary({
    required TtsService tts,
    required String text,
    required AiProviderType provider,
    required String activeApiKey,
    String openAiVoice = 'alloy',
    String geminiVoice = 'Zephyr',
    String xaiVoice = 'eve',
    String elevenLabsVoice = AiModelConfig.elevenLabsTtsVoice,
    String languageCode = 'en',
  }) async {
    spokenTexts.add(text);
  }
}

class CancelThrowingStream<T> extends Stream<T> {
  CancelThrowingStream(this.inner);

  final Stream<T> inner;

  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return CancelThrowingSubscription<T>(
      inner.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      ),
    );
  }
}

class CancelThrowingSubscription<T> implements StreamSubscription<T> {
  CancelThrowingSubscription(this.inner);

  final StreamSubscription<T> inner;

  @override
  Future<void> cancel() async {
    await inner.cancel();
    throw StateError('cancel');
  }

  @override
  void onData(void Function(T data)? handleData) => inner.onData(handleData);

  @override
  void onError(Function? handleError) => inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => inner.pause(resumeSignal);

  @override
  void resume() => inner.resume();

  @override
  bool get isPaused => inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => inner.asFuture<E>(futureValue);
}

class TrackingAiProviderFactory extends AiProviderFactory {
  TrackingAiProviderFactory()
      : super(
          whisper: WhisperService(),
          gemini: GeminiService(),
          summary: SummaryService(),
          translation: TranslationService(),
          image: ImageService(),
          xaiSpeech: XaiSpeechService(),
        );

  final List<(String, String)> localAiRoutes = <(String, String)>[];

  @override
  AiProvider create(
    AiProviderType provider, {
    SettingsState? settings,
    String? localAiLlmUrl,
    String? localAiWhisperUrl,
  }) {
    if (provider == AiProviderType.localAi) {
      localAiRoutes.add((localAiLlmUrl!, localAiWhisperUrl!));
      return TrackingAiProvider();
    }
    return super.create(
      provider,
      settings: settings,
      localAiLlmUrl: localAiLlmUrl,
      localAiWhisperUrl: localAiWhisperUrl,
    );
  }
}

class TrackingAiProvider implements AiProvider {
  TrackingAiProvider();

  String? lastTranscribeModel;
  String? lastSummaryPrompt;
  bool? lastPolish;

  @override
  Future<String> transcribe({
    required String apiKey,
    required String filePath,
    required String fileName,
    required String mimeType,
    required String model,
  }) async {
    lastTranscribeModel = model;
    return 'transcript';
  }

  @override
  Future<String> translate({
    required String apiKey,
    required String text,
    required String targetLanguageCode,
    required String model,
    String? reasoningEffort,
  }) async =>
      text;

  @override
  Future<String> summarize({
    required String apiKey,
    required String text,
    required String model,
    required String targetLanguageCode,
    String? summaryPrompt,
    bool polish = false,
    String? reasoningEffort,
  }) async {
    lastSummaryPrompt = summaryPrompt;
    lastPolish = polish;
    return 'summary';
  }

  @override
  Future<Uint8List> generateImage({
    required String apiKey,
    required String prompt,
    required String model,
  }) =>
      throw UnimplementedError();
}

class PausingPolishAiProvider extends TrackingAiProvider {
  final summaryEntered = Completer<void>();
  final _allowSummary = Completer<void>();

  void completeSummary() => _allowSummary.complete();

  @override
  Future<String> summarize({
    required String apiKey,
    required String text,
    required String model,
    required String targetLanguageCode,
    String? summaryPrompt,
    bool polish = false,
    String? reasoningEffort,
  }) async {
    summaryEntered.complete();
    await _allowSummary.future;
    return 'stale result';
  }
}

class PausingTranslationAiProvider extends TrackingAiProvider {
  final translationEntered = Completer<void>();
  final _allowTranslation = Completer<void>();

  void completeTranslation() => _allowTranslation.complete();

  @override
  Future<String> translate({
    required String apiKey,
    required String text,
    required String targetLanguageCode,
    required String model,
    String? reasoningEffort,
  }) async {
    translationEntered.complete();
    await _allowTranslation.future;
    return 'Translated note';
  }
}

class SequencedTranslationAiProvider extends TrackingAiProvider {
  final firstEntered = Completer<void>();
  final secondEntered = Completer<void>();
  final _first = Completer<String>();
  final _second = Completer<String>();
  int _calls = 0;

  void completeFirst() => _first.complete('First translation');
  void completeSecond() => _second.complete('Second translation');

  @override
  Future<String> translate({
    required String apiKey,
    required String text,
    required String targetLanguageCode,
    required String model,
    String? reasoningEffort,
  }) {
    _calls++;
    if (_calls == 1) {
      firstEntered.complete();
      return _first.future;
    }
    secondEntered.complete();
    return _second.future;
  }
}

class FixedAiProviderFactory extends AiProviderFactory {
  FixedAiProviderFactory(this.provider)
      : super(
          whisper: WhisperService(),
          gemini: GeminiService(),
          summary: SummaryService(),
          translation: TranslationService(),
          image: ImageService(),
          xaiSpeech: XaiSpeechService(),
        );

  final AiProvider provider;

  @override
  AiProvider create(
    AiProviderType providerType, {
    SettingsState? settings,
    String? localAiLlmUrl,
    String? localAiWhisperUrl,
  }) =>
      provider;
}

class PausingSummaryAiProvider implements AiProvider {
  final Completer<void> summaryEntered = Completer<void>();
  final Completer<void> _allowSummary = Completer<void>();

  void completeSummary() {
    if (!_allowSummary.isCompleted) _allowSummary.complete();
  }

  @override
  Future<String> transcribe({
    required String apiKey,
    required String filePath,
    required String fileName,
    required String mimeType,
    required String model,
  }) async =>
      'session transcript';

  @override
  Future<String> translate({
    required String apiKey,
    required String text,
    required String targetLanguageCode,
    required String model,
    String? reasoningEffort,
  }) async =>
      text;

  @override
  Future<String> summarize({
    required String apiKey,
    required String text,
    required String model,
    required String targetLanguageCode,
    String? summaryPrompt,
    bool polish = false,
    String? reasoningEffort,
  }) async {
    if (!summaryEntered.isCompleted) summaryEntered.complete();
    await _allowSummary.future;
    return 'session summary';
  }

  @override
  Future<Uint8List> generateImage({
    required String apiKey,
    required String prompt,
    required String model,
  }) =>
      throw UnimplementedError();
}
