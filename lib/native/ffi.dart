import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../litertlm/benchmark.dart';
import '../litertlm/capabilities.dart';
import '../litertlm/config.dart';
import '../litertlm/exceptions.dart';
import '../litertlm/message.dart';
import '../litertlm/runtime.dart';
import '../litertlm/session.dart';
import 'runtime.dart';

const _codeAssetName = 'package:litertlm/native/ffi.dart';
const _nativeFfiSupportAssetName =
    'package:litertlm/src/native_ffi_support.dart';
const _samplerTypeTopP = 2;

typedef _OutHandle = Pointer<Pointer<Opaque>>;
typedef _OutString = Pointer<Pointer<Utf8>>;

void _check(int status) {
  if (status == 0) return;
  // The last error is thread-local, borrowed and not cleared on success.
  final error = _getLastErrorMessage();
  throw LiteRtLmNativeException(
    error == nullptr
        ? 'LiteRT-LM call failed ($status).'
        : error.toDartString(),
    statusCode: LiteRtLmStatusCode.fromValue(status),
  );
}

Pointer<Opaque> _readHandle(int Function(_OutHandle) call) {
  final out = calloc<Pointer<Opaque>>();
  try {
    _check(call(out));
    if (out.value == nullptr) {
      throw const LiteRtLmNativeException('LiteRT-LM returned a null handle.');
    }
    return out.value;
  } finally {
    calloc.free(out);
  }
}

String _readString(int Function(_OutString) call) {
  final out = calloc<Pointer<Utf8>>();
  try {
    _check(call(out));
    if (out.value == nullptr) {
      throw const LiteRtLmNativeException('LiteRT-LM returned a null string.');
    }
    return out.value.toDartString();
  } finally {
    calloc.free(out);
  }
}

int _readSize(int Function(Pointer<Size>) call) => using<int>((arena) {
  final out = arena<Size>();
  _check(call(out));
  return out.value;
});

double _readDouble(int Function(Pointer<Double>) call) =>
    using<double>((arena) {
      final out = arena<Double>();
      _check(call(out));
      return out.value;
    });

Pointer<Opaque> _invokeGuardedPointerCall(
  LiteRtLmOperation operation,
  Pointer<Opaque> Function(Pointer<Int32> status) invoke,
) {
  final status = calloc<Int32>();
  try {
    final result = invoke(status);
    if (status.value == -LiteRtLmRuntimeException.outOfMemoryCode) {
      throw LiteRtLmOutOfMemoryException(operation);
    }
    if (status.value < 0) {
      throw LiteRtLmRuntimeException(
        'Unexpected native exception during ${operation.name}.',
        operation,
        code: -status.value,
      );
    }
    _check(status.value);
    if (result == nullptr) {
      throw LiteRtLmNativeException('No handle returned by ${operation.name}.');
    }
    return result;
  } finally {
    calloc.free(status);
  }
}

/// Creates the FFI-backed native runtime.
LiteRtLmNativeRuntime createFfiRuntime() => _LiteRtLmFfiRuntime();

class _LiteRtLmFfiRuntime implements LiteRtLmNativeRuntime {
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

  bool _versionChecked = false;

  void _ensureCompatible() {
    if (_versionChecked) return;
    using((arena) {
      final major = arena<Int>();
      final minor = arena<Int>();
      final patch = arena<Int>();
      try {
        _check(_getApiVersion(major, minor, patch));
      } on ArgumentError catch (error) {
        throw LiteRtLmException(
          'Cannot resolve LiteRT-LM C API version: $error',
        );
      }
      if (major.value != 1 || minor.value < 2) {
        throw LiteRtLmException(
          'Expected LiteRT-LM C API 1.2 or newer 1.x, got '
          '${major.value}.${minor.value}.${patch.value}.',
        );
      }
      _versionChecked = true;
    });
  }

  @override
  Map<String, Object?> loadModelInfo(String modelPath) {
    _ensureCompatible();
    return using((arena) {
      final path = modelPath.toNativeUtf8(allocator: arena);
      final file = arena.using(
        _readHandle((out) => _loadedFileCreate(path, out)),
        _loadedFileDelete,
      );
      final integer = arena<Int>();
      final topK = arena<Int32>();
      final budget = arena<Int32>();
      final context = arena<Uint32>();
      final version = arena<Pointer<Utf8>>();
      final flag = arena<Bool>();
      bool readBool(int Function(Pointer<Opaque>, Pointer<Bool>) read) {
        _check(read(file, flag));
        return flag.value;
      }

      _check(_modelType(file, integer));
      final modelType = integer.value;
      _check(_minRuntimeVersion(file, version));
      final contextStatus = _maxContextTokens(file, context);
      final missing = LiteRtLmStatusCode.notFound.value;
      if (contextStatus != missing) _check(contextStatus);
      final budgetStatus = _maxVisionTokenBudget(file, budget);
      if (budgetStatus != missing) _check(budgetStatus);
      final result = <String, Object?>{
        'modelType': modelType,
        if (version.value != nullptr)
          'minRuntimeVersion': version.value.toDartString(),
        if (contextStatus == 0) 'maxContextTokens': context.value,
        if (budgetStatus == 0) 'maxVisionTokenBudget': budget.value,
        'isDynamicContext': readBool(_isDynamicContext),
        'hasSpeculativeDecodingSupport': readBool(
          _loadedFileHasSpeculativeDecodingSupport,
        ),
        'supportsThinking': readBool(_supportsThinking),
        'supportsFunctionCalling': readBool(_supportsFunctionCalling),
      };
      if (modelType == ModelType.llm.index) {
        final topP = arena<Float>();
        final temperature = arena<Float>();
        _check(_samplerType(file, integer));
        _check(_samplerTopK(file, topK));
        _check(_samplerTopP(file, topP));
        _check(_samplerTemperature(file, temperature));
        result['defaultSamplerParams'] = {
          'type': integer.value,
          'topK': topK.value,
          'topP': topP.value,
          'temperature': temperature.value,
        };
      }
      final count = arena<Size>();
      for (final modality in Modality.values) {
        final index = modality.index;
        _check(_supportsInputModality(file, index, flag));
        if (!flag.value) continue;
        _check(_supportedBackends(file, index, nullptr, 0, count));
        final length = count.value;
        final backends = arena<Int>(length == 0 ? 1 : length);
        _check(_supportedBackends(file, index, backends, length, count));
        result[modality.name] = [for (var i = 0; i < length; i++) backends[i]];
      }
      return result;
    });
  }

  @override
  Future<BenchmarkInfo> benchmark(
    EngineConfig config, {
    required int prefillTokens,
    required int decodeTokens,
  }) async {
    final engine = _createEngine(
      config,
      prefillTokens: prefillTokens,
      decodeTokens: decodeTokens,
    );
    try {
      final conversation = await createConversation(
        engine,
        const ConversationConfig(),
      );
      try {
        await sendMessage(
          conversation,
          jsonEncode(
            Message.user('Engine ignore this message in this mode.').toJson(),
          ),
          const SendOptions(),
        );
        return await getBenchmarkInfo(conversation);
      } finally {
        await deleteConversation(conversation);
      }
    } finally {
      await deleteEngine(engine);
    }
  }

  @override
  Future<EngineHandle> initializeEngine(EngineConfig config) async =>
      _createEngine(config);

  _FfiEngineHandle _createEngine(
    EngineConfig config, {
    int? prefillTokens,
    int? decodeTokens,
  }) => using((arena) {
    if (config.enableModelCache) {
      throw UnsupportedError('enableModelCache is supported only on web.');
    }
    _ensureCompatible();
    Pointer<Utf8> backendName(Backend? backend) =>
        backend?.name.toNativeUtf8(allocator: arena) ?? nullptr;
    final settings = arena.using(
      _readHandle(
        (out) => _engineSettingsCreate(
          config.modelPath.toNativeUtf8(allocator: arena),
          backendName(config.backend),
          backendName(config.visionBackend),
          backendName(config.audioBackend),
          out,
        ),
      ),
      _engineSettingsDelete,
    );

    if (config.backend case CpuBackend(:final threadCount?)) {
      _check(_engineSettingsSetNumThreads(settings, threadCount));
    }
    if (config.audioBackend case CpuBackend(:final threadCount?)) {
      _check(_engineSettingsSetAudioNumThreads(settings, threadCount));
    }

    if (config.maxNumTokens case final limit?) {
      _check(_engineSettingsSetMaxNumTokens(settings, limit));
    }
    if (config.maxNumImages case final limit?) {
      _check(_engineSettingsSetMaxNumImages(settings, limit));
    }
    if (visualTokenBudget case final budget? when budget > 0) {
      _check(_engineSettingsSetMaxVisionTokensPerImage(settings, budget));
    }

    final cacheDir = config.cacheDir;
    if (cacheDir != null && cacheDir.isNotEmpty) {
      _check(
        _engineSettingsSetCacheDir(
          settings,
          cacheDir.toNativeUtf8(allocator: arena),
        ),
      );
    }

    if (config.backend case NpuBackend(:final nativeLibraryDir?)) {
      if (nativeLibraryDir.isNotEmpty) {
        _check(
          _engineSettingsSetLiteRtDispatchLibDir(
            settings,
            nativeLibraryDir.toNativeUtf8(allocator: arena),
          ),
        );
      }
    }

    if (enableBenchmark || prefillTokens != null) {
      _check(_engineSettingsEnableBenchmark(settings));
    }
    if (prefillTokens != null && decodeTokens != null) {
      _check(_engineSettingsSetNumPrefillTokens(settings, prefillTokens));
      _check(_engineSettingsSetNumDecodeTokens(settings, decodeTokens));
    }
    _applySpeculation(
      arena,
      settings,
      config.speculativeDecodingConfig,
      _engineSettingsSetSpeculation,
    );

    final loraRank = config.loraRank;
    if (loraRank != null) {
      _check(_engineSettingsSetLoraRank(settings, loraRank));
      if (loraRank > 0) {
        final ranks = arena<Int>()..value = loraRank;
        _check(_engineSettingsSetSupportedLoraRanks(settings, ranks, 1));
      }
    }

    final audioLoraRank = config.audioLoraRank;
    if (audioLoraRank != null) {
      _check(_engineSettingsSetAudioLoraRank(settings, audioLoraRank));
      if (audioLoraRank > 0) {
        final ranks = arena<Int>()..value = audioLoraRank;
        _check(_engineSettingsSetSupportedAudioLoraRanks(settings, ranks, 1));
      }
    }

    return _FfiEngineHandle(
      _invokeGuardedPointerCall(
        LiteRtLmOperation.engineInitialization,
        (status) => _guardedEngineCreate(
          Native.addressOf(_engineCreate),
          settings,
          status,
        ),
      ),
    );
  });

  void _applySpeculation(
    Arena arena,
    Pointer<Opaque> target,
    SpeculativeDecodingConfig? config,
    int Function(Pointer<Opaque>, Pointer<Opaque>) setter,
  ) {
    if (config == null) return;
    final spec = arena.using(
      _readHandle(_speculationCreate),
      _speculationDelete,
    );
    if (config.mode case final mode?) {
      _check(_speculationSetMode(spec, mode.index));
    }
    if (config.lenience case final lenience?) {
      _check(_speculationSetLenience(spec, lenience));
    }
    _check(setter(target, spec));
  }

  @override
  Future<ConversationHandle> createConversation(
    EngineHandle engine,
    ConversationConfig config,
  ) async {
    if (config.channels != null) {
      throw UnsupportedError(
        'ConversationConfig.channels is not supported by the LiteRT-LM C API.',
      );
    }

    final ffiEngine = engine as _FfiEngineHandle;
    return using<_FfiConversationHandle>((arena) {
      final conversationConfig = arena.using(
        _readHandle(_conversationConfigCreate),
        _conversationConfigDelete,
      );
      final sessionConfig = _createSessionConfig(arena, config);
      _check(
        _conversationConfigSetSessionConfig(conversationConfig, sessionConfig),
      );
      _applyConversationConfig(arena, conversationConfig, config);
      final conversation = _invokeGuardedPointerCall(
        LiteRtLmOperation.conversationCreation,
        (status) => _guardedConversationCreate(
          Native.addressOf(_conversationCreate),
          ffiEngine.pointer,
          conversationConfig,
          status,
        ),
      );
      return _FfiConversationHandle(pointer: conversation);
    });
  }

  @override
  Future<SessionHandle> createSession(
    EngineHandle engine,
    SessionConfig config,
  ) async {
    final ffiEngine = engine as _FfiEngineHandle;
    return using<_FfiSessionHandle>((arena) {
      final sessionConfig = _createSessionConfig(arena, config);
      final session = _invokeGuardedPointerCall(
        LiteRtLmOperation.sessionCreation,
        (status) => _guardedEngineCreateSession(
          Native.addressOf(_engineCreateSession),
          ffiEngine.pointer,
          sessionConfig,
          status,
        ),
      );
      return _FfiSessionHandle(pointer: session);
    });
  }

  @override
  Future<ConversationHandle> cloneConversation(
    ConversationHandle conversation,
  ) async {
    final pointer = (conversation as _FfiConversationHandle).pointer;
    return _FfiConversationHandle(
      pointer: _readHandle((out) => _conversationClone(pointer, out)),
    );
  }

  @override
  Future<SessionHandle> cloneSession(SessionHandle session) async {
    final pointer = (session as _FfiSessionHandle).pointer;
    return _FfiSessionHandle(
      pointer: _readHandle((out) => _sessionClone(pointer, out)),
    );
  }

  @override
  Future<Message> sendMessage(
    ConversationHandle conversation,
    String messageJson,
    SendOptions options,
  ) async {
    final pointer = (conversation as _FfiConversationHandle).pointer;
    return _withMessage<Message>(messageJson, options, (
      message,
      context,
      args,
    ) {
      final response = _readHandle(
        (out) => _conversationSendMessage(pointer, message, context, args, out),
      );
      try {
        return Message.fromJsonString(
          _readString((out) => _jsonResponseGetString(response, out)),
        );
      } finally {
        _jsonResponseDelete(response);
      }
    });
  }

  @override
  Future<void> sendMessageWithCallback(
    ConversationHandle conversation,
    String messageJson,
    SendOptions options,
    void Function(Message message) onMessage,
  ) {
    final pointer = (conversation as _FfiConversationHandle).pointer;
    return _runStream(
      (callback, data) {
        _withMessage<void>(messageJson, options, (message, context, args) {
          _check(
            _conversationSendMessageStream(
              pointer,
              message,
              context,
              args,
              callback,
              data,
            ),
          );
        });
      },
      onText: (json) => onMessage(Message.fromJsonString(json)),
      onEnd: onMessage,
    );
  }

  @override
  void cancelConversation(ConversationHandle conversation) {
    final ffiConversation = conversation as _FfiConversationHandle;
    _check(_conversationCancelProcess(ffiConversation.pointer));
  }

  @override
  Future<void> runSessionPrefill(
    SessionHandle session,
    List<InputData> inputData,
  ) async {
    if (inputData.isEmpty) {
      throw const LiteRtLmException('Session prefill requires input data.');
    }
    final ffiSession = session as _FfiSessionHandle;
    _withInputData<void>(inputData, (inputs, count) {
      _check(_sessionRunPrefill(ffiSession.pointer, inputs, count));
    });
  }

  @override
  Future<String> runSessionDecode(SessionHandle session) async {
    final ffiSession = session as _FfiSessionHandle;
    final responses = _readHandle(
      (out) => _sessionRunDecode(ffiSession.pointer, out),
    );
    return _responsesFirstText(responses);
  }

  @override
  Future<String> generateSessionContent(
    SessionHandle session,
    List<InputData> inputData,
  ) async {
    final ffiSession = session as _FfiSessionHandle;
    final responses = _withInputData(
      inputData,
      (inputs, count) => _readHandle(
        (out) =>
            _sessionGenerateContent(ffiSession.pointer, inputs, count, out),
      ),
    );
    return _responsesFirstText(responses);
  }

  @override
  Future<void> generateSessionContentStream(
    SessionHandle session,
    List<InputData> inputData,
    void Function(String text) onText,
  ) {
    final ffiSession = session as _FfiSessionHandle;
    return _runStream((callback, data) {
      _withInputData<void>(inputData, (inputs, count) {
        _check(
          _sessionGenerateContentStream(
            ffiSession.pointer,
            inputs,
            count,
            callback,
            data,
          ),
        );
      });
    }, onText: onText);
  }

  @override
  void cancelSession(SessionHandle session) {
    final ffiSession = session as _FfiSessionHandle;
    _check(_sessionCancelProcess(ffiSession.pointer));
  }

  @override
  Future<int> getTokenCount(ConversationHandle conversation) async {
    final ffiConversation = conversation as _FfiConversationHandle;
    return _readSize(
      (out) => _conversationGetTokenCount(ffiConversation.pointer, out),
    );
  }

  @override
  Future<BenchmarkInfo> getBenchmarkInfo(
    ConversationHandle conversation,
  ) async {
    final ffiConversation = conversation as _FfiConversationHandle;
    return using<BenchmarkInfo>((arena) {
      final info = arena.using(
        _readHandle(
          (out) => _conversationGetBenchmarkInfo(ffiConversation.pointer, out),
        ),
        _benchmarkInfoDelete,
      );
      final maxTokens = arena<Int>();
      _check(_benchmarkInfoGetMaxNumTokens(info, maxTokens));
      final prefill = _readSize(
        (out) => _benchmarkInfoGetNumPrefillTurns(info, out),
      );
      final decode = _readSize(
        (out) => _benchmarkInfoGetNumDecodeTurns(info, out),
      );
      return BenchmarkInfo(
        maxNumTokens: maxTokens.value,
        initTimeInSecond: _readDouble(
          (out) => _benchmarkInfoGetTotalInitTimeInSecond(info, out),
        ),
        timeToFirstTokenInSecond: _readDouble(
          (out) => _benchmarkInfoGetTimeToFirstToken(info, out),
        ),
        initToFirstTokenTimeInSecond: _readDouble(
          (out) => _benchmarkInfoGetInitToFirstToken(info, out),
        ),
        lastPrefillTokenCount: prefill > 0
            ? _readSize(
                (out) => _benchmarkInfoGetPrefillTokenCountAt(
                  info,
                  prefill - 1,
                  out,
                ),
              )
            : 0,
        lastDecodeTokenCount: decode > 0
            ? _readSize(
                (out) =>
                    _benchmarkInfoGetDecodeTokenCountAt(info, decode - 1, out),
              )
            : 0,
        lastPrefillTokensPerSecond: prefill > 0
            ? _readDouble(
                (out) => _benchmarkInfoGetPrefillTokensPerSecondAt(
                  info,
                  prefill - 1,
                  out,
                ),
              )
            : 0,
        lastDecodeTokensPerSecond: decode > 0
            ? _readDouble(
                (out) => _benchmarkInfoGetDecodeTokensPerSecondAt(
                  info,
                  decode - 1,
                  out,
                ),
              )
            : 0,
      );
    });
  }

  @override
  Future<String> renderMessageIntoString(
    ConversationHandle conversation,
    String messageJson,
  ) async {
    final ffiConversation = conversation as _FfiConversationHandle;
    final messageJsonPointer = messageJson.toNativeUtf8();
    try {
      return _readString(
        (out) => _conversationRenderMessageToString(
          ffiConversation.pointer,
          messageJsonPointer,
          out,
        ),
      );
    } finally {
      malloc.free(messageJsonPointer);
    }
  }

  @override
  Future<String> renderPreface(ConversationHandle conversation) async {
    final ffiConversation = conversation as _FfiConversationHandle;
    return _readString(
      (out) => _conversationRenderPrefaceToString(ffiConversation.pointer, out),
    );
  }

  @override
  Future<void> deleteConversation(ConversationHandle conversation) async {
    final ffiConversation = conversation as _FfiConversationHandle;
    _conversationDelete(ffiConversation.pointer);
  }

  @override
  Future<void> deleteSession(SessionHandle session) async {
    final ffiSession = session as _FfiSessionHandle;
    _sessionDelete(ffiSession.pointer);
  }

  @override
  Future<void> deleteEngine(EngineHandle engine) async {
    final ffiEngine = engine as _FfiEngineHandle;
    _engineDelete(ffiEngine.pointer);
  }

  @override
  void setMinimumLogLevel(LogSeverity severity) {
    _ensureCompatible();
    _check(_setMinimumLogLevel(severity.value));
  }

  Pointer<Opaque> _createSessionConfig(Arena arena, GenerationConfig config) {
    final session = arena.using(
      _readHandle(_sessionConfigCreate),
      _sessionConfigDelete,
    );
    if (config.samplerConfig case final sampler?) {
      final params = arena.using(
        _readHandle((out) => _samplerParamsCreate(_samplerTypeTopP, out)),
        _samplerParamsDelete,
      );
      _check(_samplerParamsSetTopK(params, sampler.topK));
      _check(_samplerParamsSetTopP(params, sampler.topP));
      _check(_samplerParamsSetTemperature(params, sampler.temperature));
      _check(_samplerParamsSetSeed(params, sampler.seed));
      _check(_sessionConfigSetSamplerParams(session, params));
    }
    if (config.loraConfig?.loraPath case final path?) {
      _check(
        _sessionConfigSetLoraPath(session, path.toNativeUtf8(allocator: arena)),
      );
    }
    if (config.loraConfig?.audioLoraPath case final path?) {
      _check(
        _sessionConfigSetAudioLoraPath(
          session,
          path.toNativeUtf8(allocator: arena),
        ),
      );
    }
    if (config.maxOutputTokens case final limit?) {
      _check(_sessionConfigSetMaxOutputTokens(session, limit));
    }
    if (config case SessionConfig(:final applyPromptTemplateInSession?)) {
      _check(
        _sessionConfigSetApplyPromptTemplate(
          session,
          applyPromptTemplateInSession,
        ),
      );
    }
    _applySpeculation(
      arena,
      session,
      config.speculativeDecodingConfig,
      _sessionConfigSetSpeculation,
    );
    return session;
  }

  void _applyConversationConfig(
    Arena arena,
    Pointer<Opaque> target,
    ConversationConfig config,
  ) {
    Pointer<Utf8> json(Object value) =>
        jsonEncode(value).toNativeUtf8(allocator: arena);
    if (config.systemMessage case final system?) {
      _check(
        _conversationConfigSetSystemMessage(target, json(system.contents)),
      );
    }
    if (config.initialMessages.isNotEmpty) {
      _check(
        _conversationConfigSetMessages(target, json(config.initialMessages)),
      );
    }
    if (config.tools.isNotEmpty) {
      final tools = config.tools
          .map((tool) => tool.getToolDescription())
          .toList(growable: false);
      _check(_conversationConfigSetTools(target, json(tools)));
    }
    if (config.extraContext.isNotEmpty) {
      _check(
        _conversationConfigSetExtraContext(target, json(config.extraContext)),
      );
    }
    if (config.chatTemplate case final template?) {
      _check(
        _conversationConfigSetPromptTemplate(
          target,
          template.toNativeUtf8(allocator: arena),
        ),
      );
    }
    if (config.enableResponseFormat) {
      const llGuidance = 1;
      _check(_conversationConfigSetConstraintProvider(target, llGuidance));
    }
    if (enableConversationConstrainedDecoding || config.enableResponseFormat) {
      _check(_conversationConfigSetEnableConstrainedDecoding(target, true));
    }
    if (filterChannelContentFromKvCache case final filter?) {
      _check(
        _conversationConfigSetFilterChannelContentFromKvCache(target, filter),
      );
    }
    if (enableConversationToolCallStreaming) {
      _check(
        _conversationConfigSetStreamToolCalls(
          target,
          true,
          conversationToolCallStreamingChannelName.toNativeUtf8(
            allocator: arena,
          ),
        ),
      );
    }
  }

  T _withMessage<T>(
    String message,
    SendOptions options,
    T Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Opaque>) send,
  ) => using<T>((arena) {
    final context = options.extraContext;
    final budget = visualTokenBudget;
    final limit = options.maxOutputTokens;
    final format = options.responseFormat;
    final choice = options.toolChoice;
    Pointer<Opaque> args = nullptr;
    if (budget != null || limit != null || format != null || choice != null) {
      args = arena.using(
        _readHandle(_conversationOptionalArgsCreate),
        _conversationOptionalArgsDelete,
      );
      if (budget != null) {
        _check(_conversationOptionalArgsSetVisualTokenBudget(args, budget));
      }
      if (limit != null) {
        _check(_conversationOptionalArgsSetMaxOutputTokens(args, limit));
      }
      if (choice != null) {
        _check(
          _conversationOptionalArgsSetToolChoice(
            args,
            jsonEncode(choice.toJson()).toNativeUtf8(allocator: arena),
          ),
        );
      }
      if (format != null) {
        _check(
          _conversationOptionalArgsSetConstraint(
            args,
            format.type,
            format.schemaOrPattern.toNativeUtf8(allocator: arena),
          ),
        );
      }
    }
    return send(
      message.toNativeUtf8(allocator: arena),
      context == null
          ? nullptr
          : jsonEncode(context).toNativeUtf8(allocator: arena),
      args,
    );
  });

  T _withInputData<T>(
    List<InputData> inputData,
    T Function(Pointer<Pointer<Opaque>> inputs, int count) callback,
  ) {
    if (inputData.isEmpty) {
      return callback(nullptr.cast<Pointer<Opaque>>(), 0);
    }

    final inputs = calloc<Pointer<Opaque>>(inputData.length);
    try {
      for (var index = 0; index < inputData.length; index += 1) {
        final input = inputData[index];
        final (type, bytes) = switch (input) {
          TextInputData(:final text) => (
            _inputDataTypeText,
            Uint8List.fromList(utf8.encode(text)),
          ),
          ImageInputData(:final bytes) => (_inputDataTypeImage, bytes),
          AudioInputData(:final bytes) => (_inputDataTypeAudio, bytes),
        };
        final allocationSize = bytes.isEmpty ? 1 : bytes.length;
        final data = calloc<Uint8>(allocationSize);
        try {
          if (bytes.isNotEmpty) {
            data.asTypedList(allocationSize).setAll(0, bytes);
          }
          inputs[index] = _readHandle(
            (out) =>
                _inputDataCreate(type, data.cast<Void>(), bytes.length, out),
          );
        } finally {
          calloc.free(data);
        }
      }

      return callback(inputs, inputData.length);
    } finally {
      for (var index = 0; index < inputData.length; index += 1) {
        final nativeInput = inputs[index];
        if (nativeInput != nullptr) {
          _inputDataDelete(nativeInput);
        }
      }
      calloc.free(inputs);
    }
  }

  String _responsesFirstText(Pointer<Opaque> responses) {
    try {
      final count = _readSize(
        (out) => _responsesGetNumCandidates(responses, out),
      );
      if (count == 0) return '';
      return _readString(
        (out) => _responsesGetResponseTextAt(responses, 0, out),
      );
    } finally {
      _responsesDelete(responses);
    }
  }
}

class _FfiEngineHandle implements EngineHandle {
  _FfiEngineHandle(this.pointer);

  final Pointer<Opaque> pointer;
}

class _FfiConversationHandle implements ConversationHandle {
  _FfiConversationHandle({required this.pointer});

  final Pointer<Opaque> pointer;
}

class _FfiSessionHandle implements SessionHandle {
  _FfiSessionHandle({required this.pointer});

  final Pointer<Opaque> pointer;
}

Future<void> _runStream(
  void Function(_StreamPointer callback, Pointer<Void> data) start, {
  required void Function(String text) onText,
  void Function(Message end)? onEnd,
}) async {
  final done = Completer<void>();
  Object? failure;
  StackTrace? failureStack;
  final callback = NativeCallable<_DartStreamCallbackNative>.listener((
    Pointer<Utf8> text,
    bool isFinal,
    int status,
    Pointer<Utf8> error,
    Pointer<Utf8> reason,
    Pointer<Utf8> stats,
  ) {
    try {
      if (failure != null || done.isCompleted) return;
      if (status < 0) {
        throw const LiteRtLmException('Could not copy a native stream chunk.');
      }
      if (status != 0 || error != nullptr) {
        throw LiteRtLmNativeException(
          error == nullptr ? 'LiteRT-LM stream failed.' : error.toDartString(),
          statusCode: status == 0 ? null : LiteRtLmStatusCode.fromValue(status),
        );
      }
      if (text != nullptr) onText(text.toDartString());
      if (isFinal && onEnd != null && reason != nullptr) {
        onEnd(
          Message.model(
            finishReason: reason.toDartString(),
            executorStats: stats == nullptr
                ? null
                : ExecutorStats.fromJson(
                    jsonDecode(stats.toDartString()) as Map<String, Object?>,
                  ),
          ),
        );
      }
    } catch (error, stackTrace) {
      // A Dart callback can fail before the native stream is done. Drain it
      // before releasing its context, then surface the original failure.
      failure = error;
      failureStack = stackTrace;
    } finally {
      _nativeFree(text.cast<Void>());
      _nativeFree(error.cast<Void>());
      _nativeFree(reason.cast<Void>());
      _nativeFree(stats.cast<Void>());
      if (isFinal && !done.isCompleted) {
        if (failure case final error?) {
          done.completeError(error, failureStack);
        } else {
          done.complete();
        }
      }
    }
  });

  Pointer<Void> context = nullptr;
  try {
    context = _streamCallbackContextCreate(
      callback.nativeFunction,
      Native.addressOf(_streamChunkGetText),
      Native.addressOf(_streamChunkIsFinal),
      Native.addressOf(_streamChunkGetError),
      Native.addressOf(_streamChunkGetStatus),
      Native.addressOf(_streamChunkGetFinishReason),
      Native.addressOf(_streamChunkGetExecutorStats),
      Native.addressOf(_getLastErrorMessage),
    );
    if (context == nullptr) {
      throw const LiteRtLmException(
        'Could not allocate stream callback context.',
      );
    }
    start(Native.addressOf(_streamChunkCallbackBridge), context);
    await done.future;
  } finally {
    if (context != nullptr) _streamCallbackContextDelete(context);
    callback.close();
  }
}

const _inputDataTypeText = 0;
const _inputDataTypeImage = 1;
const _inputDataTypeAudio = 3;

typedef _GetLastErrorNative = Pointer<Utf8> Function();

@Native<_GetLastErrorNative>(
  symbol: 'litert_lm_get_last_error_message',
  assetId: _codeAssetName,
)
external Pointer<Utf8> _getLastErrorMessage();

@Native<Int Function(Pointer<Int>, Pointer<Int>, Pointer<Int>)>(
  symbol: 'litert_lm_get_api_version',
  assetId: _codeAssetName,
)
external int _getApiVersion(
  Pointer<Int> major,
  Pointer<Int> minor,
  Pointer<Int> patch,
);

typedef _EngineSettingsCreateNative =
    Int Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      _OutHandle,
    );
typedef _SetIntNative = Int Function(Pointer<Opaque>, Int);
typedef _SetFloatNative = Int Function(Pointer<Opaque>, Float);
typedef _SetBoolNative = Int Function(Pointer<Opaque>, Bool);
typedef _SetStringNative = Int Function(Pointer<Opaque>, Pointer<Utf8>);
typedef _SetHandleNative = Int Function(Pointer<Opaque>, Pointer<Opaque>);
typedef _GetBoolNative = Int Function(Pointer<Opaque>, Pointer<Bool>);
typedef _GetIntNative = Int Function(Pointer<Opaque>, Pointer<Int>);
typedef _GetSizeNative = Int Function(Pointer<Opaque>, Pointer<Size>);
typedef _GetDoubleNative = Int Function(Pointer<Opaque>, Pointer<Double>);
typedef _GetStringNative = Int Function(Pointer<Opaque>, _OutString);
typedef _GetHandleNative = Int Function(Pointer<Opaque>, _OutHandle);
typedef _CreateChildNative =
    Int Function(Pointer<Opaque>, Pointer<Opaque>, _OutHandle);
typedef _EngineSettingsSetSupportedLoraRanksNative =
    Int Function(Pointer<Opaque>, Pointer<Int>, Size);
typedef _GuardedEngineCreateNative =
    Pointer<Opaque> Function(
      Pointer<NativeFunction<_GetHandleNative>>,
      Pointer<Opaque>,
      Pointer<Int32>,
    );
typedef _GuardedChildCreateNative =
    Pointer<Opaque> Function(
      Pointer<NativeFunction<_CreateChildNative>>,
      Pointer<Opaque>,
      Pointer<Opaque>,
      Pointer<Int32>,
    );
typedef _ConversationConfigSetStreamToolCallsNative =
    Int Function(Pointer<Opaque>, Bool, Pointer<Utf8>);
typedef _InputDataCreateNative =
    Int Function(Int, Pointer<Void>, Size, _OutHandle);
typedef _SessionRunPrefillNative =
    Int Function(Pointer<Opaque>, Pointer<Pointer<Opaque>>, Size);
typedef _SessionGenerateContentNative =
    Int Function(Pointer<Opaque>, Pointer<Pointer<Opaque>>, Size, _OutHandle);
typedef _SessionGenerateContentStreamNative =
    Int Function(
      Pointer<Opaque>,
      Pointer<Pointer<Opaque>>,
      Size,
      _StreamPointer,
      Pointer<Void>,
    );
typedef _ConversationSendMessageNative =
    Int Function(
      Pointer<Opaque>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Opaque>,
      _OutHandle,
    );
typedef _StreamChunkCallbackNative =
    Void Function(Pointer<Void>, Pointer<Opaque>);
typedef _StreamPointer = Pointer<NativeFunction<_StreamChunkCallbackNative>>;
typedef _DartStreamCallbackNative =
    Void Function(
      Pointer<Utf8>,
      Bool,
      Int,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
    );
typedef _ConversationSendMessageStreamNative =
    Int Function(
      Pointer<Opaque>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Opaque>,
      _StreamPointer,
      Pointer<Void>,
    );
typedef _ConversationRenderMessageToStringNative =
    Int Function(Pointer<Opaque>, Pointer<Utf8>, _OutString);
typedef _BenchmarkInfoGetValueAtNative =
    Int Function(Pointer<Opaque>, Size, Pointer<Double>);
typedef _BenchmarkInfoGetCountAtNative =
    Int Function(Pointer<Opaque>, Size, Pointer<Size>);

@Native<_EngineSettingsCreateNative>(
  symbol: 'litert_lm_engine_settings_create',
  assetId: _codeAssetName,
)
external int _engineSettingsCreate(
  Pointer<Utf8> modelPath,
  Pointer<Utf8> backend,
  Pointer<Utf8> visionBackend,
  Pointer<Utf8> audioBackend,
  _OutHandle out,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_engine_settings_delete',
  assetId: _codeAssetName,
)
external void _engineSettingsDelete(Pointer<Opaque> settings);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_max_num_tokens',
  assetId: _codeAssetName,
)
external int _engineSettingsSetMaxNumTokens(
  Pointer<Opaque> settings,
  int maxNumTokens,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_max_num_images',
  assetId: _codeAssetName,
)
external int _engineSettingsSetMaxNumImages(
  Pointer<Opaque> settings,
  int maxNumImages,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_max_vision_tokens_per_image',
  assetId: _codeAssetName,
)
external int _engineSettingsSetMaxVisionTokensPerImage(
  Pointer<Opaque> settings,
  int maxVisionTokensPerImage,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_engine_settings_set_cache_dir',
  assetId: _codeAssetName,
)
external int _engineSettingsSetCacheDir(
  Pointer<Opaque> settings,
  Pointer<Utf8> cacheDir,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_engine_settings_set_litert_dispatch_lib_dir',
  assetId: _codeAssetName,
)
external int _engineSettingsSetLiteRtDispatchLibDir(
  Pointer<Opaque> settings,
  Pointer<Utf8> libDir,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_num_threads',
  assetId: _codeAssetName,
)
external int _engineSettingsSetNumThreads(
  Pointer<Opaque> settings,
  int numThreads,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_audio_num_threads',
  assetId: _codeAssetName,
)
external int _engineSettingsSetAudioNumThreads(
  Pointer<Opaque> settings,
  int numThreads,
);

@Native<Int Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_engine_settings_enable_benchmark',
  assetId: _codeAssetName,
)
external int _engineSettingsEnableBenchmark(Pointer<Opaque> settings);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_num_prefill_tokens',
  assetId: _codeAssetName,
)
external int _engineSettingsSetNumPrefillTokens(
  Pointer<Opaque> settings,
  int numPrefillTokens,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_num_decode_tokens',
  assetId: _codeAssetName,
)
external int _engineSettingsSetNumDecodeTokens(
  Pointer<Opaque> settings,
  int numDecodeTokens,
);

@Native<Int Function(_OutHandle)>(
  symbol: 'litert_lm_speculative_decoding_config_create',
  assetId: _codeAssetName,
)
external int _speculationCreate(_OutHandle out);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_speculative_decoding_config_delete',
  assetId: _codeAssetName,
)
external void _speculationDelete(Pointer<Opaque> spec);

@Native<_SetIntNative>(
  symbol: 'litert_lm_speculative_decoding_config_set_mode',
  assetId: _codeAssetName,
)
external int _speculationSetMode(Pointer<Opaque> spec, int mode);

@Native<_SetFloatNative>(
  symbol: 'litert_lm_speculative_decoding_config_set_lenience',
  assetId: _codeAssetName,
)
external int _speculationSetLenience(Pointer<Opaque> spec, double lenience);

@Native<_SetHandleNative>(
  symbol: 'litert_lm_engine_settings_set_speculative_decoding_config',
  assetId: _codeAssetName,
)
external int _engineSettingsSetSpeculation(
  Pointer<Opaque> settings,
  Pointer<Opaque> spec,
);

@Native<_SetHandleNative>(
  symbol: 'litert_lm_session_config_set_speculative_decoding_config',
  assetId: _codeAssetName,
)
external int _sessionConfigSetSpeculation(
  Pointer<Opaque> config,
  Pointer<Opaque> spec,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_lora_rank',
  assetId: _codeAssetName,
)
external int _engineSettingsSetLoraRank(Pointer<Opaque> settings, int loraRank);

@Native<_EngineSettingsSetSupportedLoraRanksNative>(
  symbol: 'litert_lm_engine_settings_set_supported_lora_ranks',
  assetId: _codeAssetName,
)
external int _engineSettingsSetSupportedLoraRanks(
  Pointer<Opaque> settings,
  Pointer<Int> loraRanks,
  int numRanks,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_engine_settings_set_audio_lora_rank',
  assetId: _codeAssetName,
)
external int _engineSettingsSetAudioLoraRank(
  Pointer<Opaque> settings,
  int loraRank,
);

@Native<_EngineSettingsSetSupportedLoraRanksNative>(
  symbol: 'litert_lm_engine_settings_set_supported_audio_lora_ranks',
  assetId: _codeAssetName,
)
external int _engineSettingsSetSupportedAudioLoraRanks(
  Pointer<Opaque> settings,
  Pointer<Int> loraRanks,
  int numRanks,
);

@Native<_GetHandleNative>(
  symbol: 'litert_lm_engine_create',
  assetId: _codeAssetName,
)
external int _engineCreate(Pointer<Opaque> settings, _OutHandle out);

@Native<_GuardedEngineCreateNative>(
  symbol: 'litertlm_engine_create_guarded',
  assetId: _nativeFfiSupportAssetName,
)
external Pointer<Opaque> _guardedEngineCreate(
  Pointer<NativeFunction<_GetHandleNative>> create,
  Pointer<Opaque> settings,
  Pointer<Int32> status,
);

@Native<_CreateChildNative>(
  symbol: 'litert_lm_engine_create_session',
  assetId: _codeAssetName,
)
external int _engineCreateSession(
  Pointer<Opaque> engine,
  Pointer<Opaque> sessionConfig,
  _OutHandle out,
);

@Native<_GuardedChildCreateNative>(
  symbol: 'litertlm_engine_create_session_guarded',
  assetId: _nativeFfiSupportAssetName,
)
external Pointer<Opaque> _guardedEngineCreateSession(
  Pointer<NativeFunction<_CreateChildNative>> create,
  Pointer<Opaque> engine,
  Pointer<Opaque> sessionConfig,
  Pointer<Int32> status,
);

@Native<Int Function(_OutHandle)>(
  symbol: 'litert_lm_session_config_create',
  assetId: _codeAssetName,
)
external int _sessionConfigCreate(_OutHandle out);

@Native<Int Function(Int, _OutHandle)>(
  symbol: 'litert_lm_sampler_params_create',
  assetId: _codeAssetName,
)
external int _samplerParamsCreate(int type, _OutHandle out);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_sampler_params_delete',
  assetId: _codeAssetName,
)
external void _samplerParamsDelete(Pointer<Opaque> params);

@Native<Int Function(Pointer<Opaque>, Int32)>(
  symbol: 'litert_lm_sampler_params_set_top_k',
  assetId: _codeAssetName,
)
external int _samplerParamsSetTopK(Pointer<Opaque> params, int topK);

@Native<_SetFloatNative>(
  symbol: 'litert_lm_sampler_params_set_top_p',
  assetId: _codeAssetName,
)
external int _samplerParamsSetTopP(Pointer<Opaque> params, double topP);

@Native<_SetFloatNative>(
  symbol: 'litert_lm_sampler_params_set_temperature',
  assetId: _codeAssetName,
)
external int _samplerParamsSetTemperature(
  Pointer<Opaque> params,
  double temperature,
);

@Native<Int Function(Pointer<Opaque>, Int32)>(
  symbol: 'litert_lm_sampler_params_set_seed',
  assetId: _codeAssetName,
)
external int _samplerParamsSetSeed(Pointer<Opaque> params, int seed);

@Native<_SetHandleNative>(
  symbol: 'litert_lm_session_config_set_sampler_params',
  assetId: _codeAssetName,
)
external int _sessionConfigSetSamplerParams(
  Pointer<Opaque> config,
  Pointer<Opaque> samplerParams,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_session_config_set_max_output_tokens',
  assetId: _codeAssetName,
)
external int _sessionConfigSetMaxOutputTokens(
  Pointer<Opaque> config,
  int maxOutputTokens,
);

@Native<_SetBoolNative>(
  symbol: 'litert_lm_session_config_set_apply_prompt_template',
  assetId: _codeAssetName,
)
external int _sessionConfigSetApplyPromptTemplate(
  Pointer<Opaque> config,
  bool applyPromptTemplate,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_session_config_set_lora_path',
  assetId: _codeAssetName,
)
external int _sessionConfigSetLoraPath(
  Pointer<Opaque> config,
  Pointer<Utf8> loraPath,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_session_config_set_audio_lora_path',
  assetId: _codeAssetName,
)
external int _sessionConfigSetAudioLoraPath(
  Pointer<Opaque> config,
  Pointer<Utf8> audioLoraPath,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_session_config_delete',
  assetId: _codeAssetName,
)
external void _sessionConfigDelete(Pointer<Opaque> config);

@Native<Int Function(_OutHandle)>(
  symbol: 'litert_lm_conversation_config_create',
  assetId: _codeAssetName,
)
external int _conversationConfigCreate(_OutHandle out);

@Native<_SetHandleNative>(
  symbol: 'litert_lm_conversation_config_set_session_config',
  assetId: _codeAssetName,
)
external int _conversationConfigSetSessionConfig(
  Pointer<Opaque> config,
  Pointer<Opaque> sessionConfig,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_conversation_config_set_system_message',
  assetId: _codeAssetName,
)
external int _conversationConfigSetSystemMessage(
  Pointer<Opaque> config,
  Pointer<Utf8> systemMessageJson,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_conversation_config_set_messages',
  assetId: _codeAssetName,
)
external int _conversationConfigSetMessages(
  Pointer<Opaque> config,
  Pointer<Utf8> messagesJson,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_conversation_config_set_tools',
  assetId: _codeAssetName,
)
external int _conversationConfigSetTools(
  Pointer<Opaque> config,
  Pointer<Utf8> toolsJson,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_conversation_config_set_extra_context',
  assetId: _codeAssetName,
)
external int _conversationConfigSetExtraContext(
  Pointer<Opaque> config,
  Pointer<Utf8> extraContextJson,
);

@Native<_SetStringNative>(
  symbol: 'litert_lm_conversation_config_set_prompt_template',
  assetId: _codeAssetName,
)
external int _conversationConfigSetPromptTemplate(
  Pointer<Opaque> config,
  Pointer<Utf8> template,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_conversation_config_set_constraint_provider',
  assetId: _codeAssetName,
)
external int _conversationConfigSetConstraintProvider(
  Pointer<Opaque> config,
  int provider,
);

@Native<_SetBoolNative>(
  symbol: 'litert_lm_conversation_config_set_enable_constrained_decoding',
  assetId: _codeAssetName,
)
external int _conversationConfigSetEnableConstrainedDecoding(
  Pointer<Opaque> config,
  bool enableConstrainedDecoding,
);

@Native<_SetBoolNative>(
  symbol:
      'litert_lm_conversation_config_set_filter_channel_content_from_kv_cache',
  assetId: _codeAssetName,
)
external int _conversationConfigSetFilterChannelContentFromKvCache(
  Pointer<Opaque> config,
  bool filterChannelContentFromKvCache,
);

@Native<_ConversationConfigSetStreamToolCallsNative>(
  symbol: 'litert_lm_conversation_config_set_stream_tool_calls',
  assetId: _codeAssetName,
)
external int _conversationConfigSetStreamToolCalls(
  Pointer<Opaque> config,
  bool streamToolCalls,
  Pointer<Utf8> channelName,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_conversation_config_delete',
  assetId: _codeAssetName,
)
external void _conversationConfigDelete(Pointer<Opaque> config);

@Native<Int Function(_OutHandle)>(
  symbol: 'litert_lm_conversation_optional_args_create',
  assetId: _codeAssetName,
)
external int _conversationOptionalArgsCreate(_OutHandle out);

@Native<_SetStringNative>(
  symbol: 'litert_lm_conversation_optional_args_set_tool_choice',
  assetId: _codeAssetName,
)
external int _conversationOptionalArgsSetToolChoice(
  Pointer<Opaque> args,
  Pointer<Utf8> json,
);

@Native<Int Function(Pointer<Opaque>, Int, Pointer<Utf8>)>(
  symbol: 'litert_lm_conversation_optional_args_set_constraint',
  assetId: _codeAssetName,
)
external int _conversationOptionalArgsSetConstraint(
  Pointer<Opaque> args,
  int type,
  Pointer<Utf8> constraint,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_conversation_optional_args_set_visual_token_budget',
  assetId: _codeAssetName,
)
external int _conversationOptionalArgsSetVisualTokenBudget(
  Pointer<Opaque> optionalArgs,
  int visualTokenBudget,
);

@Native<_SetIntNative>(
  symbol: 'litert_lm_conversation_optional_args_set_max_output_tokens',
  assetId: _codeAssetName,
)
external int _conversationOptionalArgsSetMaxOutputTokens(
  Pointer<Opaque> optionalArgs,
  int maxOutputTokens,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_conversation_optional_args_delete',
  assetId: _codeAssetName,
)
external void _conversationOptionalArgsDelete(Pointer<Opaque> optionalArgs);

@Native<_CreateChildNative>(
  symbol: 'litert_lm_conversation_create',
  assetId: _codeAssetName,
)
external int _conversationCreate(
  Pointer<Opaque> engine,
  Pointer<Opaque> config,
  _OutHandle out,
);

@Native<_GuardedChildCreateNative>(
  symbol: 'litertlm_conversation_create_guarded',
  assetId: _nativeFfiSupportAssetName,
)
external Pointer<Opaque> _guardedConversationCreate(
  Pointer<NativeFunction<_CreateChildNative>> create,
  Pointer<Opaque> engine,
  Pointer<Opaque> config,
  Pointer<Int32> status,
);

@Native<_GetHandleNative>(
  symbol: 'litert_lm_conversation_clone',
  assetId: _codeAssetName,
)
external int _conversationClone(Pointer<Opaque> conversation, _OutHandle out);

@Native<_GetHandleNative>(
  symbol: 'litert_lm_session_clone',
  assetId: _codeAssetName,
)
external int _sessionClone(Pointer<Opaque> session, _OutHandle out);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_session_delete',
  assetId: _codeAssetName,
)
external void _sessionDelete(Pointer<Opaque> session);

@Native<Int Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_session_cancel_process',
  assetId: _codeAssetName,
)
external int _sessionCancelProcess(Pointer<Opaque> session);

@Native<_InputDataCreateNative>(
  symbol: 'litert_lm_input_data_create',
  assetId: _codeAssetName,
)
external int _inputDataCreate(
  int type,
  Pointer<Void> data,
  int size,
  _OutHandle out,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_input_data_delete',
  assetId: _codeAssetName,
)
external void _inputDataDelete(Pointer<Opaque> inputData);

@Native<_SessionRunPrefillNative>(
  symbol: 'litert_lm_session_run_prefill',
  assetId: _codeAssetName,
)
external int _sessionRunPrefill(
  Pointer<Opaque> session,
  Pointer<Pointer<Opaque>> inputs,
  int numInputs,
);

@Native<_GetHandleNative>(
  symbol: 'litert_lm_session_run_decode',
  assetId: _codeAssetName,
)
external int _sessionRunDecode(Pointer<Opaque> session, _OutHandle out);

@Native<_SessionGenerateContentNative>(
  symbol: 'litert_lm_session_generate_content',
  assetId: _codeAssetName,
)
external int _sessionGenerateContent(
  Pointer<Opaque> session,
  Pointer<Pointer<Opaque>> inputs,
  int numInputs,
  _OutHandle out,
);

@Native<_SessionGenerateContentStreamNative>(
  symbol: 'litert_lm_session_generate_content_stream',
  assetId: _codeAssetName,
)
external int _sessionGenerateContentStream(
  Pointer<Opaque> session,
  Pointer<Pointer<Opaque>> inputs,
  int numInputs,
  _StreamPointer callback,
  Pointer<Void> callbackData,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_responses_delete',
  assetId: _codeAssetName,
)
external void _responsesDelete(Pointer<Opaque> responses);

@Native<_GetSizeNative>(
  symbol: 'litert_lm_responses_get_num_candidates',
  assetId: _codeAssetName,
)
external int _responsesGetNumCandidates(
  Pointer<Opaque> responses,
  Pointer<Size> out,
);

@Native<Int Function(Pointer<Opaque>, Size, _OutString)>(
  symbol: 'litert_lm_responses_get_response_text_at',
  assetId: _codeAssetName,
)
external int _responsesGetResponseTextAt(
  Pointer<Opaque> responses,
  int index,
  _OutString out,
);

@Native<_ConversationSendMessageNative>(
  symbol: 'litert_lm_conversation_send_message',
  assetId: _codeAssetName,
)
external int _conversationSendMessage(
  Pointer<Opaque> conversation,
  Pointer<Utf8> messageJson,
  Pointer<Utf8> extraContext,
  Pointer<Opaque> optionalArgs,
  _OutHandle out,
);

@Native<_ConversationSendMessageStreamNative>(
  symbol: 'litert_lm_conversation_send_message_stream',
  assetId: _codeAssetName,
)
external int _conversationSendMessageStream(
  Pointer<Opaque> conversation,
  Pointer<Utf8> messageJson,
  Pointer<Utf8> extraContext,
  Pointer<Opaque> optionalArgs,
  _StreamPointer callback,
  Pointer<Void> callbackData,
);

@Native<_GetStringNative>(
  symbol: 'litert_lm_stream_chunk_get_text',
  assetId: _codeAssetName,
)
external int _streamChunkGetText(Pointer<Opaque> chunk, _OutString out);

@Native<_GetBoolNative>(
  symbol: 'litert_lm_stream_chunk_is_final',
  assetId: _codeAssetName,
)
external int _streamChunkIsFinal(Pointer<Opaque> chunk, Pointer<Bool> out);

@Native<_GetStringNative>(
  symbol: 'litert_lm_stream_chunk_get_error',
  assetId: _codeAssetName,
)
external int _streamChunkGetError(Pointer<Opaque> chunk, _OutString out);

@Native<_GetIntNative>(
  symbol: 'litert_lm_stream_chunk_get_status_code',
  assetId: _codeAssetName,
)
external int _streamChunkGetStatus(Pointer<Opaque> chunk, Pointer<Int> out);

@Native<_GetStringNative>(
  symbol: 'litert_lm_stream_chunk_get_finish_reason',
  assetId: _codeAssetName,
)
external int _streamChunkGetFinishReason(Pointer<Opaque> chunk, _OutString out);

@Native<_GetStringNative>(
  symbol: 'litert_lm_stream_chunk_get_executor_stats_json',
  assetId: _codeAssetName,
)
external int _streamChunkGetExecutorStats(
  Pointer<Opaque> chunk,
  _OutString out,
);

@Native<
  Pointer<Void> Function(
    Pointer<NativeFunction<_DartStreamCallbackNative>>,
    Pointer<NativeFunction<_GetStringNative>>,
    Pointer<NativeFunction<_GetBoolNative>>,
    Pointer<NativeFunction<_GetStringNative>>,
    Pointer<NativeFunction<_GetIntNative>>,
    Pointer<NativeFunction<_GetStringNative>>,
    Pointer<NativeFunction<_GetStringNative>>,
    Pointer<NativeFunction<_GetLastErrorNative>>,
  )
>(
  symbol: 'litertlm_stream_callback_context_create',
  assetId: _nativeFfiSupportAssetName,
)
external Pointer<Void> _streamCallbackContextCreate(
  Pointer<NativeFunction<_DartStreamCallbackNative>> callback,
  Pointer<NativeFunction<_GetStringNative>> getText,
  Pointer<NativeFunction<_GetBoolNative>> isFinal,
  Pointer<NativeFunction<_GetStringNative>> getError,
  Pointer<NativeFunction<_GetIntNative>> getStatus,
  Pointer<NativeFunction<_GetStringNative>> getReason,
  Pointer<NativeFunction<_GetStringNative>> getStats,
  Pointer<NativeFunction<_GetLastErrorNative>> lastError,
);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'litertlm_stream_callback_context_delete',
  assetId: _nativeFfiSupportAssetName,
)
external void _streamCallbackContextDelete(Pointer<Void> context);

@Native<_ConversationRenderMessageToStringNative>(
  symbol: 'litert_lm_conversation_render_message_to_string',
  assetId: _codeAssetName,
)
external int _conversationRenderMessageToString(
  Pointer<Opaque> conversation,
  Pointer<Utf8> messageJson,
  _OutString out,
);

@Native<_GetStringNative>(
  symbol: 'litert_lm_conversation_render_preface_to_string',
  assetId: _codeAssetName,
)
external int _conversationRenderPrefaceToString(
  Pointer<Opaque> conversation,
  _OutString out,
);

@Native<_StreamChunkCallbackNative>(
  symbol: 'litertlm_stream_callback_bridge',
  assetId: _nativeFfiSupportAssetName,
)
external void _streamChunkCallbackBridge(
  Pointer<Void> callbackData,
  Pointer<Opaque> chunk,
);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'litertlm_free',
  assetId: _nativeFfiSupportAssetName,
)
external void _nativeFree(Pointer<Void> pointer);

@Native<Int Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_conversation_cancel_process',
  assetId: _codeAssetName,
)
external int _conversationCancelProcess(Pointer<Opaque> conversation);

@Native<_GetSizeNative>(
  symbol: 'litert_lm_conversation_get_token_count',
  assetId: _codeAssetName,
)
external int _conversationGetTokenCount(
  Pointer<Opaque> conversation,
  Pointer<Size> out,
);

@Native<_GetHandleNative>(
  symbol: 'litert_lm_conversation_get_benchmark_info',
  assetId: _codeAssetName,
)
external int _conversationGetBenchmarkInfo(
  Pointer<Opaque> conversation,
  _OutHandle out,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_benchmark_info_delete',
  assetId: _codeAssetName,
)
external void _benchmarkInfoDelete(Pointer<Opaque> benchmarkInfo);

@Native<_GetIntNative>(
  symbol: 'litert_lm_benchmark_info_get_max_num_tokens',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetMaxNumTokens(
  Pointer<Opaque> info,
  Pointer<Int> out,
);

@Native<_GetDoubleNative>(
  symbol: 'litert_lm_benchmark_info_get_init_to_first_token_time_in_second',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetInitToFirstToken(
  Pointer<Opaque> info,
  Pointer<Double> out,
);

@Native<_GetDoubleNative>(
  symbol: 'litert_lm_benchmark_info_get_time_to_first_token',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetTimeToFirstToken(
  Pointer<Opaque> benchmarkInfo,
  Pointer<Double> out,
);

@Native<_GetDoubleNative>(
  symbol: 'litert_lm_benchmark_info_get_total_init_time_in_second',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetTotalInitTimeInSecond(
  Pointer<Opaque> benchmarkInfo,
  Pointer<Double> out,
);

@Native<_GetSizeNative>(
  symbol: 'litert_lm_benchmark_info_get_num_prefill_turns',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetNumPrefillTurns(
  Pointer<Opaque> benchmarkInfo,
  Pointer<Size> out,
);

@Native<_GetSizeNative>(
  symbol: 'litert_lm_benchmark_info_get_num_decode_turns',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetNumDecodeTurns(
  Pointer<Opaque> benchmarkInfo,
  Pointer<Size> out,
);

@Native<_BenchmarkInfoGetCountAtNative>(
  symbol: 'litert_lm_benchmark_info_get_prefill_token_count_at',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetPrefillTokenCountAt(
  Pointer<Opaque> benchmarkInfo,
  int index,
  Pointer<Size> out,
);

@Native<_BenchmarkInfoGetCountAtNative>(
  symbol: 'litert_lm_benchmark_info_get_decode_token_count_at',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetDecodeTokenCountAt(
  Pointer<Opaque> benchmarkInfo,
  int index,
  Pointer<Size> out,
);

@Native<_BenchmarkInfoGetValueAtNative>(
  symbol: 'litert_lm_benchmark_info_get_prefill_tokens_per_sec_at',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetPrefillTokensPerSecondAt(
  Pointer<Opaque> benchmarkInfo,
  int index,
  Pointer<Double> out,
);

@Native<_BenchmarkInfoGetValueAtNative>(
  symbol: 'litert_lm_benchmark_info_get_decode_tokens_per_sec_at',
  assetId: _codeAssetName,
)
external int _benchmarkInfoGetDecodeTokensPerSecondAt(
  Pointer<Opaque> benchmarkInfo,
  int index,
  Pointer<Double> out,
);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_conversation_delete',
  assetId: _codeAssetName,
)
external void _conversationDelete(Pointer<Opaque> conversation);

@Native<_GetStringNative>(
  symbol: 'litert_lm_json_response_get_string',
  assetId: _codeAssetName,
)
external int _jsonResponseGetString(Pointer<Opaque> response, _OutString out);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_json_response_delete',
  assetId: _codeAssetName,
)
external void _jsonResponseDelete(Pointer<Opaque> response);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_engine_delete',
  assetId: _codeAssetName,
)
external void _engineDelete(Pointer<Opaque> engine);

@Native<Int Function(Int)>(
  symbol: 'litert_lm_set_min_log_level',
  assetId: _codeAssetName,
)
external int _setMinimumLogLevel(int level);

@Native<Int Function(Pointer<Utf8>, _OutHandle)>(
  symbol: 'litert_lm_loaded_file_create',
  assetId: _codeAssetName,
)
external int _loadedFileCreate(Pointer<Utf8> modelPath, _OutHandle out);

@Native<Void Function(Pointer<Opaque>)>(
  symbol: 'litert_lm_loaded_file_delete',
  assetId: _codeAssetName,
)
external void _loadedFileDelete(Pointer<Opaque> loadedFile);

@Native<_GetBoolNative>(
  symbol: 'litert_lm_loaded_file_has_speculative_decoding_support',
  assetId: _codeAssetName,
)
external int _loadedFileHasSpeculativeDecodingSupport(
  Pointer<Opaque> loadedFile,
  Pointer<Bool> out,
);

@Native<_GetIntNative>(
  symbol: 'litert_lm_loaded_file_model_type',
  assetId: _codeAssetName,
)
external int _modelType(Pointer<Opaque> file, Pointer<Int> out);

@Native<_GetStringNative>(
  symbol: 'litert_lm_loaded_file_min_runtime_version',
  assetId: _codeAssetName,
)
external int _minRuntimeVersion(Pointer<Opaque> file, _OutString out);

@Native<Int Function(Pointer<Opaque>, Pointer<Uint32>)>(
  symbol: 'litert_lm_loaded_file_max_context_tokens',
  assetId: _codeAssetName,
)
external int _maxContextTokens(Pointer<Opaque> file, Pointer<Uint32> out);

@Native<Int Function(Pointer<Opaque>, Pointer<Int32>)>(
  symbol: 'litert_lm_loaded_file_max_vision_token_budget',
  assetId: _codeAssetName,
)
external int _maxVisionTokenBudget(Pointer<Opaque> file, Pointer<Int32> out);

@Native<_GetBoolNative>(
  symbol: 'litert_lm_loaded_file_is_dynamic_context',
  assetId: _codeAssetName,
)
external int _isDynamicContext(Pointer<Opaque> file, Pointer<Bool> out);

@Native<_GetBoolNative>(
  symbol: 'litert_lm_loaded_file_supports_thinking',
  assetId: _codeAssetName,
)
external int _supportsThinking(Pointer<Opaque> file, Pointer<Bool> out);

@Native<_GetBoolNative>(
  symbol: 'litert_lm_loaded_file_supports_function_calling',
  assetId: _codeAssetName,
)
external int _supportsFunctionCalling(Pointer<Opaque> file, Pointer<Bool> out);

@Native<_GetIntNative>(
  symbol: 'litert_lm_loaded_file_sampler_type',
  assetId: _codeAssetName,
)
external int _samplerType(Pointer<Opaque> file, Pointer<Int> out);

@Native<Int Function(Pointer<Opaque>, Pointer<Int32>)>(
  symbol: 'litert_lm_loaded_file_sampler_top_k',
  assetId: _codeAssetName,
)
external int _samplerTopK(Pointer<Opaque> file, Pointer<Int32> out);

@Native<Int Function(Pointer<Opaque>, Pointer<Float>)>(
  symbol: 'litert_lm_loaded_file_sampler_top_p',
  assetId: _codeAssetName,
)
external int _samplerTopP(Pointer<Opaque> file, Pointer<Float> out);

@Native<Int Function(Pointer<Opaque>, Pointer<Float>)>(
  symbol: 'litert_lm_loaded_file_sampler_temperature',
  assetId: _codeAssetName,
)
external int _samplerTemperature(Pointer<Opaque> file, Pointer<Float> out);

@Native<Int Function(Pointer<Opaque>, Int, Pointer<Bool>)>(
  symbol: 'litert_lm_loaded_file_supports_input_modality',
  assetId: _codeAssetName,
)
external int _supportsInputModality(
  Pointer<Opaque> file,
  int modality,
  Pointer<Bool> out,
);

@Native<Int Function(Pointer<Opaque>, Int, Pointer<Int>, Size, Pointer<Size>)>(
  symbol: 'litert_lm_loaded_file_modality_supported_backends',
  assetId: _codeAssetName,
)
external int _supportedBackends(
  Pointer<Opaque> file,
  int modality,
  Pointer<Int> backends,
  int capacity,
  Pointer<Size> count,
);
