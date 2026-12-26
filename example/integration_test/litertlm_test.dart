import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:litertlm_example/model/asset.dart';
import 'package:litertlm/litertlm.dart';

class _WeatherTool implements Tool {
  bool wasExecuted = false;
  Map<String, Object?>? lastArguments;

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
          },
          'required': ['city'],
        },
      },
    };
  }

  @override
  Object? execute(Map<String, Object?> arguments) {
    wasExecuted = true;
    lastArguments = arguments;
    return {'city': arguments['city'], 'temperature': 72};
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sets minimum log level', (tester) async {
    if (kIsWeb) {
      expect(
        () => setMinimumLogLevel(LogSeverity.info),
        throwsUnsupportedError,
      );
    } else {
      expect(() => setMinimumLogLevel(LogSeverity.info), returnsNormally);
    }
  });

  testWidgets('round-trips nullable experimental flags', (tester) async {
    final previousFilterChannelContent =
        ExperimentalFlags.filterChannelContentFromKvCache;
    final previousVisualTokenBudget = ExperimentalFlags.visualTokenBudget;
    addTearDown(() {
      ExperimentalFlags.filterChannelContentFromKvCache =
          previousFilterChannelContent;
      ExperimentalFlags.visualTokenBudget = previousVisualTokenBudget;
    });

    for (final value in <bool?>[null, false, true, null]) {
      ExperimentalFlags.filterChannelContentFromKvCache = value;
      expect(ExperimentalFlags.filterChannelContentFromKvCache, value);
    }
    for (final value in <int?>[null, 280, 140, null]) {
      ExperimentalFlags.visualTokenBudget = value;
      expect(ExperimentalFlags.visualTokenBudget, value);
    }
  });

  testWidgets('rejects unsupported engine configuration', (tester) async {
    final configs = [
      if (kIsWeb) const EngineConfig(modelPath: 'unused', cacheDir: 'unused'),
      if (kIsWeb || defaultTargetPlatform == TargetPlatform.android) ...[
        const EngineConfig(modelPath: 'unused', loraRank: 4),
        const EngineConfig(modelPath: 'unused', audioLoraRank: 4),
      ],
    ];
    for (final config in configs) {
      final engine = Engine(engineConfig: config);
      try {
        await expectLater(engine.initialize(), throwsUnsupportedError);
      } finally {
        await engine.dispose();
      }
    }
  });

  testWidgets('runs inference', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        ConversationConfig(
          systemMessage: Message.system('You are a helpful assistant.'),
        ),
      );
      expect(
        await conversation.renderPreface(),
        contains('You are a helpful assistant.'),
      );
      final response = await conversation.sendMessage(Message.user('Hello'));
      expect(response.finishReason, isNotNull);
      expect(response.text.length, greaterThan(5));
      if (!kIsWeb) {
        expect(await conversation.getTokenCount(), greaterThan(0));
      }
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference with CPU thread count', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(threadCount: 2),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation();
      final response = await conversation.sendMessage(Message.user('Hello'));
      expect(response.text.length, greaterThan(5));
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('limits output tokens for one message', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation();
      final response = conversation.sendMessage(
        Message.user('Hello'),
        maxOutputTokens: 1,
      );
      if (kIsWeb) {
        await expectLater(response, throwsUnsupportedError);
      } else {
        final text = (await response).text;
        expect(text, isNotEmpty);
        expect(text.length, lessThan(5));
      }
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('limits output tokens for one message stream', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation();
      final stream = conversation.sendMessageStream(
        Message.user('Hello'),
        maxOutputTokens: 1,
      );
      if (kIsWeb) {
        await expectLater(stream, emitsError(isA<UnsupportedError>()));
      } else {
        final output = StringBuffer();
        await for (final message in stream) {
          output.write(message.text);
        }
        expect(output, isNotEmpty);
        expect(output.length, lessThan(5));
      }
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference benchmark', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    Engine? engine;
    Conversation? conversation;
    try {
      ExperimentalFlags.enableBenchmark = true;
      engine = Engine(
        engineConfig: EngineConfig(
          modelPath: modelPath,
          backend: Backend.cpu(),
          maxNumTokens: 10,
        ),
      );
      await engine.initialize();
      conversation = await engine.createConversation();
      final response = await conversation.sendMessage(Message.user('Hello'));
      expect(response.text.length, greaterThan(5));
      ExperimentalFlags.enableBenchmark = false;
      final info = await conversation.getBenchmarkInfo();
      expect(info.initTimeInSecond, greaterThanOrEqualTo(0));
      expect(info.timeToFirstTokenInSecond, greaterThanOrEqualTo(0));
      expect(info.lastPrefillTokenCount, greaterThan(0));
      expect(info.lastDecodeTokenCount, greaterThan(0));
      expect(info.lastPrefillTokensPerSecond, greaterThan(0));
      expect(info.lastDecodeTokensPerSecond, greaterThan(0));
    } finally {
      ExperimentalFlags.enableBenchmark = false;
      await conversation?.dispose();
      await engine?.dispose();
    }
  });

  testWidgets('runs inference stream', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        const ConversationConfig(),
      );
      final chunks = await conversation
          .sendMessageStream(Message.user('How are you'))
          .toList();
      expect(chunks.where((message) => message.isEndOfTurn), hasLength(1));
      expect(chunks.last.isEndOfTurn, isTrue);
      expect(chunks.last.contents.isEmpty, isTrue);
      expect(
        chunks.map((chunk) => chunk.text).join(),
        'stöstöstöstöstö mengenal',
      );
      expect(conversation.isAlive, isTrue);
      expect(await conversation.getTokenCount(), greaterThan(0));
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference stream callback', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        const ConversationConfig(),
      );
      final streamedChunks = <Message>[];
      Object? callbackError;
      var isDone = false;
      await conversation.sendMessageWithCallback(
        Message.user('How are you'),
        MessageCallback.from(
          onMessage: streamedChunks.add,
          onDone: () {
            isDone = true;
          },
          onError: (error, stackTrace) {
            callbackError = error;
          },
        ),
      );
      expect(isDone, isTrue);
      expect(callbackError, isNull);
      expect(streamedChunks.last.isEndOfTurn, isTrue);
      expect(
        streamedChunks.map((message) => message.text).join(),
        'stöstöstöstöstö mengenal',
      );
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference image', (tester) async {
    if (kIsWeb) {
      expect(
        () => setMinimumLogLevel(LogSeverity.verbose),
        throwsUnsupportedError,
      );
    } else {
      expect(() => setMinimumLogLevel(LogSeverity.verbose), returnsNormally);
    }

    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final imagePath = await resolveModelAssetPath(
      'assets/images/colored_rect_163_586_615_957.jpg',
    );
    final previousVisualTokenBudget = ExperimentalFlags.visualTokenBudget;
    addTearDown(() {
      ExperimentalFlags.visualTokenBudget = previousVisualTokenBudget;
    });
    ExperimentalFlags.visualTokenBudget = 280;
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
        visionBackend: kIsWeb ? Backend.gpu() : Backend.cpu(),
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation();
      if (!kIsWeb) ExperimentalFlags.visualTokenBudget = 140;
      final response = await conversation.sendMessage(
        Message.userContents(
          Contents([
            Content.text('Describe this image.'),
            if (kIsWeb)
              Content.imageBytes(
                (await rootBundle.load(
                  'assets/images/colored_rect_163_586_615_957.jpg',
                )).buffer.asUint8List(),
              )
            else
              Content.imageFile(imagePath),
          ]),
        ),
      );
      expect(response.text.length, greaterThan(5));
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference audio', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final audioPath = await resolveModelAssetPath(
      'assets/audio/have_a_wonderful_day.wav',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
        audioBackend: kIsWeb ? Backend.cpu() : Backend.cpu(threadCount: 2),
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation();
      final response = await conversation.sendMessage(
        Message.userContents(
          Contents([
            if (kIsWeb)
              Content.audioBytes(
                (await rootBundle.load(
                  'assets/audio/have_a_wonderful_day.wav',
                )).buffer.asUint8List(),
              )
            else
              Content.audioFile(audioPath),
            Content.text('Describe this audio. What does it say?'),
          ]),
        ),
      );
      expect(response.text.length, greaterThan(5));
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference tool call', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        ConversationConfig(
          automaticToolCalling: false,
          tools: [_WeatherTool()],
        ),
      );
      final response = await conversation.sendMessage(
        Message.user('Use get_weather for Mountain View.'),
      );
      expect(response.toolCalls, isNotEmpty);
      expect(response.toolCalls.first.name, 'get_weather');
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference streaming tool call', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
      ),
    );
    Conversation? conversation;
    try {
      ExperimentalFlags.enableConversationToolCallStreaming = true;
      ExperimentalFlags.conversationToolCallStreamingChannelName =
          'tool_tokens';
      await engine.initialize();

      if (kIsWeb || defaultTargetPlatform == TargetPlatform.android) {
        await expectLater(
          engine.createConversation(
            ConversationConfig(
              automaticToolCalling: false,
              tools: [_WeatherTool()],
            ),
          ),
          throwsUnsupportedError,
        );
        return;
      }

      conversation = await engine.createConversation(
        ConversationConfig(
          automaticToolCalling: false,
          tools: [_WeatherTool()],
        ),
      );
      final toolCallFragments = StringBuffer();
      final toolCalls = <ToolCall>[];
      await for (final message in conversation.sendMessageStream(
        Message.user('Use get_weather for Mountain View.'),
      )) {
        final fragment = message.channels['tool_tokens'];
        if (fragment != null) {
          toolCallFragments.write(fragment);
        }
        toolCalls.addAll(message.toolCalls);
      }
      expect(toolCalls, hasLength(1));
      final toolCall = toolCalls.single;
      expect(toolCall.name, 'get_weather');
      expect(toolCall.arguments, {'city': 'Mountain View'});
      expect(
        toolCallFragments.toString(),
        'call:${toolCall.name}{city:<|"|>${toolCall.arguments['city']}<|"|>}',
      );
    } finally {
      ExperimentalFlags.enableConversationToolCallStreaming = false;
      ExperimentalFlags.conversationToolCallStreamingChannelName = 'tool_call';
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference constrained decoding tool call', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
      ),
    );
    Conversation? conversation;
    try {
      ExperimentalFlags.enableConversationConstrainedDecoding = true;
      await engine.initialize();
      conversation = await engine.createConversation(
        ConversationConfig(
          automaticToolCalling: false,
          tools: [_WeatherTool()],
        ),
      );
      final response = await conversation.sendMessage(
        Message.user('Use get_weather for Mountain View.'),
      );
      expect(response.toolCalls, isNotEmpty);
      expect(response.toolCalls.first.name, 'get_weather');
    } finally {
      ExperimentalFlags.enableConversationConstrainedDecoding = false;
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference tool call auto', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
      ),
    );
    final weatherTool = _WeatherTool();
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        ConversationConfig(automaticToolCalling: true, tools: [weatherTool]),
      );
      final response = await conversation.sendMessage(
        Message.user('Use get_weather for Mountain View.'),
      );
      expect(weatherTool.wasExecuted, isTrue);
      expect(weatherTool.lastArguments, isNotNull);
      expect(response.toolCalls, isEmpty);
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference streaming tool call auto', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/gemma-4-E2B-it.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: kIsWeb ? Backend.gpu() : Backend.cpu(),
      ),
    );
    final weatherTool = _WeatherTool();
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        ConversationConfig(automaticToolCalling: true, tools: [weatherTool]),
      );
      final messages = await conversation
          .sendMessageStream(Message.user('Use get_weather for Mountain View.'))
          .toList();
      expect(weatherTool.wasExecuted, isTrue);
      final callIndex = messages.indexWhere(
        (message) => message.toolCalls.isNotEmpty,
      );
      final resultIndex = messages.indexWhere(
        (message) => message.role == Role.tool,
      );
      expect(callIndex, isNonNegative);
      expect(resultIndex, greaterThan(callIndex));
      expect(messages[callIndex].toolCalls.first.name, 'get_weather');
      final result =
          messages[resultIndex].contents.values.first as ToolResponseContent;
      expect(result.name, 'get_weather');
      expect(result.response, containsPair('temperature', 72));
      expect(messages.where((message) => message.isEndOfTurn), hasLength(1));
      expect(messages.last.isEndOfTurn, isTrue);
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('runs inference session', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Session? session;
    try {
      await engine.initialize();
      session = await engine.createSession();
      await session.runPrefill([InputData.text('How are you')]);
      final response = await session.runDecode();
      expect(response.length, greaterThan(5));
    } finally {
      await session?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('creates conversations in parallel', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    var conversations = <Conversation>[];
    try {
      await engine.initialize();
      conversations = await Future.wait([
        engine.createConversation(),
        engine.createConversation(),
      ]);
      for (final conversation in conversations) {
        final response = await conversation.sendMessage(Message.user('Hello'));
        expect(response.text, isNotEmpty);
      }
      await expectLater(engine.dispose(), throwsA(isA<LiteRtLmException>()));
      await conversations.first.dispose();
      await expectLater(engine.dispose(), throwsA(isA<LiteRtLmException>()));
    } finally {
      for (final conversation in conversations) {
        await conversation.dispose();
      }
      await engine.dispose();
    }
  });

  testWidgets('clones conversation', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 20,
      ),
    );
    Conversation? conversation;
    Conversation? cloned;
    try {
      await engine.initialize();
      conversation = await engine.createConversation(
        const ConversationConfig(maxOutputTokens: 2),
      );
      await conversation.sendMessage(Message.user('Hello'));
      final tokenCount = await conversation.getTokenCount();
      cloned = await conversation.clone();
      await conversation.dispose();
      expect(await cloned.getTokenCount(), tokenCount);
      final response = await cloned.sendMessage(Message.user('world'));
      expect(response.text, isNotEmpty);
    } finally {
      await cloned?.dispose();
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('cancels inference stream', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      conversation = await engine.createConversation();
      final cancelled = expectLater(
        conversation.sendMessageStream(Message.user('Hello')).toList(),
        throwsA(isA<LiteRtLmException>()),
      );
      await conversation.cancel();
      await cancelled;
      expect(conversation.isAlive, isFalse);
      await expectLater(
        conversation.sendMessage(Message.user('Hello')),
        throwsA(isA<LiteRtLmException>()),
      );
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });

  testWidgets('checks model capabilities', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    if (kIsWeb) {
      expect(() => Capabilities(modelPath), throwsUnsupportedError);
      return;
    }

    final capabilities = Capabilities(modelPath);
    try {
      expect(capabilities.modelPath, modelPath);
      expect(capabilities.isAlive, isTrue);
      expect(capabilities.hasSpeculativeDecodingSupport(), isA<bool>());
    } finally {
      await capabilities.dispose();
    }
    expect(capabilities.isAlive, isFalse);
  });

  testWidgets('runs benchmark', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    if (kIsWeb) {
      await expectLater(
        benchmark(
          modelPath: modelPath,
          backend: Backend.cpu(),
          prefillTokens: 4,
          decodeTokens: 4,
        ),
        throwsUnsupportedError,
      );
      return;
    }

    final info = await benchmark(
      modelPath: modelPath,
      backend: Backend.cpu(),
      prefillTokens: 4,
      decodeTokens: 4,
    );
    expect(info.initTimeInSecond, greaterThanOrEqualTo(0));
    expect(info.timeToFirstTokenInSecond, greaterThanOrEqualTo(0));
    expect(info.lastPrefillTokenCount, greaterThan(0));
    expect(info.lastDecodeTokenCount, greaterThan(0));
    expect(info.lastPrefillTokensPerSecond, greaterThan(0));
    expect(info.lastDecodeTokensPerSecond, greaterThan(0));
  });

  testWidgets('runs inference channel', (tester) async {
    final modelPath = await resolveModelAssetPath(
      'assets/models/test_lm.litertlm',
    );
    final engine = Engine(
      engineConfig: EngineConfig(
        modelPath: modelPath,
        backend: Backend.cpu(),
        maxNumTokens: 10,
      ),
    );
    const channelConfig = ConversationConfig(
      channels: [Channel(channelName: 'thought', start: 'stö', end: ' ')],
    );
    Conversation? conversation;
    try {
      await engine.initialize();
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        conversation = await engine.createConversation(channelConfig);
        final response = await conversation.sendMessage(
          Message.user('How are you'),
        );
        expect(response.text, 'mengenal');
        expect(response.channels['thought'], 'stöstöstöstö');
      } else {
        await expectLater(
          engine.createConversation(channelConfig),
          throwsUnsupportedError,
        );
      }
    } finally {
      await conversation?.dispose();
      await engine.dispose();
    }
  });
}
