import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:echoscribe/models/app_exception.dart';
import 'package:echoscribe/models/enums.dart';
import 'package:echoscribe/services/openai_realtime_speech.dart';
import 'package:echoscribe/services/provider_consent_service.dart';
import 'package:echoscribe/services/tts_service.dart';
import 'package:echoscribe/state/playback_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in <String>{
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    }) {
      messenger.setMockMethodCallHandler(
          MethodChannel(channel), (_) async => null);
    }
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
      'Realtime speech sends text after session update and returns ordered WAV',
      () async {
    final socket = _SpeechSocket();
    late String url;
    late Map<String, dynamic> capturedHeaders;
    final service = TtsService(openAiSpeech: OpenAiRealtimeSpeech(
      connector: (uri, {headers, customClient}) async {
        url = uri;
        capturedHeaders = headers!;
        return socket;
      },
    ));
    final future = service.generateSpeechOpenAI(
        apiKey: 'test-key', text: '  Read this.  ');
    await _until(() => socket.sent.isNotEmpty);
    expect(url, 'wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini');
    expect(capturedHeaders['Authorization'], 'Bearer test-key');
    expect(socket.sent.single['type'], 'session.update');
    final session = socket.sent.single['session'] as Map<String, dynamic>;
    expect(session['output_modalities'], ['audio']);
    expect((session['audio'] as Map)['output'], {
      'voice': 'alloy',
      'format': {'type': 'audio/pcm', 'rate': 24000}
    });
    socket.send({'type': 'session.updated'});
    await _until(() => socket.sent.length == 2);
    expect(socket.sent[1]['type'], 'response.create');
    final response = socket.sent[1]['response'] as Map;
    expect(response['conversation'], 'none');
    expect(((response['input'] as List).single['content'] as List).single,
        {'type': 'input_text', 'text': 'Read this.'});
    expect(response['output_modalities'], ['audio']);
    // Duplicate configuration acknowledgements must never bill a second response.
    socket.send({'type': 'session.updated'});
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(socket.sent, hasLength(2));
    socket.send({
      'type': 'response.output_audio.delta',
      'delta': base64Encode([1, 2])
    });
    socket.send({
      'type': 'response.output_audio.delta',
      'delta': base64Encode([3, 4])
    });
    socket.send({
      'type': 'response.done',
      'response': {'status': 'completed'}
    });
    final wav = await future;
    expect(utf8.decode(wav.sublist(0, 4)), 'RIFF');
    expect(utf8.decode(wav.sublist(8, 12)), 'WAVE');
    expect(ByteData.sublistView(wav).getUint32(24, Endian.little), 24000);
    expect(ByteData.sublistView(wav).getUint32(40, Endian.little), 4);
    expect(wav.sublist(44), [1, 2, 3, 4]);
    expect(socket.closed, isTrue);
    final playback = PlaybackState();
    addTearDown(playback.dispose);
    expect(playback.cachedAudioMimeType(AiProviderType.openai), 'audio/wav');
  });

  test(
      'unresponsive Realtime speech releases playback loading and closes socket',
      () async {
    final socket = _SpeechSocket();
    final service = TtsService(
      openAiSpeech: OpenAiRealtimeSpeech(
          connector: (url, {headers, customClient}) async => socket),
      requestTimeout: const Duration(milliseconds: 20),
    );
    final playback = PlaybackState();
    addTearDown(playback.dispose);
    await expectLater(
      playback.playSummary(
          tts: service,
          text: 'Read this text',
          provider: AiProviderType.openai,
          activeApiKey: 'x'),
      throwsA(isA<NetworkException>().having((error) => error.userMessage,
          'message', contains('did not respond in time'))),
    );
    expect(playback.isAudioLoading, isFalse);
    expect(playback.isPlaying, isFalse);
    expect(socket.closed, isTrue);
  });

  test('timeout force closes handshake client and any late socket', () async {
    final connection = Completer<WebSocket>();
    final socket = _SpeechSocket();
    final httpClient = _TrackingHttpClient();
    final service = TtsService(
      openAiSpeech: OpenAiRealtimeSpeech(
          httpClientFactory: () => httpClient,
          connector: (url, {headers, customClient}) {
            expect(customClient, same(httpClient));
            return connection.future;
          }),
      requestTimeout: const Duration(milliseconds: 20),
    );
    await expectLater(service.generateSpeechOpenAI(apiKey: 'x', text: 'Hello'),
        throwsA(isA<NetworkException>()));
    expect(httpClient.forceClosed, isTrue);
    connection.complete(socket);
    await _until(() => socket.closed);
    expect(socket.sent, isEmpty);
  });

  test(
      'initial session write failure reaches caller without an unhandled error',
      () async {
    final socket = _ThrowingSpeechSocket();
    final service = TtsService(
      openAiSpeech: OpenAiRealtimeSpeech(
          connector: (url, {headers, customClient}) async => socket),
    );
    await expectLater(
      service.generateSpeechOpenAI(apiKey: 'placeholder', text: 'Hello'),
      throwsA(isA<StateError>()),
    );
    expect(socket.closed, isTrue);
  });

  test('connection rejection is propagated without waiting for timeout',
      () async {
    final service = TtsService(
      openAiSpeech: OpenAiRealtimeSpeech(
          connector: (url, {headers, customClient}) async =>
              throw const SocketException('connection rejected')),
    );
    await expectLater(
      service.generateSpeechOpenAI(apiKey: 'placeholder', text: 'Hello'),
      throwsA(isA<SocketException>()),
    );
  });

  test('connection closing before completion never plays partial audio',
      () async {
    final socket = _SpeechSocket();
    final service = TtsService(
      openAiSpeech: OpenAiRealtimeSpeech(
          connector: (url, {headers, customClient}) async => socket),
    );
    final future =
        service.generateSpeechOpenAI(apiKey: 'placeholder', text: 'Hello');
    final assertion = expectLater(future, throwsA(isA<NetworkException>()));
    await _until(() => socket.sent.isNotEmpty);
    await socket.close();
    await assertion;
  });

  for (final sample in <List<int>>[
    [],
    [1]
  ]) {
    test('completed invalid PCM length ${sample.length} is rejected', () async {
      final socket = _SpeechSocket();
      final service = TtsService(
        openAiSpeech: OpenAiRealtimeSpeech(
            connector: (url, {headers, customClient}) async => socket),
      );
      final future =
          service.generateSpeechOpenAI(apiKey: 'placeholder', text: 'Hello');
      final assertion = expectLater(
          future,
          throwsA(sample.isEmpty
              ? isA<EmptyResultException>()
              : isA<FormatException>()));
      await _until(() => socket.sent.isNotEmpty);
      socket.send({'type': 'session.updated'});
      socket.send({
        'type': 'response.output_audio.delta',
        'delta': base64Encode(sample)
      });
      socket.send({
        'type': 'response.done',
        'response': {'status': 'completed'}
      });
      await assertion;
      expect(socket.closed, isTrue);
    });
  }

  test('failed response discards partial audio', () async {
    final socket = _SpeechSocket();
    final service = TtsService(
        openAiSpeech: OpenAiRealtimeSpeech(
            connector: (url, {headers, customClient}) async => socket));
    final future = service.generateSpeechOpenAI(apiKey: 'x', text: 'Hello');
    await _until(() => socket.sent.isNotEmpty);
    socket.send({'type': 'session.updated'});
    socket.send({
      'type': 'response.output_audio.delta',
      'delta': base64Encode([1, 2])
    });
    socket.send({
      'type': 'response.done',
      'response': {
        'status': 'failed',
        'status_details': {
          'error': {'message': 'generation failed'}
        }
      }
    });
    await expectLater(
        future,
        throwsA(isA<AppException>().having(
            (error) => error.userMessage, 'message', 'generation failed')));
    expect(socket.closed, isTrue);
  });

  test('withdrawal during handshake prevents text transfer', () async {
    final socket = _SpeechSocket();
    final consent =
        ProviderConsentService(requestPermission: (_) async => true);
    final service = TtsService(
      consent: consent,
      openAiSpeech: OpenAiRealtimeSpeech(
          connector: (url, {headers, customClient}) async => socket),
    );
    final future =
        service.generateSpeechOpenAI(apiKey: 'x', text: 'Private summary');
    await _until(() => socket.sent.isNotEmpty);
    await consent.revoke(AiProviderType.openai);
    socket.send({'type': 'session.updated'});
    await expectLater(future, throwsA(isA<AppException>()));
    expect(socket.sent, hasLength(1));
    expect(socket.closed, isTrue);
  });
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(done(), isTrue);
}

class _SpeechSocket extends Stream<dynamic> implements WebSocket {
  final _events = StreamController<dynamic>();
  final List<Map<String, dynamic>> sent = [];
  bool closed = false;

  void send(Map<String, dynamic> event) => _events.add(jsonEncode(event));

  @override
  void add(dynamic data) =>
      sent.add(jsonDecode(data as String) as Map<String, dynamic>);

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    await _events.close();
  }

  @override
  StreamSubscription<dynamic> listen(void Function(dynamic)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _events.stream.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TrackingHttpClient implements HttpClient {
  bool forceClosed = false;

  @override
  void close({bool force = false}) => forceClosed = force;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThrowingSpeechSocket extends _SpeechSocket {
  @override
  void add(dynamic data) => throw StateError('session write failed');
}
