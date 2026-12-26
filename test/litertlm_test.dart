import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:litertlm/litertlm.dart';

class _WeatherTool implements Tool {
  const _WeatherTool();

  @override
  Map<String, Object?> getToolDescription() {
    return {
      'type': 'function',
      'function': {
        'name': 'get_weather',
        'description': 'Gets the current weather for a city.',
        'parameters': {
          'type': 'object',
          'properties': {
            'city': {'type': 'string', 'description': 'City name.'},
            'units': {
              'type': 'array',
              'items': {'type': 'string'},
            },
          },
          'required': ['city'],
        },
      },
    };
  }

  @override
  Object? execute(Map<String, Object?> arguments) {
    return {
      'city': arguments['city'],
      'days': [1, 2],
      'custom': DateTime.utc(2026, 1, 2),
    };
  }
}

void main() {
  test('exports log level API', () {
    expect(setMinimumLogLevel, isA<void Function(LogSeverity)>());
    expect(LogSeverity.verbose.value, 0);
    expect(LogSeverity.debug.value, 1);
    expect(LogSeverity.info.value, 2);
    expect(LogSeverity.warning.value, 3);
    expect(LogSeverity.error.value, 4);
    expect(LogSeverity.fatal.value, 5);
    expect(LogSeverity.silent.value, 1000);
  });

  test('exports engine config API', () {
    final config = EngineConfig(modelPath: 'model.litertlm');

    expect(config.backend, isNull);
    expect(config.modelPath, 'model.litertlm');
  });

  test('out-of-memory exception is a LiteRtLmException', () {
    const error = LiteRtLmOutOfMemoryException(
      LiteRtLmOperation.conversationCreation,
    );

    expect(error, isA<LiteRtLmException>());
    expect(error, isNot(isA<LiteRtLmNativeException>()));
    expect(error.operation, LiteRtLmOperation.conversationCreation);
    expect(error.operation.nativeValue, 1);
  });

  test('an SDK message without a structured code stays unclassified', () {
    const error = LiteRtLmNativeException('Failed to open model.');
    expect(error.statusCode, isNull);
    expect(error, isA<LiteRtLmException>());
  });

  test(
    'disposing before initialization is terminal and does not open the model',
    () async {
      final engine = Engine(
        engineConfig: const EngineConfig(modelPath: 'not-a-model'),
      );
      await engine.dispose();
      await engine.dispose();
      await expectLater(engine.initialize(), throwsA(isA<LiteRtLmException>()));
    },
  );

  test('exports experimental flags API', () {
    try {
      ExperimentalFlags.enableBenchmark = true;
      ExperimentalFlags.enableConversationConstrainedDecoding = true;
      ExperimentalFlags.filterChannelContentFromKvCache = true;
      ExperimentalFlags.visualTokenBudget = 280;

      expect(ExperimentalFlags.enableBenchmark, isTrue);
      expect(ExperimentalFlags.enableConversationConstrainedDecoding, isTrue);
      expect(ExperimentalFlags.filterChannelContentFromKvCache, isTrue);
      expect(ExperimentalFlags.visualTokenBudget, 280);

      ExperimentalFlags.filterChannelContentFromKvCache = null;
      expect(ExperimentalFlags.filterChannelContentFromKvCache, isNull);
      ExperimentalFlags.visualTokenBudget = null;
      expect(ExperimentalFlags.visualTokenBudget, isNull);
    } finally {
      ExperimentalFlags.enableBenchmark = false;
      ExperimentalFlags.enableConversationConstrainedDecoding = false;
      ExperimentalFlags.filterChannelContentFromKvCache = null;
      ExperimentalFlags.visualTokenBudget = null;
    }
  });

  test('exports callback streaming API', () {
    final messages = <Message>[];
    Object? error;
    var isDone = false;
    final callback = MessageCallback.from(
      onMessage: messages.add,
      onDone: () {
        isDone = true;
      },
      onError: (callbackError, stackTrace) {
        error = callbackError;
      },
    );

    callback.onMessage(Message.model(contents: Contents.text('hello')));
    callback.onMessage(Message.model(finishReason: 'stop'));
    callback.onDone();
    expect(callback, isA<MessageCallback>());
    expect(messages.first.text, 'hello');
    expect(messages.last.isEndOfTurn, isTrue);
    expect(isDone, isTrue);
    expect(error, isNull);
  });

  test('serializes rich messages', () {
    final message = Message.userContents(
      Contents([
        Content.text('describe this'),
        Content.imageBytes(Uint8List.fromList([1, 2, 3])),
      ]),
    );

    final json = message.toJson();
    expect(json['role'], 'user');
    expect(json['content'], [
      {'type': 'text', 'text': 'describe this'},
      {'type': 'image', 'blob': 'AQID'},
    ]);

    final parsed = Message.fromJson(json);
    expect(parsed.role, Role.user);
    expect(parsed.text, 'describe this');
    expect(parsed.contents.values, hasLength(2));
  });

  test('preserves turn metadata without passing it back to the model', () {
    final message = Message.fromJson({
      'role': 'assistant',
      'content': 'partial',
      'finish_reason': 'max_tokens',
      'executor_stats': {
        'module_name': 'LLM',
        'metrics': {'mtp_rounds': 3},
        'substats': [
          {
            'latencies_us': {'decode': 120},
          },
        ],
      },
    });
    expect(message.isEndOfTurn, isTrue);
    expect(message.finishReason, 'max_tokens');
    expect(message.executorStats!.metrics['mtp_rounds'], 3);
    expect(
      message.executorStats!.substats.single.latenciesInMicroseconds['decode'],
      120,
    );
    expect(message.toJson(), Message.modelText('partial').toJson());
    expect(Message.model().isEndOfTurn, isFalse);
    expect(Message.fromJson({'finish_reason': 'future'}).isEndOfTurn, isTrue);
  });

  test('serializes conversation preface config', () {
    final config = ConversationConfig(
      systemMessage: Message.system('be concise'),
      initialMessages: [Message.user('hello')],
      extraContext: {'locale': 'en-US'},
      samplerConfig: SamplerConfig(topK: 8, topP: 0.9, temperature: 0.7),
      loraConfig: LoraConfig(loraPath: 'adapter.bin'),
      maxOutputTokens: 128,
      automaticToolCalling: false,
    );

    final json =
        jsonDecode(jsonEncode(config.toJson())) as Map<String, Object?>;
    expect(json['systemMessage'], {
      'role': 'system',
      'content': [
        {'type': 'text', 'text': 'be concise'},
      ],
    });
    expect(json['initialMessages'], isA<List<Object?>>());
    expect(json['extraContext'], {'locale': 'en-US'});
    expect(json.containsKey('sessionConfig'), isFalse);
    expect(json['samplerConfig'], {
      'topK': 8,
      'topP': 0.9,
      'temperature': 0.7,
      'seed': 0,
    });
    expect(json['loraConfig'], {'loraPath': 'adapter.bin'});
    expect(json['maxOutputTokens'], 128);
    expect(json.containsKey('applyPromptTemplateInSession'), isFalse);
    expect(const SessionConfig(applyPromptTemplateInSession: false).toJson(), {
      'applyPromptTemplateInSession': false,
    });
    expect(json['automaticToolCalling'], false);
  });

  test('serializes session input data', () {
    final json = [
      InputData.text('hello'),
      InputData.imageBytes(Uint8List.fromList([1, 2, 3])),
      InputData.audioBytes(Uint8List.fromList([4, 5])),
    ].map((input) => input.toJson()).toList();

    expect(json, [
      {'type': 'text', 'text': 'hello'},
      {'type': 'image', 'blob': 'AQID'},
      {'type': 'audio', 'blob': 'BAU='},
    ]);
  });

  test('serializes executable tool descriptions', () {
    final manager = ToolManager(tools: [const _WeatherTool()]);

    final json = jsonDecode(manager.toolsJsonDescription) as List<Object?>;
    final tool = json.single as Map<String, Object?>;
    expect(tool['type'], 'function');
    expect(tool['function'], {
      'name': 'get_weather',
      'description': 'Gets the current weather for a city.',
      'parameters': {
        'type': 'object',
        'properties': {
          'city': {'type': 'string', 'description': 'City name.'},
          'units': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
        'required': ['city'],
      },
    });
  });

  test('executes tools and normalizes responses', () async {
    final manager = ToolManager(tools: [const _WeatherTool()]);

    final response = await manager.execute(
      name: 'get_weather',
      arguments: {'city': 'Mountain View'},
    );

    expect(response, {
      'city': 'Mountain View',
      'days': [1, 2],
      'custom': '2026-01-02 00:00:00.000Z',
    });
  });

  test('parses tool-call arguments encoded as object or string', () {
    final objectArguments = ToolCall.fromJson({
      'type': 'function',
      'function': {
        'name': 'get_weather',
        'arguments': {'city': 'Mountain View'},
      },
    });
    final stringArguments = ToolCall.fromJson({
      'type': 'function',
      'function': {'name': 'get_weather', 'arguments': '{"city":"New York"}'},
    });

    expect(objectArguments.arguments, {'city': 'Mountain View'});
    expect(stringArguments.arguments, {'city': 'New York'});
  });
}
