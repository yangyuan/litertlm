import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../litertlm/benchmark.dart';
import '../litertlm/config.dart';
import '../litertlm/exceptions.dart';
import '../litertlm/message.dart';
import '../litertlm/runtime.dart';
import '../litertlm/session.dart';
import 'runtime.dart';

const _sdkBaseUrl = 'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0';
const _sdkLoadTimeout = Duration(seconds: 30);
const _samplerTypeTopP = 2;

/// Creates the web native runtime.
LiteRtLmNativeRuntime createRuntime() => _LiteRtLmWebRuntime();

class _LiteRtLmWebRuntime implements LiteRtLmNativeRuntime {
  Future<JSObject>? _sdkModule;

  @override
  bool enableBenchmark = false;

  @override
  bool enableConversationConstrainedDecoding = false;

  @override
  bool enableConversationToolCallStreaming = false;

  @override
  String conversationToolCallStreamingChannelName = 'tool_call';

  @override
  bool? filterChannelContentFromKvCache;

  @override
  int? visualTokenBudget;

  @override
  Future<EngineHandle> initializeEngine(EngineConfig config) async {
    if (config.cacheDir != null && config.cacheDir!.isNotEmpty) {
      throw UnsupportedError(
        'cacheDir is not supported by the LiteRT-LM JS SDK.',
      );
    }
    if (config.loraRank != null) {
      throw UnsupportedError(
        'loraRank is not supported by the LiteRT-LM JS SDK.',
      );
    }
    if (config.audioLoraRank != null) {
      throw UnsupportedError(
        'audioLoraRank is not supported by the LiteRT-LM JS SDK.',
      );
    }
    final benchmarkEnabled = enableBenchmark;
    final budget = visualTokenBudget;
    final sdk = await _loadSdk().timeout(
      _sdkLoadTimeout,
      onTimeout: () => throw const LiteRtLmException(
        'Timed out loading the LiteRT-LM JS SDK.',
      ),
    );
    final settings = <String, Object?>{
      'model': config.modelPath,
      if (!config.enableModelCache) 'modelCache': false,
      if (config.backend case final backend?)
        'backend': _backendValue(sdk, backend),
      if (config.visionBackend case final backend?)
        'visionBackend': _backendValue(sdk, backend),
      if (config.audioBackend case final backend?)
        'audioBackend': _backendValue(sdk, backend),
      'maxNumTokens': ?config.maxNumTokens,
      'maxNumImages': ?config.maxNumImages,
      'maxVisionTokensPerImage': ?budget,
      'speculativeDecodingConfig': ?config.speculativeDecodingConfig?.toJson(),
      if (config.backend case CpuBackend(:final threadCount?))
        'backendConfig': {'number_of_threads': threadCount},
      'benchmarkEnabled': benchmarkEnabled,
    };
    final engine = await _promiseToFuture(
      sdk
          .getProperty<JSObject>('Engine'.toJS)
          .callMethod<JSPromise<JSObject>>(
            'create'.toJS,
            _parseJson(jsonEncode(settings)),
          ),
    );
    return _WebEngineHandle(engine, budget);
  }

  @override
  Map<String, Object?> loadModelInfo(String modelPath) {
    throw UnsupportedError('The web SDK cannot inspect local model files.');
  }

  @override
  Future<BenchmarkInfo> benchmark(
    EngineConfig config, {
    required int prefillTokens,
    required int decodeTokens,
  }) async {
    throw UnsupportedError(
      'benchmark is not supported by the LiteRT-LM JS SDK.',
    );
  }

  @override
  Future<ConversationHandle> createConversation(
    EngineHandle engine,
    ConversationConfig config,
  ) async {
    if (enableConversationToolCallStreaming) {
      throw UnsupportedError(
        'ExperimentalFlags.enableConversationToolCallStreaming is not supported by the LiteRT-LM JS SDK.',
      );
    }
    final conversationConstrainedDecodingEnabled =
        enableConversationConstrainedDecoding;
    final filterChannelContentFromKvCache =
        this.filterChannelContentFromKvCache;
    final webEngine = engine as _WebEngineHandle;
    final jsConfig = _conversationConfigToJs(
      config,
      enableConversationConstrainedDecoding:
          conversationConstrainedDecodingEnabled,
      filterChannelContentFromKvCache: filterChannelContentFromKvCache,
    );
    final conversation = await _promiseToFuture<JSObject>(
      webEngine.engine.callMethod<JSPromise<JSObject>>(
        'createConversation'.toJS,
        jsConfig,
      ),
    );
    return _WebConversationHandle(conversation, webEngine.visualTokenBudget);
  }

  @override
  Future<SessionHandle> createSession(
    EngineHandle engine,
    SessionConfig config,
  ) async {
    final jsEngine = (engine as _WebEngineHandle).engine;
    final session = await _promiseToFuture<JSObject>(
      jsEngine.callMethod<JSPromise<JSObject>>(
        'createSession'.toJS,
        _sessionConfigToJs(config),
      ),
    );
    return _WebSessionHandle(session);
  }

  @override
  Future<ConversationHandle> cloneConversation(
    ConversationHandle conversation,
  ) async {
    final handle = conversation as _WebConversationHandle;
    return _WebConversationHandle(
      await _promiseToFuture(
        handle.conversation.callMethod<JSPromise<JSObject>>('clone'.toJS),
      ),
      handle.visualTokenBudget,
    );
  }

  @override
  Future<SessionHandle> cloneSession(SessionHandle session) async {
    final handle = session as _WebSessionHandle;
    return _WebSessionHandle(
      await _promiseToFuture(
        handle.session.callMethod<JSPromise<JSObject>>('clone'.toJS),
      ),
    );
  }

  void _checkSendOptions(_WebConversationHandle handle, SendOptions options) {
    if (options.maxOutputTokens != null) {
      throw UnsupportedError(
        'Per-send maxOutputTokens is not supported by the LiteRT-LM JS SDK.',
      );
    }
    if (options.toolChoice != null || options.responseFormat != null) {
      throw UnsupportedError(
        'The web SDK does not support per-send constraints.',
      );
    }
    if (visualTokenBudget != handle.visualTokenBudget) {
      throw UnsupportedError(
        'The web SDK fixes the visual token budget at engine initialization.',
      );
    }
    if (options.extraContext != null) {
      throw UnsupportedError(
        'Per-message extraContext is not supported by the LiteRT-LM JS SDK. '
        'Use ConversationConfig.extraContext on web.',
      );
    }
  }

  @override
  Future<Message> sendMessage(
    ConversationHandle conversation,
    String messageJson,
    SendOptions options,
  ) async {
    final jsConversation = conversation as _WebConversationHandle;
    _checkSendOptions(jsConversation, options);
    final response = await _promiseToFuture<JSObject>(
      jsConversation.conversation.callMethod<JSPromise<JSObject>>(
        'sendMessage'.toJS,
        _messageToJs(messageJson),
      ),
    );
    return Message.fromJsonString(_stringifyJson(response));
  }

  @override
  Future<void> sendMessageWithCallback(
    ConversationHandle conversation,
    String messageJson,
    SendOptions options,
    void Function(Message message) onMessage,
  ) async {
    final handle = conversation as _WebConversationHandle;
    _checkSendOptions(handle, options);
    final reader = _messageStreamReader(
      handle.conversation,
      _messageToJs(messageJson),
    );
    try {
      await _pumpMessageStream(reader, onMessage);
    } finally {
      reader.callMethod<JSAny?>('releaseLock'.toJS);
    }
  }

  @override
  void cancelConversation(ConversationHandle conversation) {
    final handle = conversation as _WebConversationHandle;
    handle.conversation.callMethod<JSAny?>('cancel'.toJS);
  }

  @override
  Future<void> runSessionPrefill(
    SessionHandle session,
    List<InputData> inputData,
  ) async {
    final handle = session as _WebSessionHandle;
    await _promiseToFuture<JSAny?>(
      handle.session.callMethod<JSPromise<JSAny?>>(
        'runPrefill'.toJS,
        _parseJson(jsonEncode(_inputDataToWebTextList(inputData))),
      ),
    );
  }

  @override
  Future<String> runSessionDecode(SessionHandle session) async {
    final handle = session as _WebSessionHandle;
    final responses = await _promiseToFuture<JSObject>(
      handle.session.callMethod<JSPromise<JSObject>>('runDecode'.toJS),
    );
    return _responsesFirstText(responses);
  }

  @override
  Future<String> generateSessionContent(
    SessionHandle session,
    List<InputData> inputData,
  ) async {
    await runSessionPrefill(session, inputData);
    return runSessionDecode(session);
  }

  @override
  Future<void> generateSessionContentStream(
    SessionHandle session,
    List<InputData> inputData,
    void Function(String text) onText,
  ) async {
    throw UnsupportedError(
      'Session.generateContentStream is not supported by the LiteRT-LM JS SDK.',
    );
  }

  @override
  void cancelSession(SessionHandle session) {
    final handle = session as _WebSessionHandle;
    handle.session.callMethod<JSAny?>('cancel'.toJS);
  }

  @override
  Future<int> getTokenCount(ConversationHandle conversation) async {
    final handle = conversation as _WebConversationHandle;
    final tokenCount = await _promiseToFuture<JSNumber>(
      handle.conversation.callMethod<JSPromise<JSNumber>>('getTokenCount'.toJS),
    );
    return tokenCount.toDartInt;
  }

  @override
  Future<BenchmarkInfo> getBenchmarkInfo(
    ConversationHandle conversation,
  ) async {
    final handle = conversation as _WebConversationHandle;
    final info = await _promiseToFuture<JSObject>(
      handle.conversation.callMethod<JSPromise<JSObject>>(
        'getBenchmarkInfo'.toJS,
      ),
    );
    return BenchmarkInfo(
      initTimeInSecond: info
          .getProperty<JSNumber>('initTimeInSecond'.toJS)
          .toDartDouble,
      initToFirstTokenTimeInSecond: info
          .getProperty<JSNumber>('initToFirstTokenTimeInSecond'.toJS)
          .toDartDouble,
      maxNumTokens: info.getProperty<JSNumber>('maxNumTokens'.toJS).toDartInt,
      timeToFirstTokenInSecond: info
          .getProperty<JSNumber>('timeToFirstTokenInSecond'.toJS)
          .toDartDouble,
      lastPrefillTokenCount: info
          .getProperty<JSNumber>('lastPrefillTokenCount'.toJS)
          .toDartInt,
      lastDecodeTokenCount: info
          .getProperty<JSNumber>('lastDecodeTokenCount'.toJS)
          .toDartInt,
      lastPrefillTokensPerSecond: info
          .getProperty<JSNumber>('lastPrefillTokensPerSecond'.toJS)
          .toDartDouble,
      lastDecodeTokensPerSecond: info
          .getProperty<JSNumber>('lastDecodeTokensPerSecond'.toJS)
          .toDartDouble,
    );
  }

  @override
  Future<String> renderMessageIntoString(
    ConversationHandle conversation,
    String messageJson,
  ) async {
    final handle = conversation as _WebConversationHandle;
    final result = await _promiseToFuture(
      handle.conversation.callMethod<JSPromise<JSString>>(
        'renderMessageIntoString'.toJS,
        _messageToJs(messageJson),
      ),
    );
    return result.toDart;
  }

  @override
  Future<String> renderPreface(ConversationHandle conversation) async {
    final handle = conversation as _WebConversationHandle;
    final result = await _promiseToFuture(
      handle.conversation.callMethod<JSPromise<JSString>>(
        'renderPrefaceIntoString'.toJS,
      ),
    );
    return result.toDart;
  }

  @override
  Future<void> deleteConversation(ConversationHandle conversation) =>
      _close((conversation as _WebConversationHandle).conversation);

  @override
  Future<void> deleteSession(SessionHandle session) =>
      _close((session as _WebSessionHandle).session);

  @override
  Future<void> deleteEngine(EngineHandle engine) =>
      _close((engine as _WebEngineHandle).engine);

  Future<void> _close(JSObject object) async {
    await _promiseToFuture(object.callMethod<JSPromise<JSAny?>>('close'.toJS));
  }

  @override
  void setMinimumLogLevel(LogSeverity severity) {
    throw UnsupportedError(
      'setMinimumLogLevel is not supported on web because the LiteRT-LM JS SDK '
      'does not expose log-level configuration.',
    );
  }

  Future<JSObject> _loadSdk() {
    final existing = globalContext.getProperty<JSObject?>('litertlm'.toJS);
    if (existing != null) {
      return Future.value(existing);
    }

    return _sdkModule ??= _importSdkModule();
  }

  Future<JSObject> _importSdkModule() async {
    final importer = _newFunction(
      'specifier'.toJS,
      '''
const timeoutMs = ${_sdkLoadTimeout.inMilliseconds};
return Promise.race([
  import(specifier),
  new Promise((_, reject) => setTimeout(
    () => reject(new Error(
      'Timed out importing ' + specifier + ' after ' + timeoutMs + 'ms'
    )),
    timeoutMs
  )),
]);
'''
          .toJS,
    );
    final sdk = await _promiseToFuture<JSObject>(
      importer.callAsFunction(null, '$_sdkBaseUrl/+esm'.toJS)
          as JSPromise<JSObject>,
    );
    await _promiseToFuture(
      sdk.callMethod<JSPromise<JSObject>>(
        'getOrLoadGlobalLiteRtLm'.toJS,
        '$_sdkBaseUrl/wasm'.toJS,
      ),
    );
    return sdk;
  }

  int _backendValue(JSObject sdk, Backend backend) {
    final backends = sdk.getProperty<JSObject>('Backend'.toJS);
    return switch (backend) {
      CpuBackend() => backends.getProperty<JSNumber>('CPU'.toJS).toDartInt,
      GpuBackend() => backends.getProperty<JSNumber>('GPU'.toJS).toDartInt,
      NpuBackend() => throw UnsupportedError(
        'NPU backend is not supported by the LiteRT-LM JS SDK.',
      ),
    };
  }

  JSObject _parseJson(String value) {
    final json = globalContext.getProperty<JSObject>('JSON'.toJS);
    return json.callMethod<JSObject>('parse'.toJS, value.toJS);
  }

  JSObject _messageToJs(String messageJson) {
    final message = jsonDecode(messageJson) as Map<String, Object?>;
    if (message['content'] case final List<Object?> parts) {
      for (final part in parts.whereType<Map<String, Object?>>()) {
        if (part['type'] != 'image' && part['type'] != 'audio') continue;
        if (part.containsKey('path')) {
          throw UnsupportedError(
            'Use image or audio bytes on web, not file paths.',
          );
        }
        part['data'] = part.remove('blob');
      }
    }
    return _parseJson(jsonEncode(message));
  }

  JSObject _conversationConfigToJs(
    ConversationConfig config, {
    required bool enableConversationConstrainedDecoding,
    required bool? filterChannelContentFromKvCache,
  }) {
    if (config.chatTemplate != null || config.enableResponseFormat) {
      throw UnsupportedError(
        'The web SDK does not support chat template or response format overrides.',
      );
    }
    if (config.channels != null) {
      throw UnsupportedError(
        'ConversationConfig.channels is not supported by the LiteRT-LM JS SDK.',
      );
    }

    final jsConfig = <String, Object?>{
      'sessionConfig': _sessionConfigToJson(config),
      'automaticToolCalling': false,
    };
    final preface = <String, Object?>{};
    final messages = <Object?>[
      if (config.systemMessage != null) config.systemMessage!.toJson(),
      ...config.initialMessages.map((message) => message.toJson()),
    ];
    if (messages.isNotEmpty) {
      preface['messages'] = messages;
    }
    final tools = config.tools
        .map((tool) => tool.getToolDescription())
        .toList(growable: false);
    if (tools.isNotEmpty) {
      preface['tools'] = tools;
    }
    if (config.extraContext.isNotEmpty) {
      preface['extra_context'] = config.extraContext;
    }
    if (preface.isNotEmpty) {
      jsConfig['preface'] = preface;
    }
    if (enableConversationConstrainedDecoding) {
      jsConfig['enableConstrainedDecoding'] = true;
    }
    if (filterChannelContentFromKvCache != null) {
      jsConfig['filterChannelContentFromKvCache'] =
          filterChannelContentFromKvCache;
    }
    return _parseJson(jsonEncode(jsConfig));
  }

  JSObject _sessionConfigToJs(SessionConfig config) {
    return _parseJson(jsonEncode(_sessionConfigToJson(config)));
  }

  Map<String, Object?> _sessionConfigToJson(GenerationConfig config) {
    final loraConfig = config.loraConfig;
    if (loraConfig?.loraPath != null || loraConfig?.audioLoraPath != null) {
      throw UnsupportedError(
        'LoRA config is not supported by the LiteRT-LM JS SDK.',
      );
    }

    final samplerConfig = config.samplerConfig;
    return {
      if (samplerConfig != null)
        'samplerParams': {
          'type': _samplerTypeTopP,
          'k': samplerConfig.topK,
          'p': samplerConfig.topP,
          'temperature': samplerConfig.temperature,
          'seed': samplerConfig.seed,
        },
      'maxOutputTokens': ?config.maxOutputTokens,
      'speculativeDecodingConfig': ?config.speculativeDecodingConfig?.toJson(),
      if (config is SessionConfig)
        'applyPromptTemplateInSession': ?config.applyPromptTemplateInSession,
    };
  }

  List<String> _inputDataToWebTextList(List<InputData> inputData) {
    return inputData
        .map((input) {
          return switch (input) {
            TextInputData(:final text) => text,
            ImageInputData() => throw UnsupportedError(
              'Session image input is not supported by the LiteRT-LM JS SDK.',
            ),
            AudioInputData() => throw UnsupportedError(
              'Session audio input is not supported by the LiteRT-LM JS SDK.',
            ),
          };
        })
        .toList(growable: false);
  }

  String _responsesFirstText(JSObject responses) {
    try {
      final texts = responses
          .callMethod<JSArray<JSString>>('getTexts'.toJS)
          .toDart;
      return texts.isEmpty ? '' : texts.first.toDart;
    } finally {
      responses.callMethod<JSAny?>('close'.toJS);
    }
  }

  String _stringifyJson(JSAny value) {
    final json = globalContext.getProperty<JSObject>('JSON'.toJS);
    return json.callMethod<JSString>('stringify'.toJS, value).toDart;
  }

  Future<T> _promiseToFuture<T extends JSAny?>(JSPromise<T> promise) {
    // Read the JS error before Dart/Wasm converts the rejection to an exception.
    final result = Completer<T>();
    void success(JSAny? value) => result.complete(value as T);
    void failure(JSAny? error) {
      String? message;
      LiteRtLmStatusCode? status;
      if (error != null && error.typeofEquals('object')) {
        final object = error as JSObject;
        final code = object.getProperty<JSAny?>('code'.toJS);
        if (code != null && code.typeofEquals('string')) {
          status = LiteRtLmStatusCode.fromValue((code as JSString).toDart);
        }
        final text = object.getProperty<JSAny?>('message'.toJS);
        if (text != null && text.typeofEquals('string')) {
          message = (text as JSString).toDart;
        }
      }
      result.completeError(
        LiteRtLmNativeException(
          message ?? error.toString(),
          statusCode: status,
        ),
      );
    }

    promise.callMethod<JSAny?>('then'.toJS, success.toJS, failure.toJS);
    return result.future;
  }

  JSObject _messageStreamReader(JSObject conversation, JSObject message) {
    final stream = conversation.callMethod<JSObject>(
      'sendMessageStream'.toJS,
      message,
    );
    return stream.callMethod<JSObject>('getReader'.toJS);
  }

  Future<void> _pumpMessageStream(
    JSObject reader,
    void Function(Message message) onMessage,
  ) async {
    while (true) {
      final result = await _promiseToFuture<JSObject>(
        reader.callMethod<JSPromise<JSObject>>('read'.toJS),
      );

      final isDone = result.getProperty<JSBoolean>('done'.toJS).toDart;
      if (isDone) {
        return;
      }

      final chunk = result.getProperty<JSAny?>('value'.toJS);
      if (chunk != null) {
        onMessage(Message.fromJsonString(_stringifyJson(chunk)));
      }
    }
  }
}

class _WebEngineHandle implements EngineHandle {
  _WebEngineHandle(this.engine, this.visualTokenBudget);

  final JSObject engine;
  final int? visualTokenBudget;
}

class _WebConversationHandle implements ConversationHandle {
  _WebConversationHandle(this.conversation, this.visualTokenBudget);

  final JSObject conversation;
  final int? visualTokenBudget;
}

class _WebSessionHandle implements SessionHandle {
  _WebSessionHandle(this.session);

  final JSObject session;
}

@JS('Function')
external JSFunction _newFunction(JSString argumentName, JSString body);
