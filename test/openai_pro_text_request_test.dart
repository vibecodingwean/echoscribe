import 'dart:convert';

import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/services/summary_service.dart';
import 'package:echoscribe/services/translation_service.dart';
import 'package:echoscribe/state/settings_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('OpenAI Pro settings reach summary and translation requests', () async {
    final settings = SettingsState()
      ..setProvider(AiProviderType.openai)
      ..setOpenAiPro(true);
    final requests = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      expect(
          request.url.toString(), 'https://api.openai.com/v1/chat/completions');
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'Result'}
            }
          ]
        }),
        200,
      );
    });

    await http.runWithClient(() async {
      expect(
        await SummaryService().summarizeOpenAI(
          apiKey: 'test-key',
          text: 'A short note',
          model: settings.summaryModel,
          reasoningEffort: settings.reasoningEffort,
        ),
        'Result',
      );
      expect(
        await TranslationService().translateOpenAI(
          apiKey: 'test-key',
          text: 'A short note',
          targetLanguageCode: 'de',
          model: settings.translationModel,
          reasoningEffort: settings.reasoningEffort,
        ),
        'Result',
      );
    }, () => client);

    expect(requests, hasLength(2));
    for (final request in requests) {
      expect(request['model'], 'gpt-6.2-astra');
      expect(request['reasoning_effort'], 'medium');
    }
  });
}
