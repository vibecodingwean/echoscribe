import 'dart:async';

import 'package:echoscribe/models/app_exception.dart';
import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/services/ai/ai_provider.dart';
import 'package:echoscribe/services/ai/consent_aware_provider.dart';
import 'package:echoscribe/services/provider_consent_service.dart';
import 'package:echoscribe/services/tts_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:echoscribe/services/openai_realtime_speech.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('a denied first request never reaches the provider', () async {
    final delegate = _CountingProvider();
    final consent =
        ProviderConsentService(requestPermission: (_) async => false);
    final provider = ConsentAwareProvider(
      provider: AiProviderType.openai,
      delegate: delegate,
      consent: consent,
    );

    await expectLater(
      provider.summarize(
        apiKey: 'test-key',
        text: 'private text',
        model: 'test-model',
        targetLanguageCode: 'en',
      ),
      throwsA(isA<AppException>()),
    );
    expect(delegate.calls, 0);
    expect(await consent.hasGrant(AiProviderType.openai, use: AiDataUse.text),
        isFalse);
  });

  test('Polish consent names the rewrite action and selected provider',
      () async {
    ProviderConsentRequest? disclosure;
    final provider = ConsentAwareProvider(
      provider: AiProviderType.openai,
      delegate: _CountingProvider(),
      consent: ProviderConsentService(requestPermission: (request) async {
        disclosure = request;
        return true;
      }),
    );
    await provider.summarize(
      apiKey: 'test-key',
      text: 'dictated text',
      model: 'test-model',
      targetLanguageCode: 'auto',
      summaryPrompt: 'Rewrite politely',
      polish: true,
    );
    expect(disclosure?.provider, AiProviderType.openai);
    expect(disclosure?.dataType, contains('dictated transcript'));
    expect(disclosure?.purpose, 'polishing dictated text');
  });

  test('denied speech generation opens no speech connection', () async {
    var requests = 0;
    final service = TtsService(
      openAiSpeech: OpenAiRealtimeSpeech(
        connector: (url, {headers, customClient}) async {
          requests++;
          throw StateError('Unexpected speech connection');
        },
      ),
      consent: ProviderConsentService(requestPermission: (_) async => false),
    );

    await expectLater(
      service.generateSpeechOpenAI(apiKey: 'test-key', text: 'private text'),
      throwsA(isA<AppException>()),
    );
    expect(requests, 0);
  });

  test('grant persists per provider and withdrawal blocks future requests',
      () async {
    var prompts = 0;
    final consent = ProviderConsentService(
      requestPermission: (_) async {
        prompts++;
        return true;
      },
    );
    await consent.ensure(
      AiProviderType.openai,
      use: AiDataUse.text,
      dataType: 'text',
      purpose: 'summary',
    );
    final restarted = ProviderConsentService(
      requestPermission: (_) async {
        prompts++;
        return true;
      },
    );
    await restarted.ensure(
      AiProviderType.openai,
      use: AiDataUse.text,
      dataType: 'text',
      purpose: 'summary',
    );
    expect(prompts, 1);
    expect(await restarted.hasGrant(AiProviderType.gemini, use: AiDataUse.text),
        isFalse);

    await restarted.revoke(AiProviderType.openai);
    expect(restarted.canTransferNow(AiProviderType.openai, use: AiDataUse.text),
        isFalse);
    expect(await restarted.hasGrant(AiProviderType.openai, use: AiDataUse.text),
        isFalse);
  });

  test('audio permission does not authorize text, image or speech', () async {
    final requests = <AiDataUse>[];
    final consent = ProviderConsentService(
      requestPermission: (request) async {
        requests.add(request.use);
        return request.use == AiDataUse.fileAudio;
      },
    );
    await consent.ensure(AiProviderType.openai,
        use: AiDataUse.fileAudio,
        dataType: 'audio file',
        purpose: 'transcription');
    expect(
        await consent.hasGrant(AiProviderType.openai, use: AiDataUse.fileAudio),
        isTrue);
    for (final use in [AiDataUse.text, AiDataUse.image, AiDataUse.speech]) {
      expect(await consent.hasGrant(AiProviderType.openai, use: use), isFalse);
      await expectLater(
        consent.ensure(AiProviderType.openai,
            use: use, dataType: 'private content', purpose: 'another action'),
        throwsA(isA<AppException>()),
      );
    }
    expect(requests, [
      AiDataUse.fileAudio,
      AiDataUse.text,
      AiDataUse.image,
      AiDataUse.speech
    ]);
  });

  testWidgets('Android names the recipient and action before any grant',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final consent = ProviderConsentService();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: consent.navigatorKey,
      home: const Scaffold(body: SizedBox()),
    ));
    final request = consent.ensure(AiProviderType.openai,
        use: AiDataUse.fileAudio,
        dataType: 'an imported audio file and its filename',
        purpose: 'transcription');
    final denied = expectLater(request, throwsA(isA<AppException>()));
    await tester.pumpAndSettle();
    expect(find.textContaining('OpenAI (api.openai.com)'), findsOneWidget);
    expect(find.textContaining('an imported audio file'), findsOneWidget);
    expect(find.text('Privacy policy'), findsOneWidget);
    expect(
        await consent.hasGrant(AiProviderType.openai, use: AiDataUse.fileAudio),
        isFalse);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await denied;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('review of a saved grant opens, and Close preserves it',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({
      'ai_provider_consent_v2_openai_fileAudio': '2',
    });
    final consent = ProviderConsentService();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: consent.navigatorKey,
      home: const Scaffold(body: SizedBox()),
    ));

    final review = consent.review(AiProviderType.openai,
        use: AiDataUse.fileAudio,
        dataType: 'recorded audio files and filenames',
        purpose: 'keyboard dictation transcription');
    await tester.pumpAndSettle();
    expect(find.text('Review AI sharing permission'), findsOneWidget);
    expect(find.textContaining('Current permission: Allowed for audio files'),
        findsOneWidget);
    expect(find.textContaining('OpenAI (api.openai.com)'), findsOneWidget);
    expect(find.textContaining('keyboard dictation transcription'),
        findsOneWidget);
    expect(find.textContaining('Reviewing does not send data'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await review;
    expect(
        await consent.hasGrant(AiProviderType.openai, use: AiDataUse.fileAudio),
        isTrue);

    final reviewAgain = consent.review(AiProviderType.openai,
        use: AiDataUse.fileAudio,
        dataType: 'recorded audio files and filenames',
        purpose: 'keyboard dictation transcription');
    await tester.pumpAndSettle();
    expect(find.text('Review AI sharing permission'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await reviewAgain;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('explicit review withdrawal removes every use for one provider',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({
      'ai_provider_consent_v2_openai_fileAudio': '2',
      'ai_provider_consent_v2_openai_text': '2',
      'ai_provider_consent_v2_gemini_text': '2:gemini-adult-paid-2026-03',
    });
    final consent = ProviderConsentService();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: consent.navigatorKey,
      home: const Scaffold(body: SizedBox()),
    ));
    final review = consent.review(AiProviderType.openai,
        use: AiDataUse.fileAudio,
        dataType: 'recorded audio',
        purpose: 'dictation');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Withdraw all GPT permissions'));
    await tester.pumpAndSettle();
    await review;
    expect(
        await consent.hasGrant(AiProviderType.openai, use: AiDataUse.fileAudio),
        isFalse);
    expect(await consent.hasGrant(AiProviderType.openai, use: AiDataUse.text),
        isFalse);
    expect(await consent.hasGrant(AiProviderType.gemini, use: AiDataUse.text),
        isTrue);
    expect(
        consent.canTransferNow(AiProviderType.openai, use: AiDataUse.fileAudio),
        isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('ElevenLabs consent discloses model-improvement account control',
      (tester) async {
    final consent = ProviderConsentService();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: consent.navigatorKey,
      home: const Scaffold(body: SizedBox()),
    ));
    final request = consent.ensure(AiProviderType.elevenLabs,
        use: AiDataUse.speech,
        dataType: 'transcript text',
        purpose: 'speech generation');
    final denied = expectLater(request, throwsA(isA<AppException>()));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Improve the models for everyone'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await denied;
    debugDefaultTargetPlatformOverride = null;
  });

  test('withdrawal invalidates an approval dialog already open', () async {
    final decision = Completer<bool>();
    final consent = ProviderConsentService(
      requestPermission: (_) => decision.future,
    );
    final request = consent.ensure(
      AiProviderType.gemini,
      use: AiDataUse.fileAudio,
      dataType: 'audio',
      purpose: 'transcription',
    );
    await Future<void>.delayed(Duration.zero);
    await consent.revoke(AiProviderType.gemini);
    decision.complete(true);
    await expectLater(request, throwsA(isA<AppException>()));
    expect(
        await consent.hasGrant(AiProviderType.gemini, use: AiDataUse.fileAudio),
        isFalse);
    expect(
        consent.canTransferNow(AiProviderType.gemini, use: AiDataUse.fileAudio),
        isFalse);
  });

  test('failed persisted withdrawal reports error and blocks current session',
      () async {
    final preferences = _FailingRemovalPreferences();
    final consent = ProviderConsentService(
      preferences: () async => preferences,
      requestPermission: (_) async => true,
    );
    await consent.ensure(AiProviderType.openai,
        use: AiDataUse.text, dataType: 'text', purpose: 'summary');
    expect(consent.canTransferNow(AiProviderType.openai, use: AiDataUse.text),
        isTrue);

    await expectLater(
      consent.revoke(AiProviderType.openai),
      throwsA(isA<AppException>()),
    );
    expect(consent.canTransferNow(AiProviderType.openai, use: AiDataUse.text),
        isFalse);
    expect(await consent.hasGrant(AiProviderType.openai, use: AiDataUse.text),
        isFalse);
    final restarted = ProviderConsentService(
      preferences: () async => preferences,
      requestPermission: (_) async => false,
    );
    expect(await restarted.hasGrant(AiProviderType.openai, use: AiDataUse.text),
        isTrue);
  });

  test('changing the Local AI destination requires renewed permission',
      () async {
    var prompts = 0;
    final consent = ProviderConsentService(
      requestPermission: (_) async {
        prompts++;
        return true;
      },
    );
    await consent.ensure(AiProviderType.localAi,
        use: AiDataUse.text,
        dataType: 'text',
        purpose: 'summary',
        localEndpoint: 'https://a.test');
    expect(
      await consent.hasGrant(AiProviderType.localAi,
          use: AiDataUse.text, localEndpoint: 'https://b.test'),
      isFalse,
    );
    await consent.ensure(AiProviderType.localAi,
        use: AiDataUse.text,
        dataType: 'text',
        purpose: 'summary',
        localEndpoint: 'https://b.test');
    expect(prompts, 2);
  });

  testWidgets('Gemini requires adult and paid-service confirmation on iOS',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'ai_provider_consent_v1_gemini': '1:gemini-adult-paid-2026-03',
    });
    final consent = ProviderConsentService();
    expect(await consent.hasGrant(AiProviderType.gemini, use: AiDataUse.text),
        isFalse);

    await tester.pumpWidget(MaterialApp(
      navigatorKey: consent.navigatorKey,
      home: const Scaffold(body: SizedBox()),
    ));
    final request = consent.ensure(
      AiProviderType.gemini,
      use: AiDataUse.text,
      dataType: 'text',
      purpose: 'summary',
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('18 or older'), findsOneWidget);
    expect(find.textContaining('Paid Services'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(
              FilledButton,
              'Allow & remember',
            ))
            .onPressed,
        isNull);

    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(
              FilledButton,
              'Allow & remember',
            ))
            .onPressed,
        isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, 'Allow & remember'));
    await tester.pumpAndSettle();
    await request;
    expect(await consent.hasGrant(AiProviderType.gemini, use: AiDataUse.text),
        isTrue);
    debugDefaultTargetPlatformOverride = null;
  });
}

class _CountingProvider implements AiProvider {
  int calls = 0;

  @override
  Future<String> summarize(
      {required String apiKey,
      required String text,
      required String model,
      required String targetLanguageCode,
      String? summaryPrompt,
      bool polish = false,
      String? reasoningEffort}) async {
    calls++;
    return 'summary';
  }

  @override
  Future<String> translate(
      {required String apiKey,
      required String text,
      required String targetLanguageCode,
      required String model,
      String? reasoningEffort}) async {
    calls++;
    return 'translation';
  }

  @override
  Future<String> transcribe(
      {required String apiKey,
      required String filePath,
      required String fileName,
      required String mimeType,
      required String model}) async {
    calls++;
    return 'transcript';
  }

  @override
  Future<Uint8List> generateImage(
      {required String apiKey,
      required String prompt,
      required String model}) async {
    calls++;
    return Uint8List(0);
  }
}

class _FailingRemovalPreferences implements SharedPreferences {
  final Map<String, String> values = {};

  @override
  String? getString(String key) => values[key];

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
