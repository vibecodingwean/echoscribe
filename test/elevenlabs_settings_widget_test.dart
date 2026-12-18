import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/pages/settings_page.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const floatingChannel =
      MethodChannel('com.echoscribe.app/floating_dictation');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(floatingChannel, (call) async {
      if (call.method == 'getStatus') {
        return <String, dynamic>{
          'isAndroid': false,
          'microphoneGranted': false,
          'overlayGranted': false,
          'accessibilityEnabled': false,
          'configReady': false,
          'enabled': true,
          'provider': '',
        };
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(floatingChannel, null);
  });

  testWidgets('provider selector exposes ElevenLabs as a first-class option',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ProviderSelectorCard(
              selectedProvider: AiProviderType.openai,
              onProviderSelected: (_) async {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('Gemini'), findsOneWidget);
    expect(find.text('Claude (no-audio) 🦀'), findsOneWidget);
    expect(find.text('Grok'), findsOneWidget);
    expect(find.text('Local AI'), findsOneWidget);
    expect(find.text('ElevenLabs (STT + TTS)'), findsOneWidget);
  });

  testWidgets('ElevenLabs key is only shown for the ElevenLabs provider',
      (tester) async {
    final openAi = SettingsState()..setProvider(AiProviderType.openai);
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settings: openAi)),
    );
    await tester.pump();
    expect(find.text('ElevenLabs API Key (STT + TTS)'), findsNothing);
    expect(find.text('TTS Voice ID'), findsNothing);

    final elevenLabs = SettingsState()..setProvider(AiProviderType.elevenLabs);
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settings: elevenLabs)),
    );
    await tester.pump();
    expect(
      find.text('ElevenLabs API Key (STT + TTS)'),
      findsOneWidget,
    );
    expect(find.text('TTS Voice ID'), findsOneWidget);
    expect(find.text('vChnJZ1Cu89g2XXumPfT'), findsOneWidget);
    expect(find.text('Voice Library'), findsOneWidget);
    expect(find.text('Pro'), findsNothing);
    expect(find.text('Realtime'), findsOneWidget);
    expect(
      find.textContaining('Realtime uses Scribe v2 Realtime'),
      findsOneWidget,
    );
  });

  testWidgets('Floating Dictation has a separate two-stage settings tab',
      (tester) async {
    final settings = SettingsState()
      ..setProvider(AiProviderType.anthropic)
      ..setFloatingSttProvider(AiProviderType.elevenLabs)
      ..setFloatingLlmProvider(AiProviderType.anthropic)
      ..setFloatingPostprocessEnabled(false);
    await tester
        .pumpWidget(MaterialApp(home: SettingsPage(settings: settings)));
    await tester.pump();
    await tester.tap(find.widgetWithText(Tab, 'Polish & Floating Dictation'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('1 · Transcribe speech'), findsOneWidget);
    expect(find.text('2 · Improve text (optional)'), findsOneWidget);
    expect(find.textContaining('No text provider or prompt is used'),
        findsOneWidget);
    expect(find.text('Dictation text prompt'), findsOneWidget);
    expect(find.text('Review ElevenLabs audio sharing'), findsOneWidget);
    expect(find.text('Review Claude text sharing'), findsNothing);
    await tester.ensureVisible(find.text('Apply a text prompt'));
    await tester.tap(find.text('Apply a text prompt'));
    await tester.pump();
    expect(settings.floatingPostprocessEnabled, isTrue);
    expect(find.text('Dictation text prompt'), findsOneWidget);
    expect(find.text('Review Claude text sharing'), findsOneWidget);
    expect(settings.floatingSttProvider, AiProviderType.elevenLabs);
    expect(settings.floatingLlmProvider, AiProviderType.anthropic);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('Polish prompt is editable on iOS without floating access',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final settings = SettingsState()..setFloatingDictationEnabled(false);
      await tester
          .pumpWidget(MaterialApp(home: SettingsPage(settings: settings)));
      await tester.pump();
      await tester.tap(find.widgetWithText(Tab, 'Polish'));
      await tester.pumpAndSettle();
      expect(find.text('Dictation text prompt'), findsOneWidget);
      expect(find.text('Show floating microphone'), findsNothing);
      await tester.tap(find.text('Dictation text prompt'));
      await tester.pumpAndSettle();
      expect(find.text('Polish prompt'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Floating readiness identifies a missing text provider key',
      (tester) async {
    final settings = SettingsState()
      ..setFloatingDictationEnabled(true)
      ..setFloatingSttProvider(AiProviderType.elevenLabs)
      ..setElevenLabsKey('test-speech-key')
      ..setFloatingLlmProvider(AiProviderType.anthropic)
      ..setFloatingPostprocessEnabled(true);
    await tester
        .pumpWidget(MaterialApp(home: SettingsPage(settings: settings)));
    await tester.pump();
    await tester.tap(find.widgetWithText(Tab, 'Polish & Floating Dictation'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('Dictation ready'));
    await tester.tap(find.text('Dictation ready'));
    await tester.pump();
    expect(find.text('Add the Claude text API key in App settings'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });
}
