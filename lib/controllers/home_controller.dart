import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:async/async.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:echoscribe/state/content_state.dart';
import 'package:echoscribe/state/playback_state.dart';
import 'package:echoscribe/services/recorder_service.dart';
import 'package:echoscribe/services/ai/ai_provider_factory.dart';
import 'package:echoscribe/services/ai/ai_provider.dart';
import 'package:echoscribe/config/prompts.dart';
import 'package:echoscribe/models/transcription_item.dart';
import 'package:echoscribe/services/tts_service.dart';
import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/models/app_exception.dart';
import 'package:echoscribe/models/recording_session.dart';
import 'package:echoscribe/services/local_ai_health_service.dart';
import 'package:echoscribe/services/provider_consent_service.dart';

import 'package:echoscribe/services/ai/openai_realtime_client.dart';
import 'package:echoscribe/services/ai/elevenlabs_realtime_client.dart';
import 'package:echoscribe/services/ai/gemini_realtime_client.dart';
import 'package:echoscribe/services/ai/realtime_transcription_client.dart';

class HomeController extends ChangeNotifier {
  final SettingsState settings;
  final ContentState content;
  final PlaybackState playback;
  final RecorderService recorder;
  final AiProviderFactory aiFactory;
  final ProviderConsentService? consent;

  final void Function(String) showError;
  final void Function(String) showSuccess;

  CancelableOperation? _imageOp;
  Timer? _imageCycleTimer;
  bool _imageCycleDone = false;

  RealtimeTranscriptionClient? _realtimeClient;
  StreamSubscription<List<int>>? _audioStreamSub;
  bool _realtimeFailureInProgress = false;
  ActiveRecordingSession? _activeRecordingSession;
  ActiveRecordingSession? _startInProgressSession;
  ActiveRecordingSession? _finalizingRecordingSession;
  Future<void>? _recordingFinalization;
  bool _disposed = false;
  int _reprocessGeneration = 0;
  int _reprocessDocumentRevision = 0;
  int? _activeReprocessGeneration;
  int _polishGeneration = 0;
  int? _activePolishGeneration;
  final RealtimeTranscriptionClient Function(AiProviderType provider)
      _realtimeClientFactory;
  final Future<void> Function(Duration duration) _waitForRealtimeFinalization;
  final Future<LocalAiCheckResult> Function({
    required String endpoint,
    required String model,
  }) _localAiWhisperCheck;
  final Future<LocalAiCheckResult> Function({
    required String endpoint,
    required String model,
  }) _localAiLlmCheck;

  // Expose these for the UI to use
  final ValueNotifier<double> levelNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<double> smoothedLevelNotifier = ValueNotifier<double>(
    0.0,
  );
  StreamSubscription<double>? _ampSub;

  HomeController({
    required this.settings,
    required this.content,
    required this.playback,
    required this.recorder,
    required this.aiFactory,
    this.consent,
    required this.showError,
    required this.showSuccess,
    RealtimeTranscriptionClient Function(AiProviderType provider)?
        realtimeClientFactory,
    Future<void> Function(Duration duration)? waitForRealtimeFinalization,
    Future<LocalAiCheckResult> Function({
      required String endpoint,
      required String model,
    })? localAiWhisperCheck,
    Future<LocalAiCheckResult> Function({
      required String endpoint,
      required String model,
    })? localAiLlmCheck,
  })  : _realtimeClientFactory = realtimeClientFactory ??
            ((provider) {
              switch (provider) {
                case AiProviderType.elevenLabs:
                  return ElevenLabsRealtimeClient();
                case AiProviderType.gemini:
                  return GeminiRealtimeClient();
                case AiProviderType.openai:
                case AiProviderType.anthropic:
                case AiProviderType.xai:
                case AiProviderType.localAi:
                  return OpenAiRealtimeClient();
              }
            }),
        _waitForRealtimeFinalization =
            waitForRealtimeFinalization ?? Future<void>.delayed,
        _localAiWhisperCheck =
            localAiWhisperCheck ?? LocalAiHealthService.checkWhisper,
        _localAiLlmCheck = localAiLlmCheck ?? LocalAiHealthService.checkLlm {
    consent?.addListener(_onConsentChanged);
  }

  void _onConsentChanged() {
    final session = _activeRecordingSession;
    final guard = consent;
    if (session == null || guard == null || !session.metadata.isRealtime) {
      return;
    }
    if (!guard.canTransferNow(session.metadata.provider,
        use: AiDataUse.liveAudio)) {
      unawaited(
          _handleRealtimeFailure('AI sharing permission withdrawn', session));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reprocessGeneration++;
    _polishGeneration++;
    consent?.removeListener(_onConsentChanged);
    final session = _activeRecordingSession;
    _activeRecordingSession = null;
    _startInProgressSession = null;
    session?.markStopping();

    final ampSub = _ampSub;
    _ampSub = null;
    final audioStreamSub = _audioStreamSub;
    _audioStreamSub = null;
    final realtimeClient = _realtimeClient;
    _realtimeClient = null;
    unawaited(
      _cleanupDetachedRecordingResources(
        ampSub: ampSub,
        audioStreamSub: audioStreamSub,
        realtimeClient: realtimeClient,
      ),
    );
    _imageOp?.cancel();
    _imageCycleTimer?.cancel();
    levelNotifier.dispose();
    smoothedLevelNotifier.dispose();
    super.dispose();
  }

  bool _isCurrentRecordingSession(ActiveRecordingSession session) =>
      !_disposed && identical(_activeRecordingSession, session);

  bool _isCurrentReprocess(int generation) =>
      !_disposed &&
      generation == _reprocessGeneration &&
      content.documentRevision == _reprocessDocumentRevision;

  void _requireCurrentRecordingSession(ActiveRecordingSession session) {
    if (!_isCurrentRecordingSession(session)) {
      throw const _RecordingStartCancelled();
    }
  }

  void _stopImageCycle() {
    _imageCycleDone = true;
    _imageCycleTimer?.cancel();
    _imageCycleTimer = null;
  }

  void cancelActiveOperations() {
    _polishGeneration++;
    if (_activePolishGeneration != null) {
      _activePolishGeneration = null;
      content.setTranscribing(false);
    }
    final activeReprocess = _activeReprocessGeneration;
    if (activeReprocess != null && _isCurrentReprocess(activeReprocess)) {
      _reprocessGeneration++;
      _activeReprocessGeneration = null;
      content.setTranscribing(false);
    }
    if (_imageOp != null) {
      _imageOp?.cancel();
      _imageOp = null;
      _stopImageCycle();
      content.setGeneratingImage(false);
      content.appendLogLine('🛑 Image generation cancelled');
    }
    // Note: Add transcription/summary cancel here if needed later
  }

  Future<String> _transcribeAudio(
    String path,
    String filename,
    String mimeType, {
    int? fileSizeBytes,
    bool localAiPreflightDone = false,
    AiProviderType? provider,
    String? apiKey,
    String? transcriptionModel,
    String? localAiLlmUrl,
    String? localAiWhisperUrl,
  }) async {
    final activeProvider = provider ?? settings.provider;
    if (!activeProvider.supportsBatchTranscription) {
      throw AppException(
        '${activeProvider.brandName} supports live transcription only.',
      );
    }
    final brand = activeProvider.brandName;
    final model = transcriptionModel ?? settings.transcriptionModel;

    if (fileSizeBytes != null) {
      final sizeInMb = (fileSizeBytes / (1024 * 1024)).toStringAsFixed(1);
      content.appendLogLine('🎙️ Uploading $sizeInMb MB to $brand...');
    } else {
      content.appendLogLine('🎙️ Uploading audio to $brand...');
    }
    content.appendLogLine('🤖 Transcription Model: $model');

    if (activeProvider == AiProviderType.localAi && !localAiPreflightDone) {
      content.appendLogLine('🔌 Checking Local AI Whisper endpoint...');
      final check = await _localAiWhisperCheck(
        endpoint: localAiWhisperUrl ?? settings.localAiWhisperUrl,
        model: model,
      );
      content.appendLogLine('✅ ${check.message}');
    }

    final ai = aiFactory.create(
      activeProvider,
      settings: settings,
      localAiLlmUrl: localAiLlmUrl,
      localAiWhisperUrl: localAiWhisperUrl,
    );
    final text = await ai.transcribe(
      apiKey: apiKey ?? settings.activeApiKey,
      filePath: path,
      fileName: filename,
      mimeType: mimeType,
      model: model,
    );

    final wordCount = text.split(' ').length;
    content.appendLogLine('✅ Received $wordCount words');
    return text;
  }

  Future<String> _translateIfNeeded(
    AiProvider ai,
    String text,
    String targetLanguage, {
    AiProviderType? provider,
    String? apiKey,
    String? translationModel,
    String? reasoningEffort,
    String? localAiLlmUrl,
    int? reprocessGeneration,
  }) async {
    if (targetLanguage == 'auto') return text;
    final activeProvider = provider ?? settings.provider;
    if (!activeProvider.supportsTranslation) {
      throw AppException(
        '${activeProvider.brandName} does not support translation.',
      );
    }

    final transModel = translationModel ?? settings.translationModel;
    final activeReasoningEffort = reasoningEffort ?? settings.reasoningEffort;
    final brand = activeProvider.brandName;
    content.appendLogLine('🌐 Translating via $brand...');
    content.appendLogLine('🤖 Translation Model: $transModel');
    if (activeReasoningEffort != null) {
      content.appendLogLine('🧠 Reasoning Effort: $activeReasoningEffort');
    }

    if (activeProvider == AiProviderType.localAi) {
      content.appendLogLine('🔌 Checking Local AI LLM endpoint...');
      final check = await _localAiLlmCheck(
        endpoint: localAiLlmUrl ?? settings.localAiLlmUrl,
        model: transModel,
      );
      if (_disposed ||
          (reprocessGeneration != null &&
              !_isCurrentReprocess(reprocessGeneration))) {
        return text;
      }
      content.appendLogLine('✅ ${check.message}');
    }
    content.appendLogLine('🌍 Target: $targetLanguage');

    final translated = await ai.translate(
      apiKey: apiKey ?? settings.activeApiKey,
      text: text,
      targetLanguageCode: targetLanguage,
      model: transModel,
      reasoningEffort: activeReasoningEffort,
    );
    if (!_disposed &&
        (reprocessGeneration == null ||
            _isCurrentReprocess(reprocessGeneration))) {
      content.appendLogLine('✅ Translation successful');
    }
    return translated;
  }

  Future<String> _summarize(
    AiProvider ai,
    String text, {
    AiProviderType? provider,
    String? apiKey,
    String? summaryModel,
    String? reasoningEffort,
    String? targetLanguageCode,
    String? summaryPrompt,
    String? localAiLlmUrl,
    int? reprocessGeneration,
  }) async {
    final sourceRevision = content.documentRevision;
    final sourceHistoryId = content.activeHistoryId;
    bool current() =>
        !_disposed &&
        sourceRevision == content.documentRevision &&
        sourceHistoryId == content.activeHistoryId &&
        (reprocessGeneration == null ||
            _isCurrentReprocess(reprocessGeneration));
    final activeProvider = provider ?? settings.provider;
    if (!activeProvider.supportsSummary) {
      throw AppException(
        '${activeProvider.brandName} does not support summaries.',
      );
    }
    final brand = activeProvider.brandName;
    final sumModel = summaryModel ?? settings.summaryModel;
    final activeReasoningEffort = reasoningEffort ?? settings.reasoningEffort;
    content.appendLogLine('🤖 Summarizing with $brand...');
    content.appendLogLine('🤖 Summary Model: $sumModel');
    if (activeReasoningEffort != null) {
      content.appendLogLine('🧠 Reasoning Effort: $activeReasoningEffort');
    }

    if (activeProvider == AiProviderType.localAi) {
      content.appendLogLine('🔌 Checking Local AI LLM before summary...');
      final check = await _localAiLlmCheck(
        endpoint: localAiLlmUrl ?? settings.localAiLlmUrl,
        model: sumModel,
      );
      if (!current()) {
        return '';
      }
      content.appendLogLine('✅ ${check.message}');
    }

    final summary = await ai.summarize(
      apiKey: apiKey ?? settings.activeApiKey,
      text: text.trim(),
      model: sumModel,
      targetLanguageCode: targetLanguageCode ?? settings.targetLanguageCode,
      summaryPrompt: summaryPrompt ?? settings.summaryPrompt,
      reasoningEffort: activeReasoningEffort,
    );

    if (!current()) {
      return '';
    }

    content.setCurrentSummary(summary);
    await content.updateActiveHistoryAndPersist(
      summary: summary,
      mode: OutputMode.summary.name,
      text: summary,
    );
    if (current()) {
      content.appendLogLine('✨ Summary generated (${summary.length} chars)');
    }
    return summary;
  }

  Future<void> _saveToHistory(String text, String language) {
    return content.addHistoryAndPersist(
      TranscriptionItem(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        text: text,
        createdAt: DateTime.now(),
        transcript: text,
        rawTranscript: content.sourceTranscriptValue.isNotEmpty
            ? content.sourceTranscriptValue
            : text,
        summary: '',
        language: language,
        mode: OutputMode.transcription.name,
      ),
      setActive: true,
    );
  }

  void _logFinalResponse(String text) {
    content.appendLogLine('💬 Response (final text):');
    content.appendLogLine(text);
    content.appendLogLine('✅ Done');
  }

  Future<void> generateImageFromCurrentContent({
    required Function(String) showProgressToast,
    required Function() hideProgressToast,
    required Function(String) replaceProgressToast,
  }) async {
    if (content.isGeneratingImage) {
      cancelActiveOperations();
      hideProgressToast();
      return;
    }

    if (!settings.provider.supportsImage) {
      showError(
        '${settings.provider.brandName} does not support image generation.',
      );
      return;
    }
    if (!settings.hasActiveApiKey) {
      showError(settings.missingProviderConfigMessage);
      return;
    }

    final source = content.isSummaryMode
        ? content.currentSummaryValue.trim()
        : content.outputMode == OutputMode.polish
            ? content.currentPolishValue.trim()
            : content.currentTranscriptValue.trim();
    if (source.isEmpty) return;

    var prompt =
        "Generate an image that represents the following text. Be creative, visual, and accurate to the core theme. Text:\n\n$source";
    if (settings.provider == AiProviderType.openai) {
      prompt =
          "Generate a realistic image that represents the following text. Focus on high quality, lifelike details. Text:\n\n$source";
    }

    content.setGeneratingImage(true);
    content.setCurrentImageBytes(null);

    final brand = settings.provider.brandName;
    final model = settings.imageModel;

    showProgressToast('Uploading prompt to $brand...');

    int remaining = switch (settings.provider) {
      AiProviderType.openai => 70,
      AiProviderType.gemini => 25,
      AiProviderType.xai => 15,
      AiProviderType.anthropic => 0,
      AiProviderType.localAi => 0,
      AiProviderType.elevenLabs => 0,
    };

    _imageCycleDone = false;

    void startCycling() {
      _imageCycleTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_imageCycleDone) {
          timer.cancel();
          return;
        }
        remaining--;

        final int cyclePos = timer.tick % 9;
        if (cyclePos < 3) {
          replaceProgressToast(
            remaining > 0
                ? 'Estimate: ~$remaining seconds...'
                : 'Waiting for reply...',
          );
        } else if (cyclePos < 6) {
          replaceProgressToast('Model: $model');
        } else {
          replaceProgressToast('Waiting for reply...');
        }
      });
    }

    try {
      content.appendLogLine('🎨 Generating image with $brand...');
      content.appendLogLine('🤖 Model: $model');

      final ai = aiFactory.create(settings.provider, settings: settings);

      final imageKey = settings.activeApiKey;
      _imageOp = CancelableOperation.fromFuture(
        ai.generateImage(
          apiKey: imageKey,
          prompt: prompt,
          model: model,
        ),
      );

      Future.delayed(const Duration(seconds: 2), () {
        if (!_imageCycleDone) startCycling();
      });

      final bytes = await _imageOp!.value;
      _stopImageCycle();
      _imageOp = null;

      final sizeKb = (bytes.lengthInBytes / 1024).toStringAsFixed(1);
      content.appendLogLine('✅ Image received ($sizeKb KB)');
      content.setCurrentImageBytes(bytes);
      replaceProgressToast('Image received ($sizeKb KB)');
      Future.delayed(const Duration(seconds: 2), () {
        if (!content.isGeneratingImage) hideProgressToast();
      });
    } on AppException catch (e) {
      _stopImageCycle();
      hideProgressToast();
      content.appendLogLine('⚠️ ${e.userMessage}');
      showError(e.userMessage);
    } catch (e) {
      _stopImageCycle();
      hideProgressToast();
      if (_imageOp?.isCanceled ?? false) return;
      content.appendLogLine('⚠️ $e');
      showError('Image generation failed');
    } finally {
      _stopImageCycle();
      content.setGeneratingImage(false);
      _imageOp = null;
    }
  }

  Future<void> summarizeCurrentTranscript() async {
    final source = content.currentTranscriptValue.trim();
    if (source.isEmpty) return;
    final sourceRevision = content.documentRevision;
    final sourceHistoryId = content.activeHistoryId;
    bool current() =>
        !_disposed &&
        sourceRevision == content.documentRevision &&
        sourceHistoryId == content.activeHistoryId;
    if (!settings.provider.supportsSummary) {
      content.setOutputMode(OutputMode.transcription);
      showError('${settings.provider.brandName} does not support summaries.');
      return;
    }
    content.clearLog();
    content.setTranscribing(true);
    try {
      content.appendLogLine('📄 Summarizing current text...');
      final ai = aiFactory.create(settings.provider, settings: settings);
      final summary = await _summarize(ai, source);
      if (!current() || summary.isEmpty) return;
      try {
        await content.addToClipboard(summary);
        if (current()) showSuccess('Copied to clipboard');
      } catch (_) {}
    } on AppException catch (e) {
      if (!current()) return;
      content.appendLogLine('⚠️ ${e.userMessage}');
      showError(e.userMessage);
    } catch (e) {
      if (!current()) return;
      content.appendLogLine('⚠️ $e');
      showError('Summary failed');
    } finally {
      if (current()) content.setTranscribing(false);
    }
  }

  Future<String?> _polish(
    AiProvider ai,
    String source, {
    required AiProviderType provider,
    required String apiKey,
    required String model,
    required String prompt,
    required String? reasoningEffort,
    required String localAiLlmUrl,
    required int generation,
    required int documentRevision,
    required String? historyId,
  }) async {
    bool current() =>
        !_disposed &&
        generation == _polishGeneration &&
        documentRevision == content.documentRevision &&
        historyId == content.activeHistoryId;
    if (!current()) return null;
    if (provider == AiProviderType.localAi) {
      await _localAiLlmCheck(endpoint: localAiLlmUrl, model: model);
      if (!current()) return null;
    }
    content.appendLogLine('✨ Polishing with ${provider.brandName} ($model)...');
    final result = await ai.summarize(
      apiKey: apiKey,
      text: source,
      model: model,
      targetLanguageCode: 'auto',
      summaryPrompt: prompt,
      polish: true,
      reasoningEffort: reasoningEffort,
    );
    if (!current()) return null;
    final polished = result.trim();
    if (polished.isEmpty) {
      throw const AppException('Polishing returned no text.');
    }
    content.setCurrentPolish(polished);
    await content.updateActiveHistoryAndPersist(
      polish: polished,
      mode: OutputMode.polish.name,
      text: polished,
    );
    if (!current()) return null;
    return polished;
  }

  Future<void> polishCurrentTranscript() async {
    final source = content.currentTranscriptValue.trim();
    if (source.isEmpty || content.isTranscribing) return;
    if (!settings.provider.supportsSummary) {
      showError('${settings.provider.brandName} does not support polishing.');
      return;
    }
    if (!settings.hasActiveApiKey) {
      showError(settings.missingProviderConfigMessage);
      return;
    }
    final generation = ++_polishGeneration;
    _activePolishGeneration = generation;
    final revision = content.documentRevision;
    final historyId = content.activeHistoryId;
    final provider = settings.provider;
    final providerKey = settings.activeApiKey;
    final ai = aiFactory.create(provider, settings: settings);
    content.setTranscribing(true);
    try {
      final polished = await _polish(ai, source,
          provider: provider,
          apiKey: providerKey,
          model: settings.summaryModel,
          prompt: settings.dictationPrompt,
          reasoningEffort: settings.reasoningEffort,
          localAiLlmUrl: settings.localAiLlmUrl,
          generation: generation,
          documentRevision: revision,
          historyId: historyId);
      if (polished != null) {
        try {
          await content.addToClipboard(polished);
          if (generation == _polishGeneration) {
            showSuccess('Copied to clipboard');
          }
        } catch (_) {}
      }
    } on AppException catch (e) {
      if (generation == _polishGeneration && !_disposed) {
        showError(e.userMessage);
      }
    } catch (e) {
      if (generation == _polishGeneration && !_disposed) {
        showError('Polishing failed');
      }
    } finally {
      if (generation == _polishGeneration && !_disposed) {
        content.setTranscribing(false);
      }
      if (_activePolishGeneration == generation) {
        _activePolishGeneration = null;
      }
    }
  }

  Future<void> _polishRecordingResult(
      AiProvider ai, String source, RecordingSessionMetadata metadata) async {
    final generation = ++_polishGeneration;
    final polished = await _polish(ai, source,
        provider: metadata.provider,
        apiKey: metadata.apiKey,
        model: metadata.summaryModel,
        prompt: metadata.dictationPrompt,
        reasoningEffort: metadata.reasoningEffort,
        localAiLlmUrl: metadata.localAiLlmUrl ?? settings.localAiLlmUrl,
        generation: generation,
        documentRevision: content.documentRevision,
        historyId: content.activeHistoryId);
    if (polished == null) return;
    try {
      await content.addToClipboard(polished);
      if (!_disposed && generation == _polishGeneration) {
        showSuccess('Copied to clipboard');
      }
    } catch (_) {}
  }

  Future<bool> processSharedAudio({
    required String path,
    required String filename,
    required String mimeType,
    required String mode,
  }) async {
    if (!settings.provider.supportsBatchTranscription) {
      showError(
        '${settings.provider.brandName} supports live transcription only.',
      );
      return false;
    }

    if (!settings.hasActiveApiKey) {
      showError(settings.missingProviderConfigMessage);
      return false;
    }

    _reprocessGeneration++;
    content.clearTranscription();
    content.setTranscribing(true);

    try {
      final sizeInBytes = File(path).lengthSync();
      final text = await _transcribeAudio(
        path,
        filename,
        mimeType,
        fileSizeBytes: sizeInBytes,
      );
      content.setCurrentTranscript(text, isSource: true);

      final ai = aiFactory.create(settings.provider, settings: settings);
      final translated = await _translateIfNeeded(
        ai,
        text,
        settings.targetLanguageCode,
      );
      if (settings.targetLanguageCode != 'auto') {
        content.setCurrentTranscript(translated);
      }

      await _saveToHistory(translated, settings.targetLanguageCode);

      if (mode == 'summary') {
        final summary = await _summarize(ai, translated);
        content.setOutputMode(OutputMode.summary);
        try {
          await content.addToClipboard(summary);
          showSuccess('Copied to clipboard');
        } catch (_) {}
      } else {
        content.setOutputMode(OutputMode.transcription);
        try {
          await content.addToClipboard(translated);
          showSuccess('Copied to clipboard');
        } catch (_) {}
      }

      _logFinalResponse(translated);
      return true;
    } on AppException catch (e) {
      content.appendLogLine('⚠️ ${e.userMessage}');
      if (e.internalMessage != null) {
        content.appendLogLine('   Details: ${e.internalMessage}');
      }
      showError(e.userMessage);
      return false;
    } catch (e) {
      content.appendLogLine('⚠️ $e');
      showError('Processing failed');
      return false;
    } finally {
      content.setTranscribing(false);
    }
  }

  Future<bool> processSharedText(String textContent) async {
    final text = textContent.trim();
    if (text.isEmpty) return false;

    if (!settings.hasActiveApiKey) {
      showError(settings.missingProviderConfigMessage);
      return false;
    }

    _reprocessGeneration++;
    content.clearTranscription();
    content.setTranscribing(true);
    content.appendLogLine('📄 Processing shared text...');

    try {
      content.setCurrentTranscript(text, isSource: true);

      if (!settings.provider.supportsSummary) {
        content.setOutputMode(OutputMode.transcription);
        await _saveToHistory(text, 'auto');
        try {
          await content.addToClipboard(text);
          showSuccess('Copied to clipboard');
        } catch (_) {}
        content.appendLogLine('✅ Ready for text-to-speech');
        return true;
      }

      final ai = aiFactory.create(settings.provider, settings: settings);
      final translated = await _translateIfNeeded(
        ai,
        text,
        settings.targetLanguageCode,
      );
      if (settings.targetLanguageCode != 'auto') {
        content.setCurrentTranscript(translated);
      }

      await _saveToHistory(translated, settings.targetLanguageCode);

      final summary = await _summarize(ai, translated);
      content.setOutputMode(OutputMode.summary);
      try {
        await content.addToClipboard(summary);
        showSuccess('Copied to clipboard');
      } catch (_) {}
      content.appendLogLine('✅ Done');
      return true;
    } on AppException catch (e) {
      content.appendLogLine('⚠️ ${e.userMessage}');
      showError(e.userMessage);
      return false;
    } catch (e) {
      content.appendLogLine('⚠️ $e');
      showError('Failed to process text');
      return false;
    } finally {
      content.setTranscribing(false);
    }
  }

  Future<void> _cleanupDetachedRecordingResources({
    StreamSubscription<double>? ampSub,
    StreamSubscription<List<int>>? audioStreamSub,
    RealtimeTranscriptionClient? realtimeClient,
  }) async {
    try {
      await ampSub?.cancel();
    } catch (_) {}
    try {
      await audioStreamSub?.cancel();
    } catch (_) {}
    try {
      await recorder.stopRecording();
    } catch (_) {}
    try {
      await realtimeClient?.close();
    } catch (_) {}
  }

  Future<void> _cleanupRealtime() async {
    final ampSub = _ampSub;
    _ampSub = null;
    final audioStreamSub = _audioStreamSub;
    _audioStreamSub = null;
    final realtimeClient = _realtimeClient;
    _realtimeClient = null;
    await _cleanupDetachedRecordingResources(
      ampSub: ampSub,
      audioStreamSub: audioStreamSub,
      realtimeClient: realtimeClient,
    );
    if (!_disposed) {
      levelNotifier.value = 0;
      smoothedLevelNotifier.value = 0;
    }
  }

  Future<void> _cleanupNonRealtimeRecording({
    required bool stopRecorder,
  }) async {
    final ampSub = _ampSub;
    _ampSub = null;
    try {
      await ampSub?.cancel();
    } catch (_) {}
    if (stopRecorder) {
      try {
        await recorder.stopRecording();
      } catch (_) {}
    }
    if (!_disposed) {
      levelNotifier.value = 0;
      smoothedLevelNotifier.value = 0;
    }
  }

  void _resetRecordingState({bool resetTranscribing = false}) {
    if (_disposed) return;
    try {
      content.setRecording(false);
    } catch (_) {}
    try {
      content.stopTimer();
    } catch (_) {}
    if (resetTranscribing) {
      try {
        content.setTranscribing(false);
      } catch (_) {}
    }
  }

  Future<void> _handleRealtimeFailure(
    Object error,
    ActiveRecordingSession session,
  ) async {
    if (!_isCurrentRecordingSession(session) || _realtimeFailureInProgress) {
      return;
    }
    _realtimeFailureInProgress = true;
    _activeRecordingSession = null;
    try {
      if (!_disposed) {
        content.appendLogLine('⚠️ Realtime Error: $error');
        showError('Realtime Error: $error');
      }
    } finally {
      try {
        await _cleanupRealtime();
      } finally {
        try {
          _resetRecordingState();
        } finally {
          _realtimeFailureInProgress = false;
        }
      }
    }
  }

  bool get outputModeLocked =>
      _startInProgressSession != null ||
      content.isRecording ||
      content.isTranscribing;

  Future<void> startRecording() async {
    if (_disposed) return;
    if (_startInProgressSession != null ||
        _activeRecordingSession != null ||
        _finalizingRecordingSession != null ||
        _realtimeFailureInProgress) {
      showError('Recording is already starting or active.');
      return;
    }
    final initialProvider = settings.provider;
    if (!initialProvider.supportsAudio) {
      showError('${initialProvider.brandName} does not support audio files.');
      return;
    }

    final isElevenLabsRealtime = initialProvider == AiProviderType.elevenLabs &&
        settings.elevenLabsRealtime;
    final isOpenAiRealtime =
        initialProvider == AiProviderType.openai && settings.openAiRealtime;
    final isGeminiRealtime =
        initialProvider == AiProviderType.gemini && settings.geminiRealtime;
    final isRealtime =
        isOpenAiRealtime || isElevenLabsRealtime || isGeminiRealtime;
    final targetLanguageCode = settings.targetLanguageCode;
    final transcriptionModel = isElevenLabsRealtime
        ? AiModelConfig.elevenLabsRealtimeTranscription
        : isGeminiRealtime
            ? AiModelConfig.geminiRealtimeTranscription
            : isOpenAiRealtime
                ? targetLanguageCode == 'auto'
                    ? AiModelConfig.openAiRealtimeTranscription
                    : AiModelConfig.openAiRealtimeTranslation
                : settings.transcriptionModel;
    final recordingKey = settings.activeApiKey;
    final session = ActiveRecordingSession(
      RecordingSessionMetadata(
        provider: initialProvider,
        isRealtime: isRealtime,
        targetLanguageCode: targetLanguageCode,
        apiKey: recordingKey,
        transcriptionModel: transcriptionModel,
        translationModel: settings.translationModel,
        summaryModel: settings.summaryModel,
        reasoningEffort: settings.reasoningEffort,
        outputMode: content.outputMode,
        dictationPrompt: settings.dictationPrompt,
        summaryPrompt: settings.summaryPrompt,
        localAiLlmUrl: settings.localAiLlmUrl,
        localAiWhisperUrl: settings.localAiWhisperUrl,
      ),
    );
    _startInProgressSession = session;
    _activeRecordingSession = session;
    notifyListeners();
    var nonRealtimeRecorderAcquired = false;

    Future<void> cleanupFailedStart() async {
      if (isRealtime) {
        await _cleanupRealtime();
      } else if (nonRealtimeRecorderAcquired) {
        await _cleanupNonRealtimeRecording(stopRecorder: true);
      }
    }

    try {
      if (playback.isPlaying) {
        await playback.stopAudio();
        _requireCurrentRecordingSession(session);
      }
      final hasPermission = await recorder.hasPermission();
      _requireCurrentRecordingSession(session);
      if (!hasPermission) {
        throw const AppException('Microphone permission is required.');
      }
      content.clearTranscription();

      if (isRealtime) {
        final realtimeBrand = isElevenLabsRealtime
            ? 'ElevenLabs'
            : isGeminiRealtime
                ? 'Gemini'
                : 'OpenAI';
        if (session.metadata.apiKey.trim().isEmpty) {
          throw AppException('Please add your $realtimeBrand API key first.');
        }

        final modelName = session.metadata.transcriptionModel;
        final StringBuffer logsBuffer = StringBuffer();

        void updateDisplayWithLogs(String transcriptText) {
          if (!_isCurrentRecordingSession(session)) return;
          final String logsStr = logsBuffer.toString();
          final String fullText = logsStr.isNotEmpty
              ? '```\n$logsStr────────────────────────────────────────\n```\n$transcriptText'
              : transcriptText;
          content.setCurrentTranscript(
            fullText,
            isSource: targetLanguageCode == 'auto',
          );
        }

        content.appendLogLine(
          '🔌 Connecting to $realtimeBrand Realtime WebSocket...',
        );
        logsBuffer.writeln(
          '🔌 Connecting to $realtimeBrand Realtime WebSocket...',
        );
        updateDisplayWithLogs("");

        await consent?.ensure(
          initialProvider,
          use: AiDataUse.liveAudio,
          dataType: 'live microphone audio',
          purpose: 'live transcription',
        );
        _requireCurrentRecordingSession(session);

        final realtimeClient = _realtimeClientFactory(initialProvider);
        _realtimeClient = realtimeClient;
        String finalizedTextAccumulated = "";
        final StringBuffer currentWordBuffer = StringBuffer();

        await realtimeClient.connect(
          apiKey: recordingKey,
          model: modelName,
          targetLanguageCode: targetLanguageCode,
          onTranscriptDelta: (delta) {
            if (!_isCurrentRecordingSession(session)) return;
            currentWordBuffer.write(delta);
            final transcriptText = (finalizedTextAccumulated.isNotEmpty)
                ? '$finalizedTextAccumulated${currentWordBuffer.toString()}'
                : currentWordBuffer.toString();
            updateDisplayWithLogs(transcriptText);
          },
          onTranscriptCompleted: (finalizedText) {
            if (!_isCurrentRecordingSession(session)) return;
            finalizedTextAccumulated = finalizedText;
            currentWordBuffer.clear();
            updateDisplayWithLogs(finalizedText);
          },
          onError: (err) {
            if (identical(_activeRecordingSession, session) &&
                session.markRealtimeDisconnected()) {
              unawaited(_handleRealtimeFailure(err, session));
            }
          },
          onConnected: () {
            if (!_isCurrentRecordingSession(session)) return;
            session.markRealtimeConnected();
            content.appendLogLine('⚡ Realtime connected!');
            logsBuffer.writeln('⚡ Realtime connected! (Model: $modelName)');
            updateDisplayWithLogs("");
          },
          onDisconnected: () {
            if (!_isCurrentRecordingSession(session)) return;
            content.appendLogLine('🔌 Realtime disconnected.');
            logsBuffer.writeln('🔌 Realtime disconnected.');
            final latestText = finalizedTextAccumulated.isNotEmpty
                ? finalizedTextAccumulated
                : currentWordBuffer.toString();
            if (latestText.isNotEmpty) {
              updateDisplayWithLogs(latestText);
            }
            if (identical(_activeRecordingSession, session) &&
                session.markRealtimeDisconnected()) {
              unawaited(
                _handleRealtimeFailure(
                  'The realtime connection was closed.',
                  session,
                ),
              );
            }
          },
        );
        _requireCurrentRecordingSession(session);
        if (!session.canStreamMicrophone) {
          throw const AppException(
            'The realtime connection closed before microphone startup.',
          );
        }

        final stream = await recorder.startAudioStream(
          sampleRate:
              (isElevenLabsRealtime || isGeminiRealtime) ? 16000 : 24000,
        );
        _requireCurrentRecordingSession(session);
        if (stream == null) {
          throw const AppException(
            'Recording could not be started (no permission or audio stream).',
          );
        }
        if (!session.canStreamMicrophone) {
          throw const AppException(
            'The realtime connection closed during microphone startup.',
          );
        }

        content.setRecording(true);
        content.startTimer();

        _ampSub?.cancel();
        _ampSub = recorder
            .levelStream(interval: const Duration(milliseconds: 60))
            .listen((lv) {
          if (!_isCurrentRecordingSession(session)) return;
          levelNotifier.value = lv;
          smoothedLevelNotifier.value =
              (smoothedLevelNotifier.value * 0.70) + (lv * 0.30);
        });

        _audioStreamSub = stream.listen((chunk) {
          if (identical(_activeRecordingSession, session) &&
              session.canStreamMicrophone) {
            if (consent != null &&
                !consent!.canTransferNow(initialProvider,
                    use: AiDataUse.liveAudio)) {
              unawaited(_handleRealtimeFailure(
                  'AI sharing permission withdrawn', session));
            } else {
              realtimeClient.sendAudioChunk(chunk);
            }
          }
        });

        content.appendLogLine('🎙️ Realtime recording & streaming started...');
        logsBuffer.writeln('🎙️ Realtime recording & streaming started...');
        updateDisplayWithLogs("");
      } else {
        await _preflightLocalAiForRecording(session);
        _requireCurrentRecordingSession(session);
        content.setTranscribing(false);
        nonRealtimeRecorderAcquired = true;
        await recorder.startRecording();
        _requireCurrentRecordingSession(session);
        final didStart = await recorder.isRecording();
        _requireCurrentRecordingSession(session);
        if (!didStart) {
          throw const AppException(
            'Recording could not be started on this device.',
          );
        }

        content.setRecording(true);
        content.startTimer();

        _ampSub?.cancel();
        _ampSub = recorder
            .levelStream(interval: const Duration(milliseconds: 60))
            .listen((lv) {
          if (!_isCurrentRecordingSession(session)) return;
          levelNotifier.value = lv;
          smoothedLevelNotifier.value =
              (smoothedLevelNotifier.value * 0.70) + (lv * 0.30);
        });
        content.appendLogLine('🎙️ Recording started...');
      }
    } on _RecordingStartCancelled {
      await cleanupFailedStart();
    } on AppException catch (e) {
      await cleanupFailedStart();
      if (identical(_activeRecordingSession, session)) {
        _activeRecordingSession = null;
      }
      if (!_disposed) {
        content.setRecording(false);
        content.setTranscribing(false);
        content.stopTimer();
        content.appendLogLine('⚠️ ${e.userMessage}');
        showError(e.userMessage);
      }
    } catch (e) {
      await cleanupFailedStart();
      if (identical(_activeRecordingSession, session)) {
        _activeRecordingSession = null;
      }
      if (!_disposed) {
        content.setRecording(false);
        content.setTranscribing(false);
        content.stopTimer();
        content.appendLogLine('⚠️ Recording not started: $e');
        showError('Microphone permission required or connection failed');
      }
    } finally {
      if (identical(_startInProgressSession, session)) {
        _startInProgressSession = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<bool> _preflightLocalAiForRecording(
    ActiveRecordingSession session,
  ) async {
    final metadata = session.metadata;
    if (metadata.provider != AiProviderType.localAi) return false;

    content.setTranscribing(true);
    content.appendLogLine('🔌 Checking Local AI before recording...');
    content.appendLogLine('• Whisper reachability...');
    final whisper = await _localAiWhisperCheck(
      endpoint: metadata.localAiWhisperUrl ?? '',
      model: metadata.transcriptionModel,
    );
    _requireCurrentRecordingSession(session);
    content.appendLogLine('✅ ${whisper.message}');

    content.appendLogLine('• LLM reachability...');
    final llm = await _localAiLlmCheck(
      endpoint: metadata.localAiLlmUrl ?? '',
      model: metadata.summaryModel,
    );
    _requireCurrentRecordingSession(session);
    content.appendLogLine('✅ ${llm.message}');
    return true;
  }

  static String cleanTranscriptText(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.startsWith('```')) {
      final endIndex = trimmed.indexOf('```', 3);
      if (endIndex != -1) {
        final contentIndex = endIndex + 3;
        if (contentIndex < trimmed.length) {
          return trimmed.substring(contentIndex).trim();
        }
        return '';
      }
    }
    return trimmed;
  }

  Future<void> stopAndTranscribe() {
    final session = _activeRecordingSession;
    if (session == null) {
      return _stopRecordingWithoutSession();
    }

    final currentFinalization = _recordingFinalization;
    if (identical(_finalizingRecordingSession, session) &&
        currentFinalization != null) {
      return currentFinalization;
    }

    final completion = Completer<void>();
    _finalizingRecordingSession = session;
    _recordingFinalization = completion.future;
    unawaited(_finalizeRecordingSession(session, completion));
    return completion.future;
  }

  /// iOS v1 does not record audio while the app is in the background.
  Future<void> stopRecordingForAppInactivity() async {
    final starting = _startInProgressSession;
    if (starting != null && !content.isRecording) {
      starting.markStopping();
      if (identical(_activeRecordingSession, starting)) {
        _activeRecordingSession = null;
      }
      return;
    }
    if (content.isRecording) {
      await stopAndTranscribe();
    }
  }

  Future<void> _stopRecordingWithoutSession() async {
    if (content.isRecording) {
      await recorder.stopRecording();
      content.setRecording(false);
      content.stopTimer();
    }
  }

  Future<void> _finalizeRecordingSession(
    ActiveRecordingSession session,
    Completer<void> completion,
  ) async {
    Object? failure;
    StackTrace? failureStackTrace;
    try {
      await _stopAndTranscribeSession(session);
    } catch (error, stackTrace) {
      failure = error;
      failureStackTrace = stackTrace;
    } finally {
      if (identical(_activeRecordingSession, session)) {
        _activeRecordingSession = null;
      }
      if (identical(_finalizingRecordingSession, session)) {
        _finalizingRecordingSession = null;
        _recordingFinalization = null;
      }
    }

    if (failure == null) {
      completion.complete();
    } else {
      completion.completeError(failure, failureStackTrace);
    }
  }

  Future<void> _stopAndTranscribeSession(
    ActiveRecordingSession session,
  ) async {
    final metadata = session.metadata;
    session.markStopping();

    try {
      if (metadata.isRealtime) {
        String? text;
        try {
          // Stop the microphone stream immediately to stop sending chunks.
          final audioStreamSub = _audioStreamSub;
          await audioStreamSub?.cancel();
          if (identical(_audioStreamSub, audioStreamSub)) {
            _audioStreamSub = null;
          }

          await recorder.stopRecording();
          await _realtimeClient?.finishAudio();

          // Wait briefly for final transcription or translation chunks.
          await _waitForRealtimeFinalization(
            const Duration(milliseconds: 2500),
          );
          text = content.currentTranscriptValue;
        } finally {
          try {
            await _cleanupRealtime();
          } finally {
            if (!_disposed) {
              content.setRecording(false);
              content.stopTimer();
            }
          }
        }

        final finalizedText = text;
        if (finalizedText.trim().isEmpty) {
          content.appendLogLine('⚠️ Realtime transcript is empty.');
          return;
        }

        content.setTranscribing(true);

        final cleanedText = cleanTranscriptText(finalizedText);
        content.setCurrentTranscript(
          cleanedText,
          isSource: metadata.targetLanguageCode == 'auto',
        );

        await _saveToHistory(cleanedText, metadata.targetLanguageCode);

        final ai = aiFactory.create(
          metadata.provider,
          settings: settings,
          localAiLlmUrl: metadata.localAiLlmUrl,
          localAiWhisperUrl: metadata.localAiWhisperUrl,
        );
        if (metadata.outputMode == OutputMode.polish &&
            metadata.provider.supportsSummary) {
          await _polishRecordingResult(ai, cleanedText, metadata);
        } else if (metadata.outputMode == OutputMode.summary &&
            metadata.provider.supportsSummary) {
          final summary = await _summarize(
            ai,
            cleanedText,
            provider: metadata.provider,
            apiKey: metadata.apiKey,
            summaryModel: metadata.summaryModel,
            reasoningEffort: metadata.reasoningEffort,
            targetLanguageCode: metadata.targetLanguageCode,
            summaryPrompt: metadata.summaryPrompt,
            localAiLlmUrl: metadata.localAiLlmUrl,
          );
          try {
            await content.addToClipboard(summary);
            showSuccess('Copied to clipboard');
          } catch (_) {}
        } else {
          content.setOutputMode(OutputMode.transcription);
          try {
            await content.addToClipboard(cleanedText);
            showSuccess('Copied to clipboard');
          } catch (_) {}
        }

        _logFinalResponse(cleanedText);
      } else {
        String? path;
        try {
          path = await recorder.stopRecording();
        } finally {
          await _cleanupNonRealtimeRecording(stopRecorder: false);
          _resetRecordingState();
        }
        if (path == null) {
          content.appendLogLine('⚠️ Recording path is null.');
          return;
        }

        content.setTranscribing(true);

        final text = await _transcribeAudio(
          path,
          'audio.m4a',
          'audio/m4a',
          localAiPreflightDone: metadata.provider == AiProviderType.localAi,
          provider: metadata.provider,
          apiKey: metadata.apiKey,
          transcriptionModel: metadata.transcriptionModel,
          localAiLlmUrl: metadata.localAiLlmUrl,
          localAiWhisperUrl: metadata.localAiWhisperUrl,
        );
        content.setCurrentTranscript(text, isSource: true);

        final ai = aiFactory.create(
          metadata.provider,
          settings: settings,
          localAiLlmUrl: metadata.localAiLlmUrl,
          localAiWhisperUrl: metadata.localAiWhisperUrl,
        );
        final translated = await _translateIfNeeded(
          ai,
          text,
          metadata.targetLanguageCode,
          provider: metadata.provider,
          apiKey: metadata.apiKey,
          translationModel: metadata.translationModel,
          reasoningEffort: metadata.reasoningEffort,
          localAiLlmUrl: metadata.localAiLlmUrl,
        );
        if (metadata.targetLanguageCode != 'auto') {
          content.setCurrentTranscript(translated);
        }

        await _saveToHistory(translated, metadata.targetLanguageCode);

        if (metadata.outputMode == OutputMode.polish &&
            metadata.provider.supportsSummary) {
          await _polishRecordingResult(ai, translated, metadata);
        } else if (metadata.outputMode == OutputMode.summary) {
          final summary = await _summarize(
            ai,
            translated,
            provider: metadata.provider,
            apiKey: metadata.apiKey,
            summaryModel: metadata.summaryModel,
            reasoningEffort: metadata.reasoningEffort,
            targetLanguageCode: metadata.targetLanguageCode,
            summaryPrompt: metadata.summaryPrompt,
            localAiLlmUrl: metadata.localAiLlmUrl,
          );
          try {
            await content.addToClipboard(summary);
            showSuccess('Copied to clipboard');
          } catch (_) {}
        } else {
          try {
            await content.addToClipboard(translated);
            showSuccess('Copied to clipboard');
          } catch (_) {}
        }

        _logFinalResponse(translated);
      }
    } on AppException catch (e) {
      if (!_disposed) {
        content.appendLogLine('⚠️ ${e.userMessage}');
        showError(e.userMessage);
      }
    } catch (e) {
      if (!_disposed) {
        content.appendLogLine('⚠️ $e');
        showError('Transcription failed');
      }
    } finally {
      _resetRecordingState(resetTranscribing: true);
    }
  }

  Future<void> reprocessOriginalTranscript() async {
    final src = content.sourceTranscriptValue.trim();
    if (src.isEmpty) return;
    if (!settings.provider.supportsTranslation) {
      showError('${settings.provider.brandName} does not support translation.');
      return;
    }

    if (!settings.hasActiveApiKey) {
      showError(settings.missingProviderConfigMessage);
      return;
    }

    final generation = ++_reprocessGeneration;
    final polishGeneration = ++_polishGeneration;
    final polishProviderKey = settings.activeApiKey;
    _reprocessDocumentRevision = content.documentRevision;
    _activeReprocessGeneration = generation;
    content.clearLog();
    content.setTranscribing(true);

    final StringBuffer logsBuffer = StringBuffer();

    void updateDisplayWithLogs(String textVal) {
      final String logsStr = logsBuffer.toString();
      final String fullText = logsStr.isNotEmpty
          ? '```\n$logsStr────────────────────────────────────────\n```\n$textVal'
          : textVal;
      content.setCurrentTranscript(fullText, isSource: false);
    }

    try {
      final String providerName = settings.provider.brandName;
      final String targetLanguage = settings.targetLanguageCode;

      logsBuffer.writeln('🔌 Connecting to AI translation service...');
      updateDisplayWithLogs(src);
      final reprocessModel = settings.translationModel;
      logsBuffer.writeln('🤖 Model: $reprocessModel ($providerName)');
      updateDisplayWithLogs(src);
      logsBuffer.writeln('🔄 Re-processing original text...');
      updateDisplayWithLogs(src);
      logsBuffer.writeln('🌍 Translating to language: $targetLanguage...');
      updateDisplayWithLogs(src);

      final ai = aiFactory.create(settings.provider, settings: settings);
      final translated = await _translateIfNeeded(
        ai,
        src,
        settings.targetLanguageCode,
        reprocessGeneration: generation,
      );
      if (!_isCurrentReprocess(generation)) return;

      logsBuffer.writeln('✅ Translation completed successfully!');
      updateDisplayWithLogs(translated);

      // Briefly keep the completed log visible before clearing it.
      await Future.delayed(const Duration(milliseconds: 800));
      if (!_isCurrentReprocess(generation)) return;

      content.setCurrentTranscript(translated, isSource: false);
      await content.updateActiveHistoryAndPersist(
        transcript: translated,
        text: translated,
        language: settings.targetLanguageCode,
        clearPolish: true,
        mode: OutputMode.transcription.name,
      );
      if (!_isCurrentReprocess(generation)) return;

      if (content.outputMode == OutputMode.polish) {
        final polished = await _polish(ai, translated,
            provider: settings.provider,
            apiKey: polishProviderKey,
            model: settings.summaryModel,
            prompt: settings.dictationPrompt,
            reasoningEffort: settings.reasoningEffort,
            localAiLlmUrl: settings.localAiLlmUrl,
            generation: polishGeneration,
            documentRevision: content.documentRevision,
            historyId: content.activeHistoryId);
        if (!_isCurrentReprocess(generation) || polished == null) return;
        try {
          await content.addToClipboard(polished);
          if (_isCurrentReprocess(generation)) {
            showSuccess('Copied to clipboard');
          }
        } catch (_) {}
      } else if (content.isSummaryMode &&
          content.currentSummaryValue.isNotEmpty) {
        final summary = await _summarize(
          ai,
          translated,
          reprocessGeneration: generation,
        );
        if (!_isCurrentReprocess(generation)) return;
        try {
          await content.addToClipboard(summary);
          if (_isCurrentReprocess(generation)) {
            showSuccess('Copied to clipboard');
          }
        } catch (_) {}
      } else {
        try {
          await content.addToClipboard(translated);
          if (_isCurrentReprocess(generation)) {
            showSuccess('Copied to clipboard');
          }
        } catch (_) {}
      }

      if (_isCurrentReprocess(generation)) _logFinalResponse(translated);
    } on AppException catch (e) {
      if (!_isCurrentReprocess(generation)) return;
      logsBuffer.writeln('⚠️ Error: ${e.userMessage}');
      updateDisplayWithLogs(src);
      showError(e.userMessage);
    } catch (e) {
      if (!_isCurrentReprocess(generation)) return;
      logsBuffer.writeln('⚠️ Error: $e');
      updateDisplayWithLogs(src);
      showError('Re-processing failed');
    } finally {
      if (_isCurrentReprocess(generation)) content.setTranscribing(false);
      if (_activeReprocessGeneration == generation) {
        _activeReprocessGeneration = null;
      }
    }
  }

  Future<void> togglePlayback({
    required TtsService tts,
    required void Function(String) showProgressToast,
    required void Function() hideProgressToast,
    required void Function(String) replaceProgressToast,
    required void Function(String) showSuccess,
  }) async {
    final playbackText = content.currentPlaybackText;
    if (playbackText.isEmpty) return;

    if (playback.isPlaying) {
      await playback.pauseAudio();
      showSuccess("Paused");
      return;
    }

    if (playback.canResumeCurrentAudio(
      playbackText,
      settings.provider,
      openAiVoice: "alloy",
      geminiVoice: "Zephyr",
      xaiVoice: "eve",
      elevenLabsVoice: settings.elevenLabsVoiceId,
    )) {
      await playback.resumeAudio();
    } else {
      final cached = playback.hasCachedSummaryAudio(
        playbackText,
        settings.provider,
        voice: settings.ttsCacheVoice,
      );
      Timer? waitTimer;
      if (!cached) {
        showProgressToast(
          "Sending via API to ${settings.provider.brandName} TTS Service",
        );
        final wait = Stopwatch()..start();
        waitTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (playback.isAudioLoading) {
            replaceProgressToast(
              "Waiting for speech response (${wait.elapsed.inSeconds}s)",
            );
          }
        });
      }
      final lang = settings.targetLanguageCode == 'auto'
          ? 'en'
          : settings.targetLanguageCode;
      try {
        final speechKey = settings.activeApiKey;
        await playback.playSummary(
          tts: tts,
          text: playbackText,
          provider: settings.provider,
          activeApiKey: speechKey,
          openAiVoice: "alloy",
          geminiVoice: "Zephyr",
          xaiVoice: "eve",
          elevenLabsVoice: settings.elevenLabsVoiceId,
          languageCode: lang,
        );
      } finally {
        waitTimer?.cancel();
        hideProgressToast();
      }
    }
    final size = playback.cachedSummaryAudioSize(
      playbackText,
      settings.provider,
      openAiVoice: "alloy",
      geminiVoice: "Zephyr",
      xaiVoice: "eve",
      elevenLabsVoice: settings.elevenLabsVoiceId,
    );
    if (size != null && size > 0) {
      final mb = size / (1024 * 1024);
      showSuccess("Playing ${mb.toStringAsFixed(2)} MB Audio ...");
    } else {
      showSuccess("Playing");
    }
  }
}

class _RecordingStartCancelled implements Exception {
  const _RecordingStartCancelled();
}
