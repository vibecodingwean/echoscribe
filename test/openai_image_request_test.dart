import 'dart:convert';

import 'package:echoscribe/config/prompts.dart';
import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/services/image_service.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('the image button keeps using Sunburst regardless of the text Pro flag',
      () {
    final settings = SettingsState()..setProvider(AiProviderType.openai);
    expect(settings.openAiPro, isFalse);
    expect(settings.imageModel, AiModelConfig.openAiImagePro);
    settings.setOpenAiPro(true);
    expect(settings.imageModel, AiModelConfig.openAiImagePro);
  });

  for (final model in [
    AiModelConfig.openAiImagePro,
    AiModelConfig.openAiImageFast,
  ]) {
    test('$model uses the existing request shape and decodes the result',
        () async {
      final bytes = [137, 80, 78, 71];
      final client = MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.toString(),
            'https://api.openai.com/v1/images/generations');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body, {
          'model': model,
          'prompt': 'A blue circle',
        });
        return http.Response(
          jsonEncode({
            'data': [
              {'b64_json': base64Encode(bytes)}
            ]
          }),
          200,
        );
      });

      final result = await http.runWithClient(
        () => ImageService().generateImageOpenAI(
          apiKey: 'test-key',
          prompt: 'A blue circle',
          model: model,
        ),
        () => client,
      );
      expect(result, bytes);
    });
  }

  test('unrelated OpenAI image model arguments retain their request shape',
      () async {
    final client = MockClient((request) async {
      expect(jsonDecode(request.body), {
        'model': 'legacy-model',
        'prompt': 'A blue circle',
      });
      return http.Response(
        jsonEncode({
          'data': [
            {
              'b64_json': base64Encode([1])
            }
          ]
        }),
        200,
      );
    });
    await http.runWithClient(
      () => ImageService().generateImageOpenAI(
        apiKey: 'test-key',
        prompt: 'A blue circle',
        model: 'legacy-model',
      ),
      () => client,
    );
  });
}
