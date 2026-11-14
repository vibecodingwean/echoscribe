import "dart:async";
import "package:flutter/material.dart";
import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:share_handler/share_handler.dart";

import "package:echoscribe/services/service_locator.dart";
import "package:echoscribe/services/debug_console.dart";
import "package:echoscribe/services/keyboard_ime_service.dart";
import "package:echoscribe/services/floating_dictation_service.dart";
import "package:echoscribe/services/url_handler.dart";

import "package:echoscribe/state/settings_state.dart";
import "package:echoscribe/state/content_state.dart";
import "package:echoscribe/state/playback_state.dart";

import "package:echoscribe/pages/history_page.dart";
import "package:echoscribe/pages/settings_page.dart";

import "package:echoscribe/config/whats_new.dart";
import "package:echoscribe/controllers/home_controller.dart";
import "package:echoscribe/controllers/share_intent_controller.dart";
import "package:echoscribe/services/launch_overlay_policy.dart";
import "package:echoscribe/widgets/whats_new_dialog.dart";

import "package:echoscribe/widgets/home/recording_controls.dart";
import "package:echoscribe/widgets/home/share_content_sheet.dart";
import "package:echoscribe/widgets/home/transcription_panel.dart";
import "package:echoscribe/models/enums.dart";
import "package:echoscribe/models/recording_session.dart";

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _sl = ServiceLocator();

  final SettingsState _settings = SettingsState();
  final ContentState _content = ContentState();
  final PlaybackState _playback = PlaybackState();

  bool _isLoading = true;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _progressSnack;
  final ValueNotifier<String> _progressText = ValueNotifier('');

  final ShareHandlerPlatform _shareHandler = ShareHandlerPlatform.instance;

  late final HomeController _controller;
  late final ShareIntentController _shareIntentController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _controller = HomeController(
      settings: _settings,
      content: _content,
      playback: _playback,
      recorder: _sl.recorder,
      aiFactory: _sl.aiProviderFactory,
      consent: _sl.providerConsent,
      showError: _showError,
      showSuccess: _showSuccess,
    );

    DebugConsole.configure(
      isEnabled: () => _settings.debugMode,
      println: (line) => _content.appendLogLine(line),
    );

    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressText.dispose();
    _controller.dispose();
    _sl.recorder.dispose();
    _settings.dispose();
    _content.dispose();
    _playback.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      unawaited(_stopRecordingOnBackground());
    }
  }

  Future<void> _stopRecordingOnBackground() async {
    try {
      await _controller.stopRecordingForAppInactivity();
    } catch (error) {
      debugPrint(
          'Could not finalize recording after app backgrounding: $error');
    }
  }

  Future<void> _bootstrap() async {
    await _initializeFromStorage();
    await _content.loadHistory();
    final hasInitialShare = await _initShareHandling();
    if (mounted) {
      setState(() {
        _isLoading = false;
      });
    }
    unawaited(KeyboardImeService.syncSettings(_settings));
    unawaited(FloatingDictationService.syncSettings(_settings));
    if (mounted) {
      await _maybeShowLaunchOverlay(hasInitialShare);
    }
  }

  Future<void> _initializeFromStorage() async {
    try {
      final secure = _sl.secureStorage;
      var provider = await secure.readProvider();
      final open = await secure.readOpenAiKey();
      final gem = await secure.readGeminiKey();
      final ant = await secure.readAnthropicKey();
      final prompt = await secure.readSummaryPrompt();
      final urlPrompt = await secure.readUrlSummaryPrompt();
      final dictationPrompt = await secure.readDictationPrompt();
      final targetLanguageCode = await secure.readTargetLanguageCode();
      final dbg = await secure.readDebugMode();
      final openAiPro = await secure.readOpenAiPro();
      final openAiRealtime = await secure.readOpenAiRealtime();
      final elevenLabsKey = await secure.readElevenLabsKey();
      final elevenLabsVoiceId = await secure.readElevenLabsVoiceId();
      final elevenLabsRealtime = await secure.readElevenLabsRealtime();
      final geminiRealtime = await secure.readGeminiRealtime();
      final geminiPro = await secure.readGeminiPro();
      final anthropicPro = await secure.readAnthropicPro();
      final xai = await secure.readXaiKey();
      final xaiPro = await secure.readXaiPro();
      final localAiLlmUrl = await secure.readLocalAiLlmUrl();
      final localAiLlmModel = await secure.readLocalAiLlmModel();
      final localAiWhisperUrl = await secure.readLocalAiWhisperUrl();
      final localAiWhisperModel = await secure.readLocalAiWhisperModel();
      final appFetchUrl = await secure.readAppFetchUrl();
      final floatingDictationEnabled =
          await secure.readFloatingDictationEnabled();
      final floatingSttProvider = await secure.readFloatingSttProvider();
      final floatingLlmProvider = await secure.readFloatingLlmProvider();
      final floatingPostprocessEnabled =
          await secure.readFloatingPostprocessEnabled();
      final voiceMode = await secure.readVoiceMode();
      final storedLayout = await secure.readKeyboardLayout();
      final autocorrectEnabled = await secure.readAutocorrectEnabled();
      final autoCapitalizeEnabled = await secure.readAutoCapitalizeEnabled();
      final hapticFeedbackEnabled = await secure.readHapticFeedbackEnabled();
      final soundFeedbackEnabled = await secure.readSoundFeedbackEnabled();
      final opticalFeedbackEnabled = await secure.readOpticalFeedbackEnabled();
      final customTones = await secure.readCustomTones();
      final customGrammar = await secure.readCustomGrammar();
      final customAssistants = await secure.readCustomAssistants();
      final lastIntent = await secure.readLastSharedIntentId();

      _settings.setProvider(provider);
      if (open.isNotEmpty) _settings.setOpenAiKey(open);
      if (gem.isNotEmpty) _settings.setGeminiKey(gem);
      if (ant.isNotEmpty) _settings.setAnthropicKey(ant);
      if (xai.isNotEmpty) _settings.setXaiKey(xai);
      if (elevenLabsKey.isNotEmpty) {
        _settings.setElevenLabsKey(elevenLabsKey);
      }
      if (elevenLabsVoiceId.isNotEmpty) {
        _settings.setElevenLabsVoiceId(elevenLabsVoiceId);
      }
      _settings.setLocalAiLlmUrl(localAiLlmUrl);
      _settings.setLocalAiLlmModel(localAiLlmModel);
      _settings.setLocalAiWhisperUrl(localAiWhisperUrl);
      _settings.setLocalAiWhisperModel(localAiWhisperModel);
      if (prompt.isNotEmpty) _settings.setSummaryPrompt(prompt);
      if (urlPrompt.isNotEmpty) _settings.setUrlSummaryPrompt(urlPrompt);
      if (dictationPrompt.isNotEmpty &&
          !_isLegacyDefaultDictationPrompt(dictationPrompt)) {
        _settings.setDictationPrompt(dictationPrompt);
      }
      _settings.setTargetLanguageCode(targetLanguageCode);
      _settings.setDebugMode(dbg);
      _settings.setOpenAiPro(openAiPro);
      _settings.setOpenAiRealtime(openAiRealtime);
      _settings.setElevenLabsRealtime(elevenLabsRealtime);
      _settings.setGeminiRealtime(geminiRealtime);
      _settings.setGeminiPro(geminiPro);
      _settings.setAnthropicPro(anthropicPro);
      _settings.setXaiPro(xaiPro);
      _settings.setAppFetchUrl(appFetchUrl);
      _settings.setFloatingDictationEnabled(floatingDictationEnabled);
      if (floatingSttProvider != null) {
        _settings.setFloatingSttProvider(floatingSttProvider);
      }
      if (floatingLlmProvider != null) {
        _settings.setFloatingLlmProvider(floatingLlmProvider);
      }
      if (floatingPostprocessEnabled != null) {
        _settings.setFloatingPostprocessEnabled(floatingPostprocessEnabled);
      }
      _settings.setVoiceMode(voiceMode);
      _settings.setKeyboardLayout(
        KeyboardImeService.resolveLayout(
          storedLayout,
          languageCode:
              WidgetsBinding.instance.platformDispatcher.locale.languageCode,
        ),
      );
      _settings.setAutocorrectEnabled(autocorrectEnabled);
      _settings.setAutoCapitalizeEnabled(autoCapitalizeEnabled);
      _settings.setHapticFeedbackEnabled(hapticFeedbackEnabled);
      _settings.setSoundFeedbackEnabled(soundFeedbackEnabled);
      _settings.setOpticalFeedbackEnabled(opticalFeedbackEnabled);
      final mergedTones = KeyboardImeService.mergeCustomTones(
        tones: customTones,
        grammar: customGrammar,
        assistants: customAssistants,
      );
      _settings.setCustomTones(mergedTones);
      _settings.setCustomGrammar(const []);
      _settings.setCustomAssistants(const []);
      if (customGrammar.isNotEmpty ||
          customAssistants.isNotEmpty ||
          mergedTones.length != customTones.length) {
        unawaited(secure.saveCustomTones(mergedTones));
        unawaited(secure.saveCustomGrammar(const []));
        unawaited(secure.saveCustomAssistants(const []));
      }
      _settings.setLastSharedIntentId(lastIntent);
    } catch (_) {}
  }

  bool _isLegacyDefaultDictationPrompt(String prompt) {
    return prompt.startsWith('Formatiere den folgenden') ||
        prompt.startsWith('Polish this dictated raw transcript') ||
        (prompt.startsWith(
                'Clean up this dictated transcript for direct text input.') &&
            (prompt.contains('Add 0-2 fitting emojis only when natural.') ||
                prompt.contains('Add 1-2 fitting emojis only when natural.') ||
                prompt.contains('Add 1-2 fitting emojis when natural.')));
  }

  Future<bool> _initShareHandling() async {
    _shareIntentController = ShareIntentController(
      settings: _settings,
      content: _content,
      aiFactory: _sl.aiProviderFactory,
      secureStorage: _sl.secureStorage,
      onAudioReceived: (path, name, mime) async {
        return await _controller.processSharedAudio(
            path: path, filename: name, mimeType: mime, mode: "transcription");
      },
      onTextReceived: (content) async =>
          await _controller.processSharedText(content),
      onBeforeHandle: _returnToHomeForShareIntent,
      showError: _showError,
      showSuccess: _showSuccess,
    );
    var hasInitialShare = false;
    try {
      final initialMedia = await _shareHandler.getInitialSharedMedia();
      if (initialMedia != null) {
        hasInitialShare = true;
        if (mounted) {
          unawaited(
            _shareIntentController.handleSharedMedia(initialMedia, context),
          );
        }
      }
      _shareHandler.sharedMediaStream.listen((m) {
        if (mounted) _shareIntentController.handleSharedMedia(m, context);
      });
    } catch (e) {
      debugPrint("Share handling init failed: $e");
    }
    return hasInitialShare;
  }

  Future<void> _maybeShowLaunchOverlay(bool hasInitialShare) async {
    if (!mounted) return;
    final secure = _sl.secureStorage;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final releaseVersionCode = isAndroid
        ? WhatsNewCopy.androidReleaseVersionCode
        : WhatsNewCopy.releaseVersionCode;
    final kind = decideLaunchOverlay(
      welcomeSeen: await secure.readWelcomeSeen(),
      lastWhatsNewVersionCode: await secure.readWhatsNewVersionCode(),
      currentVersionCode: releaseVersionCode,
      hasInitialShare: hasInitialShare,
    );
    if (!mounted || kind == LaunchOverlayKind.none) return;
    final isWelcome = kind == LaunchOverlayKind.welcome;
    final confirmed = await showLaunchOverlayDialog(
      context: context,
      celebrateIos: isAndroid,
      title: isWelcome ? WhatsNewCopy.welcomeTitle : WhatsNewCopy.whatsNewTitle,
      bullets: isWelcome
          ? (defaultTargetPlatform == TargetPlatform.iOS
              ? WhatsNewCopy.iosWelcomeBullets
              : WhatsNewCopy.welcomeBullets)
          : (isAndroid
              ? WhatsNewCopy.androidWhatsNewBullets
              : WhatsNewCopy.whatsNewBullets),
      buttonLabel: isWelcome
          ? WhatsNewCopy.welcomeButton
          : (isAndroid
              ? WhatsNewCopy.androidWhatsNewButton
              : WhatsNewCopy.whatsNewButton),
    );
    if (!confirmed) return;
    if (isWelcome) {
      await secure.saveWelcomeSeen(true);
      if (isAndroid || defaultTargetPlatform == TargetPlatform.iOS) {
        await secure.saveWhatsNewVersionCode(releaseVersionCode);
      }
    } else {
      await secure.saveWhatsNewVersionCode(releaseVersionCode);
    }
  }

  void _returnToHomeForShareIntent() {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
    }
  }

  Future<void> _pasteFromClipboard() async {
    final handled = await UrlHandler.tryPasteAndProcessUrl(
      context: context,
      settings: _settings,
      content: _content,
      aiFactory: _sl.aiProviderFactory,
      showError: _showError,
      showSuccess: _showSuccess,
    );
    if (handled) return;

    if (await Clipboard.hasStrings()) {
      final text = await Clipboard.getData("text/plain");
      if (text != null && text.text != null && text.text!.isNotEmpty) {
        await _controller.processSharedText(text.text!);
      }
    }
  }

  Future<void> _clearTranscription() async {
    _controller.cancelActiveOperations();
    _hideProgressToast();
    _content.clearTranscription();
    _playback.stopAudio();
    _settings.setLastSharedIntentId('');
    await _sl.secureStorage.saveLastSharedIntentId('');
  }

  String _currentShareText() {
    return ((_settings.debugMode ||
                    _content.isTranscribing ||
                    _content.isRecording) &&
                _content.logText.value.isNotEmpty
            ? _content.logText.value
            : (_content.isSummaryMode
                ? _content.currentSummaryValue
                : HomeController.cleanTranscriptText(
                    _content.currentTranscriptValue)))
        .trim();
  }

  String _currentPlaybackText() {
    return _content.currentPlaybackText;
  }

  bool _canShareCurrent() {
    final options = resolveShareContentOptions(
      hasText: _currentShareText().isNotEmpty,
      hasAudio: _playback.cachedAudioBytes(
            _currentPlaybackText(),
            _settings.provider,
            voice: _settings.ttsCacheVoice,
          ) !=
          null,
      hasImage: _content.currentImageBytes.value?.isNotEmpty == true,
    );
    return !options.isEmpty;
  }

  Future<void> _shareCurrent(BuildContext context) {
    return showShareContentSheet(
      context: context,
      text: _currentShareText(),
      audioBytes: _playback.cachedAudioBytes(
        _currentPlaybackText(),
        _settings.provider,
        voice: _settings.ttsCacheVoice,
      ),
      audioMimeType: _playback.cachedAudioMimeType(_settings.provider),
      imageBytes: _content.currentImageBytes.value,
    );
  }

  void _showLanguagePicker() {
    final langs = [
      {'code': 'auto', 'label': 'Auto (match spoken)'},
      for (final language in kTargetLanguageNames.entries)
        {'code': language.key, 'label': language.value},
    ];

    showModalBottomSheet(
        context: context,
        showDragHandle: true,
        builder: (context) {
          return ListView.builder(
            itemCount: langs.length,
            itemBuilder: (context, index) {
              final lang = langs[index];
              final isSelected = _settings.targetLanguageCode == lang['code']!;
              return ListTile(
                title: Text(lang['label']!),
                trailing: Icon(
                  isSelected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color:
                      isSelected ? Theme.of(context).colorScheme.primary : null,
                ),
                onTap: () async {
                  final navigator = Navigator.of(context);
                  final value = lang['code']!;
                  final oldLang = _settings.targetLanguageCode;
                  _settings.setTargetLanguageCode(value);
                  await _sl.secureStorage.saveTargetLanguageCode(value);
                  await KeyboardImeService.syncSettings(_settings);
                  await FloatingDictationService.syncSettings(_settings);
                  if (!context.mounted) return;
                  navigator.pop();
                  if (oldLang != value &&
                      _content.sourceTranscriptValue.isNotEmpty) {
                    await _controller.reprocessOriginalTranscript();
                  }
                },
              );
            },
          );
        });
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: Colors.red,
    ));
  }

  void _showSuccess(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: Colors.green,
    ));
  }

  void _hideProgressToast() {
    _progressSnack?.close();
    _progressSnack = null;
  }

  void _showProgressToast(String msg) {
    if (!mounted) return;
    _progressText.value = msg;
    if (_progressSnack != null) return; // already showing, just update text
    _progressSnack = ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: ValueListenableBuilder<String>(
        valueListenable: _progressText,
        builder: (_, text, __) => Row(
          children: [
            const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white)),
            const SizedBox(width: 16),
            Expanded(child: Text(text)),
          ],
        ),
      ),
      duration: const Duration(days: 1),
    ));
  }

  void _replaceProgressToast(String msg) {
    if (!mounted) return;
    _progressText.value = msg;
    if (_progressSnack == null) _showProgressToast(msg);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }
    final color = Theme.of(context).colorScheme;

    return ListenableBuilder(
        listenable: Listenable.merge([_settings, _content, _playback]),
        builder: (context, _) {
          return Scaffold(
            extendBodyBehindAppBar: true,
            appBar: AppBar(
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Image.asset(
                    "assets/images/logo.png",
                    height: 24,
                  ),
                  const SizedBox(width: 8),
                  const Text("Echo Scribe"),
                ],
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.history),
                  tooltip: "History",
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => HistoryPage(
                            content: _content,
                            settings: _settings,
                            secureStorage: _sl.secureStorage,
                          ))),
                ),
                IconButton(
                  icon: const Icon(Icons.language),
                  tooltip: _settings.provider.supportsTranslation
                      ? "Target language"
                      : "${_settings.provider.brandName} does not support translation",
                  onPressed: _settings.provider.supportsTranslation
                      ? _showLanguagePicker
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.vpn_key),
                  tooltip: "API Config",
                  onPressed: () async {
                    await Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => SettingsPage(settings: _settings)));
                    if (!_settings.provider.supportsSummary) {
                      _content.setOutputMode(OutputMode.transcription);
                    }
                  },
                ),
              ],
            ),
            body: SafeArea(
              child: OrientationBuilder(
                builder: (context, orientation) {
                  final isLandscape = orientation == Orientation.landscape;

                  final transcriptionPanel = TranscriptionPanel(
                    title: _content.isSummaryMode ? "Summary" : "Transcription",
                    transcriptNotifier: _content.currentTranscript,
                    summaryNotifier: _content.currentSummary,
                    logTextNotifier: _content.logText,
                    imageBytesNotifier: _content.currentImageBytes,
                    isGeneratingImage: _content.isGeneratingImage,
                    supportsImage: _settings.provider.supportsImage,
                    isLoading: _content.isTranscribing,
                    isRecording: _content.isRecording,
                    isRealtime: _settings.realtimeEnabled,
                    recordDurationNotifier: _content.recordDuration,
                    maxRecordDuration:
                        _settings.provider == AiProviderType.openai
                            ? const Duration(minutes: 25)
                            : (_settings.provider == AiProviderType.gemini
                                ? const Duration(minutes: 10)
                                : const Duration(minutes: 10)),
                    isSummaryMode: _content.isSummaryMode,
                    isDebugMode: _settings.debugMode,
                    onCopy: () async {
                      final t = ((_settings.debugMode ||
                                      _content.isTranscribing ||
                                      _content.isRecording) &&
                                  _content.logText.value.isNotEmpty
                              ? _content.logText.value
                              : (_content.isSummaryMode
                                  ? _content.currentSummaryValue
                                  : HomeController.cleanTranscriptText(
                                      _content.currentTranscriptValue)))
                          .trim();
                      if (t.isEmpty) return;
                      await _content.addToClipboard(t);
                      _showSuccess("Copied");
                    },
                    canShare: _canShareCurrent(),
                    onShare: () => _shareCurrent(context),
                    onPaste: _pasteFromClipboard,
                    onClear: _clearTranscription,
                    onGenerateImage: () =>
                        _controller.generateImageFromCurrentContent(
                      showProgressToast: _showProgressToast,
                      hideProgressToast: _hideProgressToast,
                      replaceProgressToast: _replaceProgressToast,
                    ),
                    onImageTap: null,
                  );

                  final controls = Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final totalWidth = constraints.maxWidth;
                          final minWidth = (totalWidth - 8) / 2;
                          final isTranscription =
                              _content.outputMode == OutputMode.transcription;
                          return ToggleButtons(
                            isSelected: [isTranscription, !isTranscription],
                            onPressed: (index) async {
                              if (index == 1 &&
                                  !_settings.provider.supportsSummary) {
                                return;
                              }
                              if (index == 0) {
                                _content
                                    .setOutputMode(OutputMode.transcription);
                              } else {
                                if (_content.currentSummaryValue.isEmpty &&
                                    _content
                                        .currentTranscriptValue.isNotEmpty &&
                                    !_content.isTranscribing) {
                                  await _controller
                                      .summarizeCurrentTranscript();
                                }
                                _content.setOutputMode(OutputMode.summary);
                              }
                            },
                            constraints: BoxConstraints(
                                minHeight: 44, minWidth: minWidth),
                            borderRadius: BorderRadius.circular(12),
                            selectedColor: Colors.white,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                            fillColor: Theme.of(context).colorScheme.primary,
                            children: [
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 8),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.short_text),
                                    SizedBox(width: 8),
                                    Text("Transcription",
                                        overflow: TextOverflow.ellipsis,
                                        softWrap: false),
                                  ],
                                ),
                              ),
                              Opacity(
                                opacity: _settings.provider.supportsSummary
                                    ? 1.0
                                    : 0.35,
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 8),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.summarize),
                                      SizedBox(width: 8),
                                      Text("Summary",
                                          overflow: TextOverflow.ellipsis,
                                          softWrap: false),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: Builder(
                          builder: (context) {
                            final bool showTts =
                                _content.canPlayTts(_settings.provider);
                            final bool showImage =
                                _settings.provider.supportsImage &&
                                    !_content.isTranscribing &&
                                    (_content.isSummaryMode
                                        ? _content.currentSummaryValue
                                            .trim()
                                            .isNotEmpty
                                        : _content.currentTranscriptValue
                                            .trim()
                                            .isNotEmpty);
                            final bool showBubble = showTts || showImage;

                            return AnimatedContainer(
                              duration: const Duration(milliseconds: 300),
                              padding: EdgeInsets.symmetric(
                                  horizontal: showBubble ? 8 : 0,
                                  vertical: showBubble ? 2 : 0),
                              decoration: BoxDecoration(
                                color: showBubble
                                    ? color.surfaceContainerHigh
                                        .withValues(alpha: 0.7)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(100),
                                border: Border.all(
                                  color: showBubble
                                      ? color.outlineVariant
                                          .withValues(alpha: 0.3)
                                      : Colors.transparent,
                                  width: 1,
                                ),
                                boxShadow: showBubble
                                    ? [
                                        BoxShadow(
                                          color: Colors.black
                                              .withValues(alpha: 0.2),
                                          blurRadius: 20,
                                          offset: const Offset(0, 8),
                                        )
                                      ]
                                    : null,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // Left Slot (TTS) - Fixed width to keep Mic centered
                                  SizedBox(
                                    width: 88,
                                    child: Center(
                                      child: AnimatedSwitcher(
                                        duration:
                                            const Duration(milliseconds: 300),
                                        child: showTts
                                            ? Container(
                                                padding:
                                                    const EdgeInsets.all(4),
                                                decoration: BoxDecoration(
                                                  color: color
                                                      .secondaryContainer
                                                      .withValues(alpha: 0.4),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          100),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    StopButton(
                                                      enabled: !_playback
                                                          .isAudioLoading,
                                                      isAnthropic: !_settings
                                                          .provider.supportsTts,
                                                      onPressed: () async {
                                                        if (!_settings.provider
                                                            .supportsTts) {
                                                          _showError(
                                                              "${_settings.provider.brandName} does not support audio playback");
                                                          return;
                                                        }
                                                        try {
                                                          _hideProgressToast();
                                                          await _playback
                                                              .stopAudio();
                                                        } catch (e) {
                                                          _showError(
                                                              "TTS error");
                                                        }
                                                      },
                                                    ),
                                                    const SizedBox(width: 4),
                                                    PlayPauseButton(
                                                      isLoading: _playback
                                                          .isAudioLoading,
                                                      isPlaying:
                                                          _playback.isPlaying,
                                                      isAnthropic: !_settings
                                                          .provider.supportsTts,
                                                      onPressed: () async {
                                                        if (!_settings.provider
                                                            .supportsTts) {
                                                          _showError(
                                                              "${_settings.provider.brandName} does not support audio playback");
                                                          return;
                                                        }
                                                        if (_playback
                                                            .isAudioLoading) {
                                                          return;
                                                        }
                                                        try {
                                                          await _controller.togglePlayback(
                                                              tts: _sl.tts,
                                                              showProgressToast:
                                                                  _showProgressToast,
                                                              hideProgressToast:
                                                                  _hideProgressToast,
                                                              replaceProgressToast:
                                                                  _replaceProgressToast,
                                                              showSuccess:
                                                                  _showSuccess);
                                                        } catch (e) {
                                                          _hideProgressToast();
                                                          final message = e
                                                              .toString()
                                                              .replaceFirst(
                                                                  'Exception: ',
                                                                  '');
                                                          _showError(message);
                                                        }
                                                      },
                                                    ),
                                                  ],
                                                ),
                                              )
                                            : const SizedBox.shrink(),
                                      ),
                                    ),
                                  ),

                                  // Center: Mic
                                  AnimatedBuilder(
                                    animation: Listenable.merge([
                                      _controller.levelNotifier,
                                      _controller.smoothedLevelNotifier
                                    ]),
                                    builder: (context, child) {
                                      final pulse = _content.isRecording
                                          ? _controller
                                              .smoothedLevelNotifier.value
                                              .clamp(0.0, 1.0)
                                          : 0.0;
                                      final flicker = _content.isRecording
                                          ? _controller.levelNotifier.value
                                              .clamp(0.0, 1.0)
                                          : 0.0;
                                      final ringColors = _content.isRecording
                                          ? [
                                              color.error.withValues(
                                                  alpha: 0.16 + 0.18 * pulse),
                                              color.error.withValues(
                                                  alpha: 0.03 + 0.03 * pulse),
                                            ]
                                          : [
                                              color.secondary
                                                  .withValues(alpha: 0.18),
                                              color.secondary
                                                  .withValues(alpha: 0.04),
                                            ];
                                      return AnimatedScale(
                                        duration:
                                            const Duration(milliseconds: 160),
                                        scale: _content.isRecording
                                            ? (1.0 + 0.06 * pulse)
                                            : 1.0,
                                        child: Stack(
                                          alignment: Alignment.center,
                                          children: [
                                            AnimatedContainer(
                                              duration: const Duration(
                                                  milliseconds: 120),
                                              width: 64,
                                              height: 64,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                gradient: RadialGradient(
                                                    colors: ringColors),
                                                border: Border.all(
                                                    color: color.primary
                                                        .withValues(
                                                            alpha: 0.12),
                                                    width: 1),
                                              ),
                                            ),
                                            MicButton(
                                              recording: _content.isRecording,
                                              transcribing:
                                                  _content.isTranscribing,
                                              enabled: microphoneControlEnabled(
                                                isRecording:
                                                    _content.isRecording,
                                                hasActiveApiKey:
                                                    _settings.hasActiveApiKey,
                                                providerSupportsAudio: _settings
                                                    .provider.supportsAudio,
                                              ),
                                              isAnthropic: !_settings
                                                  .provider.supportsAudio,
                                              level: pulse,
                                              instantLevel: flicker,
                                              onTap: () async {
                                                if (_content.isTranscribing) {
                                                  return;
                                                }
                                                if (_content
                                                    .isGeneratingImage) {
                                                  _controller
                                                      .cancelActiveOperations();
                                                  _hideProgressToast();
                                                }
                                                if (_content.isRecording) {
                                                  await _controller
                                                      .stopAndTranscribe();
                                                  return;
                                                }
                                                if (!_settings
                                                    .hasActiveApiKey) {
                                                  _showError(_settings
                                                      .missingProviderConfigMessage);
                                                  await Navigator.of(context)
                                                      .push(
                                                    MaterialPageRoute(
                                                        builder: (_) =>
                                                            SettingsPage(
                                                                settings:
                                                                    _settings)),
                                                  );
                                                  return;
                                                }
                                                if (!_settings
                                                    .provider.supportsAudio) {
                                                  _showError(
                                                      '${_settings.provider.brandName} does not support audio.');
                                                  return;
                                                }
                                                await _controller
                                                    .startRecording();
                                              },
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),

                                  // Right Slot (Image Gen) - Fixed width to keep Mic centered
                                  SizedBox(
                                    width: 88,
                                    child: Center(
                                      child: AnimatedSwitcher(
                                        duration:
                                            const Duration(milliseconds: 300),
                                        child: showImage
                                            ? ImageGenButton(
                                                isLoading:
                                                    _content.isGeneratingImage,
                                                enabled:
                                                    _settings.hasActiveApiKey,
                                                supportsImage: _settings
                                                    .provider.supportsImage,
                                                onPressed: () async {
                                                  if (!_settings
                                                      .provider.supportsImage) {
                                                    _showError(
                                                        "${_settings.provider.brandName} does not support image generation");
                                                    return;
                                                  }
                                                  await _controller
                                                      .generateImageFromCurrentContent(
                                                    showProgressToast:
                                                        _showProgressToast,
                                                    hideProgressToast:
                                                        _hideProgressToast,
                                                    replaceProgressToast:
                                                        _replaceProgressToast,
                                                  );
                                                },
                                              )
                                            : const SizedBox.shrink(),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Center(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 300),
                          child: _content.isRecording
                              ? Text("Tap to stop",
                                  key: const ValueKey("stop"),
                                  style: Theme.of(context).textTheme.bodyMedium)
                              : !_settings.provider.supportsAudio
                                  ? Text(
                                      "${_settings.provider.brandName} has no audio support",
                                      key: const ValueKey("no_audio"),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(color: Colors.red))
                                  : Text("Tap to record",
                                      key: const ValueKey("record"),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium),
                        ),
                      ),
                    ],
                  );

                  if (isLandscape) {
                    return Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                            child: transcriptionPanel,
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
                              child: controls,
                            ),
                          ),
                        ),
                      ],
                    );
                  } else {
                    return Column(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                            child: transcriptionPanel,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: controls,
                        ),
                      ],
                    );
                  }
                },
              ),
            ),
          );
        });
  }
}
