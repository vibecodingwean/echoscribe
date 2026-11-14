import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:echoscribe/models/app_exception.dart';

typedef SpeechWebSocketConnector = Future<WebSocket> Function(
  String url, {
  Map<String, dynamic>? headers,
  HttpClient? customClient,
});

/// Generates one complete WAV file from Realtime's 24 kHz mono PCM16 output.
class OpenAiRealtimeSpeech {
  OpenAiRealtimeSpeech({
    SpeechWebSocketConnector? connector,
    HttpClient Function()? httpClientFactory,
  })  : _connector = connector ?? WebSocket.connect,
        _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final SpeechWebSocketConnector _connector;
  final HttpClient Function() _httpClientFactory;

  Future<Uint8List> generate({
    required String apiKey,
    required String text,
    required String model,
    required String voice,
    required Duration timeout,
    bool Function()? canTransferNow,
  }) async {
    final result = Completer<Uint8List>();
    final pcm = BytesBuilder(copy: false);
    final httpClient = _httpClientFactory();
    WebSocket? socket;
    StreamSubscription<dynamic>? subscription;
    var responseRequested = false;
    final timer = Timer(timeout, () {
      if (!result.isCompleted) {
        result.completeError(const NetworkException(
            'Speech service did not respond in time. Please try again.'));
        httpClient.close(force: true);
        socket?.close();
      }
    });

    try {
      final url = Uri.https('api.openai.com', '/v1/realtime', {'model': model})
          .replace(scheme: 'wss');
      unawaited(_connector(url.toString(),
              headers: {'Authorization': 'Bearer $apiKey'},
              customClient: httpClient)
          .then<void>((connected) {
        if (result.isCompleted) {
          connected.close();
          return;
        }
        socket = connected;
        subscription = connected.listen((raw) {
          if (result.isCompleted || raw is! String) return;
          try {
            final event = jsonDecode(raw) as Map<String, dynamic>;
            switch (event['type']) {
              case 'session.updated':
                if (canTransferNow != null && !canTransferNow()) {
                  throw const AppException(
                      'Permission was withdrawn before speech generation.');
                }
                if (responseRequested) return;
                responseRequested = true;
                connected.add(jsonEncode({
                  'type': 'response.create',
                  'response': {
                    'conversation': 'none',
                    'output_modalities': ['audio'],
                    'instructions': 'Read the provided text aloud verbatim in the '
                        'language in which it is written. Pronounce each word '
                        'and diacritic correctly for that language. Preserve '
                        'every word, inflection, and number. Do not translate, '
                        'paraphrase, answer, or add commentary.',
                    'input': [
                      {
                        'type': 'message',
                        'role': 'user',
                        'content': [
                          {'type': 'input_text', 'text': text}
                        ],
                      }
                    ],
                  },
                }));
              case 'response.output_audio.delta':
                if (!responseRequested) return;
                final delta = event['delta'];
                if (delta is! String) {
                  throw const FormatException('Missing audio');
                }
                pcm.add(base64Decode(delta));
              case 'response.done':
                if (!responseRequested) return;
                final response = event['response'];
                final status = response is Map ? response['status'] : null;
                if (status != 'completed') {
                  final details =
                      response is Map ? response['status_details'] : null;
                  final error = details is Map ? details['error'] : null;
                  final message = error is Map ? error['message'] : null;
                  throw AppException(message is String && message.isNotEmpty
                      ? message
                      : 'OpenAI speech generation did not complete.');
                }
                final audio = pcm.takeBytes();
                if (audio.isEmpty) throw const EmptyResultException();
                result.complete(_wavFromPcm(audio));
              case 'error':
                final error = event['error'];
                final message = error is Map ? error['message'] : null;
                throw AppException(message is String && message.isNotEmpty
                    ? message
                    : 'OpenAI speech generation failed.');
            }
          } catch (error) {
            if (!result.isCompleted) result.completeError(error);
          }
        }, onError: (Object error) {
          if (!result.isCompleted) result.completeError(error);
        }, onDone: () {
          if (!result.isCompleted) {
            result.completeError(const NetworkException(
                'Speech connection closed before audio completed.'));
          }
        });
        connected.add(jsonEncode({
          'type': 'session.update',
          'session': {
            'type': 'realtime',
            'output_modalities': ['audio'],
            'audio': {
              'input': {'turn_detection': null},
              'output': {
                'voice': voice,
                'format': {'type': 'audio/pcm', 'rate': 24000},
              },
            },
          },
        }));
      }).catchError((Object error) {
        if (!result.isCompleted) result.completeError(error);
      }));
      return await result.future;
    } finally {
      timer.cancel();
      httpClient.close(force: true);
      await subscription?.cancel();
      await socket?.close();
    }
  }

  static Uint8List _wavFromPcm(Uint8List pcm) {
    if (pcm.length.isOdd || pcm.length > 0xffffffff - 36) {
      throw const FormatException('Invalid PCM audio length');
    }
    final wav = Uint8List(44 + pcm.length);
    final header = ByteData.sublistView(wav);
    wav.setRange(0, 4, ascii.encode('RIFF'));
    header.setUint32(4, 36 + pcm.length, Endian.little);
    wav.setRange(8, 12, ascii.encode('WAVE'));
    wav.setRange(12, 16, ascii.encode('fmt '));
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, 24000, Endian.little);
    header.setUint32(28, 48000, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    wav.setRange(36, 40, ascii.encode('data'));
    header.setUint32(40, pcm.length, Endian.little);
    wav.setRange(44, wav.length, pcm);
    return wav;
  }
}
