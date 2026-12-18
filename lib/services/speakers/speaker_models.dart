enum SpeakerSource {
  none,
  nativeApi,
  syntheticSummary,
}

class SpeakerTurn {
  const SpeakerTurn({
    required this.speaker,
    required this.text,
    this.startSec,
  });

  final String speaker;
  final String text;
  final double? startSec;
}

class SpeakerLabeledTranscript {
  const SpeakerLabeledTranscript({
    required this.text,
    required this.source,
    this.turns = const [],
  });

  final String text;
  final SpeakerSource source;
  final List<SpeakerTurn> turns;
}

/// Dedicated Gemini file STT (`gemini-transcribe-1`) supports native diarization.
/// Live (`-live`) may omit meeting diarization; still parse labels if present.
bool modelSupportsNativeSpeakers(String modelId) {
  return isGeminiDedicatedTranscribeModel(modelId);
}

bool isGeminiDedicatedTranscribeModel(String modelId) {
  final id = modelId.trim().toLowerCase().replaceFirst(RegExp(r'^models/'), '');
  return id == 'gemini-transcribe-1' || id == 'gemini-3.5-transcribe';
}
