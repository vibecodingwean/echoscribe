import 'dart:typed_data';

abstract class AiProvider {
  Future<String> summarize({
    required String apiKey,
    required String text,
    required String model,
    required String targetLanguageCode,
    String? summaryPrompt,
    bool polish = false,
    String? reasoningEffort,
  });

  Future<String> translate({
    required String apiKey,
    required String text,
    required String targetLanguageCode,
    required String model,
    String? reasoningEffort,
  });

  Future<String> transcribe({
    required String apiKey,
    required String filePath,
    required String fileName,
    required String mimeType,
    required String model,
  });

  Future<Uint8List> generateImage({
    required String apiKey,
    required String prompt,
    required String model,
  });
}
