import 'dart:async';
import 'dart:convert';

import '../native/runtime.dart';
import 'benchmark.dart';
import 'config.dart';
import 'exceptions.dart';
import 'experimental_flags.dart';
import 'message.dart';
import 'session.dart';
import 'tool.dart';

const _recurringToolCallLimit = 25;

/// Receives chunks from callback-style conversation streaming.
abstract interface class MessageCallback {
  /// Creates a callback from individual lifecycle handlers.
  factory MessageCallback.from({
    required void Function(Message message) onMessage,
    void Function()? onDone,
    void Function(Object error, StackTrace stackTrace)? onError,
  }) {
    return _ForwardingMessageCallback(
      onMessage: onMessage,
      onDone: onDone ?? () {},
      onError: onError ?? (_, _) {},
    );
  }

  /// Called for each chunk, including the last [Message.isEndOfTurn] message.
  void onMessage(Message message);

  /// Called when the stream finishes successfully.
  void onDone();

  /// Called when the stream fails.
  void onError(Object error, StackTrace stackTrace);
}

enum _EngineState { created, initializing, initialized, failed, disposed }

/// Manages the lifecycle of a LiteRT-LM engine.
class Engine {
  /// Creates an engine with the given configuration.
  Engine({required this.engineConfig});

  /// The configuration for the engine.
  final EngineConfig engineConfig;
  EngineHandle? _handle;
  _EngineState _state = _EngineState.created;
  int _creatingChildren = 0;
  int _children = 0;
  bool _benchmarkEnabled = false;
  Future<void>? _closing;

  /// Whether the engine is initialized and ready for use.
  bool get isInitialized => _state == _EngineState.initialized;

  /// Initializes the native LiteRT-LM engine.
  Future<void> initialize() async {
    if (_state == _EngineState.initialized ||
        _state == _EngineState.initializing) {
      throw const LiteRtLmException(
        'Engine is already initializing or initialized.',
      );
    }
    if (_state == _EngineState.failed) {
      throw const LiteRtLmException('Engine failed and must be disposed.');
    }
    if (_state == _EngineState.disposed) {
      throw const LiteRtLmException('Engine is already disposed.');
    }
    _state = _EngineState.initializing;
    try {
      validateSpeculation(engineConfig.speculativeDecodingConfig);
      _benchmarkEnabled = ExperimentalFlags.enableBenchmark;
      _handle = await LiteRtLmNativeRuntime.instance.initializeEngine(
        engineConfig,
      );
      _state = _EngineState.initialized;
    } catch (_) {
      _state = _EngineState.failed;
      rethrow;
    }
  }

  /// Creates a new conversation from the initialized engine.
  Future<Conversation> createConversation([
    ConversationConfig conversationConfig = const ConversationConfig(),
  ]) => _createChild((engine) async {
    validateSpeculation(conversationConfig.speculativeDecodingConfig);
    final tools = ToolManager(tools: conversationConfig.tools);
    final constrained = ExperimentalFlags.enableConversationConstrainedDecoding;
    final handle = await LiteRtLmNativeRuntime.instance.createConversation(
      engine,
      conversationConfig,
    );
    return Conversation._(
      this,
      handle,
      tools,
      automaticToolCalling: conversationConfig.automaticToolCalling,
      constrained: constrained && conversationConfig.tools.isNotEmpty,
      responseFormatEnabled: conversationConfig.enableResponseFormat,
    );
  });

  /// Creates a new lower-level session from the initialized engine.
  Future<Session> createSession([
    SessionConfig sessionConfig = const SessionConfig(),
  ]) => _createChild((engine) async {
    validateSpeculation(sessionConfig.speculativeDecodingConfig);
    final handle = await LiteRtLmNativeRuntime.instance.createSession(
      engine,
      sessionConfig,
    );
    return Session._(this, handle);
  });

  Future<T> _createChild<T>(Future<T> Function(EngineHandle) create) async {
    _ensureInitialized();
    _creatingChildren++;
    try {
      return await create(_handle!);
    } on LiteRtLmRuntimeException {
      _state = _EngineState.failed;
      rethrow;
    } finally {
      _creatingChildren--;
    }
  }

  /// Releases the engine. Dispose all conversations and sessions first.
  Future<void> dispose() async {
    if (_state == _EngineState.initializing || _creatingChildren != 0) {
      throw const LiteRtLmException('Engine is busy.');
    }
    if (_children != 0) {
      throw const LiteRtLmException(
        'Dispose all conversations and sessions before the engine.',
      );
    }
    _state = _EngineState.disposed;
    final handle = _handle;
    if (handle != null) {
      await (_closing ??= LiteRtLmNativeRuntime.instance.deleteEngine(handle));
      _handle = null;
    }
  }

  void _ensureInitialized() {
    if (_state == _EngineState.failed) {
      throw const LiteRtLmException('Engine failed and must be disposed.');
    }
    if (_state == _EngineState.disposed) {
      throw const LiteRtLmException('Engine is already disposed.');
    }
    if (_state != _EngineState.initialized) {
      throw const LiteRtLmException('Engine is not initialized.');
    }
  }
}

/// A native handle stays owned by the engine until its last callback drains.
abstract class _EngineChild<H> {
  _EngineChild(this._engine, this._handle) {
    _engine._children++;
  }

  final Engine _engine;
  final H _handle;
  Completer<void>? _idle;
  Completer<void>? _generation;
  bool _cancelled = false;
  bool _inTool = false;
  Future<void>? _closing;

  /// Whether this handle can still be used for inference.
  bool get isAlive => !_cancelled && _closing == null && _engine.isInitialized;

  Future<T> _run<T>(
    Future<T> Function() action, {
    bool generating = false,
  }) async {
    if (!isAlive) {
      throw const LiteRtLmException('Handle is no longer alive.');
    }
    if (_idle != null) {
      throw const LiteRtLmException('An operation is already in progress.');
    }
    final idle = _idle = Completer<void>();
    if (generating) _generation = Completer<void>();
    try {
      final result = await action();
      if (_cancelled) {
        throw const LiteRtLmException('Generation was cancelled.');
      }
      return result;
    } on LiteRtLmNativeException catch (error) {
      if (error.statusCode == LiteRtLmStatusCode.cancelled) {
        _cancelled = true;
      }
      rethrow;
    } finally {
      _generation = null;
      _idle = null;
      idle.complete();
    }
  }

  Stream<T> _stream<T>(Future<void> Function(void Function(T)) start) {
    late StreamController<T> controller;
    Completer<void>? generation;
    Future<void> pump() async {
      try {
        await _run(() {
          generation = _generation;
          return start(controller.add);
        }, generating: true);
      } catch (error, stackTrace) {
        controller.addError(error, stackTrace);
      } finally {
        unawaited(controller.close());
      }
    }

    controller = StreamController<T>(
      onListen: () => unawaited(pump()),
      onCancel: () async {
        // Dart also calls onCancel during normal completion and on error.
        if (generation != null && identical(_generation, generation)) {
          _requestCancel();
          await _idle?.future;
        }
      },
    );
    return controller.stream;
  }

  void _requestCancel() {
    final signal = _generation;
    if (signal == null || _cancelled) return;
    if (!_inTool) _cancelNative();
    _cancelled = true;
    signal.complete();
  }

  void _cancelNative();
  Future<void> _deleteNative();

  /// Cancels active generation and waits for native callbacks before deletion.
  Future<void> dispose() => _closing ??= _close();

  Future<void> _close() async {
    _requestCancel();
    await _idle?.future;
    await _deleteNative();
    _engine._children--;
  }
}

/// Represents a conversation with the LiteRT-LM model.
class Conversation extends _EngineChild<ConversationHandle> {
  Conversation._(
    super.engine,
    super.handle,
    this._toolManager, {
    required this._automaticToolCalling,
    required this._constrained,
    required this._responseFormatEnabled,
  });

  final ToolManager _toolManager;
  final bool _automaticToolCalling;
  final bool _constrained;
  final bool _responseFormatEnabled;

  /// Sends a message to the conversation and returns the response.
  Future<Message> sendMessage(
    Message message, {
    Map<String, Object?>? extraContext,
    int? maxOutputTokens,
    ToolChoice? toolChoice,
    ResponseFormat? responseFormat,
  }) => _run(
    () => _sendTurn(
      message,
      extraContext,
      maxOutputTokens,
      toolChoice,
      responseFormat,
    ),
    generating: true,
  );

  /// Streams chunks followed by one metadata-only end-of-turn message.
  /// Cancelling an active subscription makes this conversation unusable.
  Stream<Message> sendMessageStream(
    Message message, {
    Map<String, Object?>? extraContext,
    int? maxOutputTokens,
    ToolChoice? toolChoice,
    ResponseFormat? responseFormat,
  }) => _stream((emit) async {
    final end = await _sendTurn(
      message,
      extraContext,
      maxOutputTokens,
      toolChoice,
      responseFormat,
      emit: emit,
    );
    _generation = null;
    emit(end);
  });

  /// Sends a message to the conversation and streams chunks to [callback].
  Future<void> sendMessageWithCallback(
    Message message,
    MessageCallback callback, {
    Map<String, Object?>? extraContext,
    int? maxOutputTokens,
    ToolChoice? toolChoice,
    ResponseFormat? responseFormat,
  }) async {
    try {
      final end = await _run(
        () => _sendTurn(
          message,
          extraContext,
          maxOutputTokens,
          toolChoice,
          responseFormat,
          emit: callback.onMessage,
        ),
        generating: true,
      );
      callback.onMessage(end);
    } catch (error, stackTrace) {
      callback.onError(error, stackTrace);
      rethrow;
    }
    callback.onDone();
  }

  Future<Message> _sendTurn(
    Message message,
    Map<String, Object?>? extraContext,
    int? maxOutputTokens,
    ToolChoice? toolChoice,
    ResponseFormat? responseFormat, {
    void Function(Message)? emit,
  }) async {
    if (toolChoice != null && !_constrained) {
      throw const LiteRtLmException(
        'Tool choice requires tools and constrained decoding.',
      );
    }
    if (responseFormat != null && !_responseFormatEnabled) {
      throw const LiteRtLmException(
        'Enable response format on the conversation.',
      );
    }
    final runtime = LiteRtLmNativeRuntime.instance;
    var current = message;
    for (var round = 0; round < _recurringToolCallLimit; round++) {
      if (_cancelled) {
        throw const LiteRtLmException('Generation was cancelled.');
      }
      final options = SendOptions(
        extraContext: extraContext?.isEmpty == true ? null : extraContext,
        maxOutputTokens: maxOutputTokens,
        // Requiring a tool again after sending its result can loop forever.
        toolChoice: round == 0 ? toolChoice : null,
        responseFormat:
            _automaticToolCalling &&
                _toolManager.hasTools &&
                current.role != Role.tool
            ? null
            : responseFormat,
      );
      final json = jsonEncode(current.toJson());
      final calls = <ToolCall>[];
      Message? response;
      if (emit == null) {
        final result = await runtime.sendMessage(_handle, json, options);
        calls.addAll(result.toolCalls);
        response = result;
      } else {
        await runtime.sendMessageWithCallback(_handle, json, options, (chunk) {
          if (_cancelled) return;
          if (chunk.isEndOfTurn) {
            response = chunk;
          } else {
            calls.addAll(chunk.toolCalls);
            emit(chunk);
          }
        });
      }
      if (_cancelled) {
        throw const LiteRtLmException('Generation was cancelled.');
      }
      final end = response;
      if (end == null || !end.isEndOfTurn) {
        throw const LiteRtLmNativeException('Missing end-of-turn metadata.');
      }
      if (!_automaticToolCalling || calls.isEmpty) return end;
      if (round + 1 == _recurringToolCallLimit) break;
      _inTool = true;
      try {
        current = await Future.any([
          _handleToolCalls(calls),
          _generation!.future.then<Message>((_) {
            throw const LiteRtLmException('Generation was cancelled.');
          }),
        ]);
      } finally {
        _inTool = false;
      }
      if (!_cancelled) emit?.call(current);
    }
    throw const LiteRtLmException(
      'Recurring tool call limit exceeded: $_recurringToolCallLimit.',
    );
  }

  Future<Message> _handleToolCalls(List<ToolCall> toolCalls) async {
    final responses = <Content>[];
    for (final toolCall in toolCalls) {
      if (_cancelled) {
        throw const LiteRtLmException('Generation was cancelled.');
      }
      try {
        final result = await _toolManager.execute(
          name: toolCall.name,
          arguments: toolCall.arguments,
        );
        responses.add(
          Content.toolResponse(name: toolCall.name, response: result),
        );
      } catch (error) {
        throw LiteRtLmException(
          'Tool "${toolCall.name}" execution failed: $error',
        );
      }
    }
    return Message.tool(Contents(responses));
  }

  /// Makes an independent copy of the history, configuration and KV cache.
  Future<Conversation> clone() => _run(() async {
    final copy = await LiteRtLmNativeRuntime.instance.cloneConversation(
      _handle,
    );
    return Conversation._(
      _engine,
      copy,
      _toolManager,
      automaticToolCalling: _automaticToolCalling,
      constrained: _constrained,
      responseFormatEnabled: _responseFormatEnabled,
    );
  });

  /// Gets the number of tokens in the conversation KV cache.
  Future<int> getTokenCount() =>
      _run(() => LiteRtLmNativeRuntime.instance.getTokenCount(_handle));

  /// Gets benchmark information from the conversation.
  Future<BenchmarkInfo> getBenchmarkInfo() => _run(() {
    if (!_engine._benchmarkEnabled) {
      throw const LiteRtLmException(
        'Please enable the flag by setting ExperimentalFlags.enableBenchmark to true before initializing the Engine.',
      );
    }
    return LiteRtLmNativeRuntime.instance.getBenchmarkInfo(_handle);
  });

  /// Renders the message into a string according to the template.
  Future<String> renderMessageIntoString(Message message) => _run(
    () => LiteRtLmNativeRuntime.instance.renderMessageIntoString(
      _handle,
      jsonEncode(message.toJson()),
    ),
  );

  /// Renders the conversation preface into a string.
  Future<String> renderPreface() =>
      _run(() => LiteRtLmNativeRuntime.instance.renderPreface(_handle));

  /// Cancels an active turn. A cancelled conversation can only be disposed.
  Future<void> cancel() async {
    _requestCancel();
    if (_cancelled) await _idle?.future;
  }

  @override
  void _cancelNative() =>
      LiteRtLmNativeRuntime.instance.cancelConversation(_handle);

  @override
  Future<void> _deleteNative() =>
      LiteRtLmNativeRuntime.instance.deleteConversation(_handle);
}

class _ForwardingMessageCallback implements MessageCallback {
  const _ForwardingMessageCallback({
    required this._onMessage,
    required this._onDone,
    required this._onError,
  });

  final void Function(Message message) _onMessage;
  final void Function() _onDone;
  final void Function(Object error, StackTrace stackTrace) _onError;

  @override
  void onMessage(Message message) {
    _onMessage(message);
  }

  @override
  void onDone() {
    _onDone();
  }

  @override
  void onError(Object error, StackTrace stackTrace) {
    _onError(error, stackTrace);
  }
}

/// Lower-level LiteRT-LM session API.
class Session extends _EngineChild<SessionHandle> {
  Session._(super.engine, super.handle);

  /// Copies the current session, including its prefilled state.
  Future<Session> clone() => _run(() async {
    final copy = await LiteRtLmNativeRuntime.instance.cloneSession(_handle);
    return Session._(_engine, copy);
  });

  /// Runs the prefill step for the given input data.
  Future<void> runPrefill(List<InputData> inputData) => _run(
    () => LiteRtLmNativeRuntime.instance.runSessionPrefill(_handle, inputData),
    generating: true,
  );

  /// Runs the decode step and returns the generated text.
  Future<String> runDecode() => _run(
    () => LiteRtLmNativeRuntime.instance.runSessionDecode(_handle),
    generating: true,
  );

  /// Generates content from the given input data.
  Future<String> generateContent(List<InputData> inputData) => _run(
    () => LiteRtLmNativeRuntime.instance.generateSessionContent(
      _handle,
      inputData,
    ),
    generating: true,
  );

  /// Generates content from the given input data and streams text chunks.
  Stream<String> generateContentStream(List<InputData> inputData) => _stream(
    (emit) => LiteRtLmNativeRuntime.instance.generateSessionContentStream(
      _handle,
      inputData,
      (text) {
        if (!_cancelled) emit(text);
      },
    ),
  );

  /// Cancels any ongoing session processing.
  void cancelProcess() {
    if (_closing != null) {
      throw const LiteRtLmException('Session is already disposed.');
    }
    _requestCancel();
  }

  @override
  void _cancelNative() => LiteRtLmNativeRuntime.instance.cancelSession(_handle);

  @override
  Future<void> _deleteNative() =>
      LiteRtLmNativeRuntime.instance.deleteSession(_handle);
}
