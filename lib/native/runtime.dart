import 'dart:convert';

import 'none.dart'
    if (dart.library.io) 'io.dart'
    if (dart.library.js_interop) 'web.dart'
    as platform;

import '../litertlm/benchmark.dart';
import '../litertlm/config.dart';
import '../litertlm/message.dart';
import '../litertlm/runtime.dart';
import '../litertlm/session.dart';
import '../litertlm/tool.dart';

/// Validates the optional quality/speed trade-off before crossing the ABI.
void validateSpeculation(SpeculativeDecodingConfig? config) {
  final value = config?.lenience;
  if (value != null && !(value >= 0 && value <= 1)) {
    throw ArgumentError.value(value, 'lenience', 'must be between 0 and 1');
  }
}

/// Arguments for a single native generation round.
final class SendOptions {
  /// Creates options for one send.
  const SendOptions({
    this.extraContext,
    this.maxOutputTokens,
    this.toolChoice,
    this.responseFormat,
  });

  /// Extra template context.
  final Map<String, Object?>? extraContext;

  /// Per-send output limit.
  final int? maxOutputTokens;

  /// Tool constraint for the first round only.
  final ToolChoice? toolChoice;

  /// Constraint on the answer.
  final ResponseFormat? responseFormat;

  /// Android bridge representation.
  String toJsonString() => jsonEncode({
    'extraContext': ?extraContext,
    'maxOutputTokens': ?maxOutputTokens,
    'toolChoice': ?toolChoice?.toJson(),
    'constraintType': ?responseFormat?.type,
    'constraint': ?responseFormat?.schemaOrPattern,
  });
}

/// Internal bridge implemented by each LiteRT-LM platform runtime.
abstract interface class LiteRtLmNativeRuntime {
  /// Runtime implementation for the current platform.
  static final LiteRtLmNativeRuntime instance = platform.createRuntime();

  /// Whether benchmark collection is enabled when creating engines.
  bool get enableBenchmark;

  set enableBenchmark(bool value);

  /// Whether constrained decoding is enabled when creating conversations.
  bool get enableConversationConstrainedDecoding;

  set enableConversationConstrainedDecoding(bool value);

  /// Whether tool-call tokens are streamed when creating conversations.
  bool get enableConversationToolCallStreaming;

  set enableConversationToolCallStreaming(bool value);

  /// The channel name used for streamed tool-call tokens.
  String get conversationToolCallStreamingChannelName;

  set conversationToolCallStreamingChannelName(String value);

  /// Whether channel content is filtered from the KV cache.
  bool? get filterChannelContentFromKvCache;

  set filterChannelContentFromKvCache(bool? value);

  /// The visual token budget.
  int? get visualTokenBudget;

  set visualTokenBudget(int? value);

  /// Loads a snapshot and releases the native model file.
  Map<String, Object?> loadModelInfo(String modelPath);

  /// Runs a native benchmark.
  Future<BenchmarkInfo> benchmark(
    EngineConfig config, {
    required int prefillTokens,
    required int decodeTokens,
  });

  /// Initializes a native engine.
  Future<EngineHandle> initializeEngine(EngineConfig config);

  /// Creates a native conversation handle.
  Future<ConversationHandle> createConversation(
    EngineHandle engine,
    ConversationConfig config,
  );

  /// Creates a native session handle.
  Future<SessionHandle> createSession(
    EngineHandle engine,
    SessionConfig config,
  );

  /// Copies a conversation and its prefilled state.
  Future<ConversationHandle> cloneConversation(ConversationHandle conversation);

  /// Copies a session and its prefilled state.
  Future<SessionHandle> cloneSession(SessionHandle session);

  /// Sends a message and returns the model response.
  Future<Message> sendMessage(
    ConversationHandle conversation,
    String messageJson,
    SendOptions options,
  );

  /// Completes after the last callback. Failures complete the future with error.
  Future<void> sendMessageWithCallback(
    ConversationHandle conversation,
    String messageJson,
    SendOptions options,
    void Function(Message message) onMessage,
  );

  /// Cancels generation for a native conversation.
  void cancelConversation(ConversationHandle conversation);

  /// Runs session prefill.
  Future<void> runSessionPrefill(
    SessionHandle session,
    List<InputData> inputData,
  );

  /// Runs session decode.
  Future<String> runSessionDecode(SessionHandle session);

  /// Generates session content.
  Future<String> generateSessionContent(
    SessionHandle session,
    List<InputData> inputData,
  );

  /// Generates session content as a text stream.
  Future<void> generateSessionContentStream(
    SessionHandle session,
    List<InputData> inputData,
    void Function(String text) onText,
  );

  /// Cancels generation for a native session.
  void cancelSession(SessionHandle session);

  /// Gets the number of tokens in the conversation KV Cache.
  Future<int> getTokenCount(ConversationHandle conversation);

  /// Gets benchmark information from a native conversation.
  Future<BenchmarkInfo> getBenchmarkInfo(ConversationHandle conversation);

  /// Renders a message using the native prompt template.
  Future<String> renderMessageIntoString(
    ConversationHandle conversation,
    String messageJson,
  );

  /// Renders a native conversation preface.
  Future<String> renderPreface(ConversationHandle conversation);

  /// Deletes a native conversation handle.
  Future<void> deleteConversation(ConversationHandle conversation);

  /// Deletes a native session handle.
  Future<void> deleteSession(SessionHandle session);

  /// Deletes a native engine handle.
  Future<void> deleteEngine(EngineHandle engine);

  /// Sets the minimum native log severity.
  void setMinimumLogLevel(LogSeverity severity);
}

/// Opaque native engine handle.
abstract interface class EngineHandle {}

/// Opaque native conversation handle.
abstract interface class ConversationHandle {}

/// Opaque native session handle.
abstract interface class SessionHandle {}
