import "dart:async";
import "dart:convert";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:echoscribe/models/transcription_item.dart";
import "package:echoscribe/models/enums.dart";
import "package:echoscribe/services/url_content_service.dart";
import "package:echoscribe/utils/playback_text_formatter.dart";

typedef HistoryWriter = Future<void> Function(String encodedHistory);

class ContentState extends ChangeNotifier {
  ContentState({HistoryWriter? historyWriter})
      : _historyWriter = historyWriter ?? _writeHistoryToPreferences;

  final HistoryWriter _historyWriter;
  Future<void> _historySaveQueue = Future<void>.value();
  Future<void> _modeSaveQueue = Future<void>.value();
  int _documentRevision = 0;
  int get documentRevision => _documentRevision;

  OutputMode _outputMode = OutputMode.transcription;
  bool _isRecording = false;
  bool _isTranscribing = false;
  bool _isGeneratingImage = false;

  final ValueNotifier<String> currentTranscript = ValueNotifier("");
  final ValueNotifier<String> sourceTranscript = ValueNotifier("");
  final ValueNotifier<String> currentSummary = ValueNotifier("");
  final ValueNotifier<String> currentPolish = ValueNotifier("");
  final ValueNotifier<Uint8List?> currentImageBytes = ValueNotifier(null);

  String get currentTranscriptValue => currentTranscript.value;
  String get sourceTranscriptValue => sourceTranscript.value;
  String get currentSummaryValue => currentSummary.value;
  String get currentPolishValue => currentPolish.value;
  String get currentPlaybackText => isSummaryMode
      ? PlaybackTextFormatter.summary(currentSummaryValue)
      : _outputMode == OutputMode.polish
          ? PlaybackTextFormatter.transcript(currentPolishValue)
          : PlaybackTextFormatter.transcript(currentTranscriptValue);

  bool canPlayTts(AiProviderType provider) =>
      provider.supportsTts && currentPlaybackText.isNotEmpty;

  String? _activeHistoryId;
  final List<TranscriptionItem> _history = <TranscriptionItem>[];

  final ValueNotifier<Duration> recordDuration = ValueNotifier(Duration.zero);
  final ValueNotifier<String> logText = ValueNotifier("");
  Timer? _timer;

  OutputMode get outputMode => _outputMode;
  bool get isSummaryMode => _outputMode == OutputMode.summary;
  static const _outputModeKey = 'main_output_mode';

  Future<void> loadOutputMode() async {
    await _modeSaveQueue;
    final prefs = await SharedPreferences.getInstance();
    _outputMode = OutputMode.fromString(
        prefs.getString(_outputModeKey) ?? OutputMode.transcription.name);
    notifyListeners();
  }

  void setOutputMode(OutputMode mode) {
    if (_outputMode == mode) return;
    _outputMode = mode;
    notifyListeners();
    _modeSaveQueue = _modeSaveQueue.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_outputModeKey, mode.name);
    }).catchError((_) {});
  }

  bool get isRecording => _isRecording;
  void setRecording(bool value) {
    _isRecording = value;
    notifyListeners();
  }

  bool get isTranscribing => _isTranscribing;
  void setTranscribing(bool value) {
    _isTranscribing = value;
    notifyListeners();
  }

  bool get isGeneratingImage => _isGeneratingImage;
  void setGeneratingImage(bool value) {
    _isGeneratingImage = value;
    notifyListeners();
  }

  void setCurrentTranscript(String text, {bool isSource = false}) {
    if (isSource) _documentRevision++;
    if (isSource || currentTranscript.value != text) {
      currentPolish.value = '';
    }
    currentTranscript.value = text;
    if (isSource) {
      sourceTranscript.value = text;
    }
    notifyListeners(); // Still notify for general state changes if needed
  }

  void setSourceTranscript(String text) {
    _documentRevision++;
    currentPolish.value = '';
    sourceTranscript.value = text;
    notifyListeners();
  }

  void setCurrentSummary(String text) {
    currentSummary.value = text;
    notifyListeners();
  }

  void setCurrentPolish(String text) {
    currentPolish.value = text;
    notifyListeners();
  }

  void setCurrentImageBytes(Uint8List? bytes) {
    currentImageBytes.value = bytes;
    notifyListeners();
  }

  void clearTranscription() {
    _documentRevision++;
    currentTranscript.value = "";
    sourceTranscript.value = "";
    currentSummary.value = "";
    currentPolish.value = "";
    currentImageBytes.value = null;
    logText.value = "";
    notifyListeners();
  }

  void appendLogLine(String line) {
    if (logText.value.isEmpty) {
      logText.value = line;
    } else {
      logText.value = "${logText.value}\n$line";
    }
  }

  void clearLog() {
    logText.value = "";
  }

  Future<void> addToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  String? get activeHistoryId => _activeHistoryId;
  void setActiveHistory(String? id) {
    _activeHistoryId = id;
    notifyListeners();
  }

  static const _historyKey = 'transcription_history';

  List<TranscriptionItem> get history => List.unmodifiable(_history);

  Future<void> loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = (json.decode(raw) as List).cast<Map<String, dynamic>>();
      _history.clear();
      _history.addAll(list.map(TranscriptionItem.fromJson));
      notifyListeners();
    } catch (_) {}
  }

  static Future<void> _writeHistoryToPreferences(String encoded) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_historyKey, encoded);
  }

  Future<void> _queueHistorySave() {
    final encoded = json.encode(_history.map((e) => e.toJson()).toList());
    final operation = _historySaveQueue.then(
      (_) => _historyWriter(encoded),
    );
    _historySaveQueue = operation.then<void>(
      (_) {},
      onError: (_, __) {},
    );
    return operation;
  }

  void _queueHistorySaveWithoutWaiting() {
    unawaited(_queueHistorySave().catchError((_) {}));
  }

  String? _cachedUrlForHistoryItem(TranscriptionItem item) {
    final t = item.transcript ?? "";
    final isSummary =
        (item.mode == OutputMode.summary.name) || (item.summary != null);
    if (!isSummary || t.isEmpty) return null;
    final uri = Uri.tryParse(t);
    if (uri == null ||
        (uri.scheme != "http" && uri.scheme != "https") ||
        uri.host.isEmpty) {
      return null;
    }
    return t;
  }

  void addHistory(TranscriptionItem item) {
    _addHistory(item);
    _queueHistorySaveWithoutWaiting();
  }

  Future<void> addHistoryAndPersist(
    TranscriptionItem item, {
    bool setActive = false,
  }) {
    _addHistory(item, setActive: setActive);
    return _queueHistorySave();
  }

  void _addHistory(TranscriptionItem item, {bool setActive = false}) {
    _history.insert(0, item);
    if (setActive) _activeHistoryId = item.id;
    notifyListeners();
  }

  void updateActiveHistory(
      {String? transcript,
      String? summary,
      String? polish,
      bool clearPolish = false,
      String? rawTranscript,
      String? mode,
      String? text,
      DateTime? createdAt,
      Duration? duration,
      String? language}) {
    final changed = _updateActiveHistory(
      transcript: transcript,
      summary: summary,
      polish: polish,
      clearPolish: clearPolish,
      rawTranscript: rawTranscript,
      mode: mode,
      text: text,
      createdAt: createdAt,
      duration: duration,
      language: language,
    );
    if (changed) _queueHistorySaveWithoutWaiting();
  }

  Future<void> updateActiveHistoryAndPersist({
    String? transcript,
    String? summary,
    String? polish,
    bool clearPolish = false,
    String? rawTranscript,
    String? mode,
    String? text,
    DateTime? createdAt,
    Duration? duration,
    String? language,
  }) {
    final changed = _updateActiveHistory(
      transcript: transcript,
      summary: summary,
      polish: polish,
      clearPolish: clearPolish,
      rawTranscript: rawTranscript,
      mode: mode,
      text: text,
      createdAt: createdAt,
      duration: duration,
      language: language,
    );
    return changed ? _queueHistorySave() : Future<void>.value();
  }

  bool _updateActiveHistory({
    String? transcript,
    String? summary,
    String? polish,
    bool clearPolish = false,
    String? rawTranscript,
    String? mode,
    String? text,
    DateTime? createdAt,
    Duration? duration,
    String? language,
  }) {
    if (_activeHistoryId == null) return false;
    final idx = _history.indexWhere((e) => e.id == _activeHistoryId);
    if (idx == -1) return false;
    final current = _history[idx];
    _history[idx] = current.copyWith(
      transcript: transcript ?? current.transcript,
      summary: summary ?? current.summary,
      polish: polish,
      clearPolish: clearPolish,
      rawTranscript: rawTranscript ?? current.rawTranscript,
      mode: mode ?? current.mode,
      text: text ?? current.text,
      createdAt: createdAt ?? current.createdAt,
      duration: duration ?? current.duration,
      language: language ?? current.language,
    );
    notifyListeners();
    return true;
  }

  void deleteHistoryItem(String id) {
    for (final item in _history.where((e) => e.id == id)) {
      final cachedUrl = _cachedUrlForHistoryItem(item);
      if (cachedUrl != null) {
        UrlContentService.removeCached(cachedUrl);
      }
    }
    _history.removeWhere((e) => e.id == id);
    if (_activeHistoryId == id) _activeHistoryId = null;
    notifyListeners();
    _queueHistorySaveWithoutWaiting();
  }

  void clearHistory() {
    UrlContentService.clearCache();
    _history.clear();
    _activeHistoryId = null;
    notifyListeners();
    _queueHistorySaveWithoutWaiting();
  }

  void startTimer() {
    recordDuration.value = Duration.zero;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      recordDuration.value += const Duration(seconds: 1);
    });
  }

  void stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    recordDuration.dispose();
    logText.dispose();
    currentTranscript.dispose();
    sourceTranscript.dispose();
    currentSummary.dispose();
    currentPolish.dispose();
    currentImageBytes.dispose();
    super.dispose();
  }
}
