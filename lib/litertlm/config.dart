import 'dart:convert';

import 'message.dart';
import 'tool.dart';

/// Backend for the LiteRT-LM engine.
sealed class Backend {
  /// All backend values without additional configuration.
  static const values = [Backend.cpu(), Backend.gpu(), Backend.npu()];

  /// CPU LiteRT backend.
  const factory Backend.cpu({int? threadCount}) = CpuBackend;

  /// GPU LiteRT backend.
  const factory Backend.gpu() = GpuBackend;

  /// NPU LiteRT backend.
  const factory Backend.npu({String? nativeLibraryDir}) = NpuBackend;

  const Backend._(this.name);

  /// The backend name used by the native runtime.
  final String name;
}

/// CPU LiteRT backend.
class CpuBackend extends Backend {
  /// Creates a CPU backend configuration.
  const CpuBackend({this.threadCount}) : super._('cpu');

  /// The number of threads to use for the CPU backend.
  final int? threadCount;
}

/// GPU LiteRT backend.
class GpuBackend extends Backend {
  /// Creates a GPU backend configuration.
  const GpuBackend() : super._('gpu');
}

/// NPU LiteRT backend.
class NpuBackend extends Backend {
  /// Creates an NPU backend configuration.
  const NpuBackend({this.nativeLibraryDir}) : super._('npu');

  /// Directory containing native NPU libraries.
  final String? nativeLibraryDir;
}

/// Configuration for the LiteRT-LM engine.
class EngineConfig {
  /// Creates an engine configuration.
  const EngineConfig({
    required this.modelPath,
    this.backend,
    this.visionBackend,
    this.audioBackend,
    this.maxNumTokens,
    this.maxNumImages,
    this.cacheDir,
    this.loraRank,
    this.audioLoraRank,
    this.speculativeDecodingConfig,
    this.enableModelCache = false,
  });

  /// A local file path on native platforms, or a model URL on web.
  final String modelPath;

  /// The main backend. Null uses the runtime default (CPU, or GPU on web).
  final Backend? backend;

  /// The backend to use for the vision executor.
  final Backend? visionBackend;

  /// The backend to use for the audio executor.
  final Backend? audioBackend;

  /// The maximum number of the sum of input and output tokens.
  final int? maxNumTokens;

  /// The maximum number of images the model can handle.
  final int? maxNumImages;

  /// The directory for placing cache files.
  final String? cacheDir;

  /// The supported rank for LoRA weights.
  final int? loraRank;

  /// The supported rank for Audio LoRA weights.
  final int? audioLoraRank;

  /// Default speculative decoding settings for conversations and sessions.
  final SpeculativeDecodingConfig? speculativeDecodingConfig;

  /// Opt in to the web SDK's model download cache on supported browsers.
  /// This is distinct from the native compiled-model [cacheDir].
  final bool enableModelCache;
}

/// How to use a model's speculative decoding drafter.
enum SpeculativeDecodingMode {
  /// Do not speculate.
  off,

  /// Speculate at each decode step.
  on,

  /// Prefer speculation when it is measured to be faster.
  adaptive,
}

/// Speculative decoding overrides. Unset fields inherit from the engine.
class SpeculativeDecodingConfig {
  /// Creates speculative decoding options.
  const SpeculativeDecodingConfig({this.mode, this.lenience});

  /// The engine defaults to [SpeculativeDecodingMode.off].
  final SpeculativeDecodingMode? mode;

  /// A value from 0 to 1. Any value above zero trades quality for speed.
  /// The default is zero (exact). Not all backends support lenience.
  final double? lenience;

  /// Converts the options to the numeric values shared by the native SDKs.
  Map<String, Object?> toJson() => {
    'mode': ?mode?.index,
    'lenience': ?lenience,
  };
}

/// Constrains the format of a native model response.
class ResponseFormat {
  /// Restricts the response to the given JSON schema.
  ResponseFormat.json(Map<String, Object?> schema)
    : type = 2,
      schemaOrPattern = jsonEncode(schema);

  /// Restricts the response to a regular expression.
  const ResponseFormat.regex(this.schemaOrPattern) : type = 1;

  /// The constraint type shared by the C and Android SDKs.
  final int type;

  /// The JSON schema or regular expression.
  final String schemaOrPattern;
}

/// Definition of a channel for model responses.
class Channel {
  /// Creates a channel definition.
  const Channel({
    required this.channelName,
    required this.start,
    required this.end,
  });

  /// The channel name used as the key in [Message.channels].
  final String channelName;

  /// A string that marks the start of the channel.
  final String start;

  /// A string that marks the end of the channel.
  final String end;

  /// Converts this channel to JSON-compatible values.
  Map<String, Object?> toJson() {
    return {'channel_name': channelName, 'start': start, 'end': end};
  }
}

/// Generation settings shared by conversations and raw sessions.
sealed class GenerationConfig {
  const GenerationConfig({
    this.samplerConfig,
    this.loraConfig,
    this.maxOutputTokens,
    this.speculativeDecodingConfig,
  });

  /// Configuration for the sampling process.
  final SamplerConfig? samplerConfig;

  /// Configuration for LoRA weights.
  final LoraConfig? loraConfig;

  /// Maximum output tokens per decode, including reasoning tokens.
  final int? maxOutputTokens;

  /// Overrides individual fields of the engine's speculative decoding config.
  final SpeculativeDecodingConfig? speculativeDecodingConfig;

  /// Converts these settings to JSON-compatible values.
  Map<String, Object?> toJson() => {
    'samplerConfig': ?samplerConfig?.toJson(),
    'loraConfig': ?loraConfig?.toJson(),
    'maxOutputTokens': ?maxOutputTokens,
    'speculativeDecodingConfig': ?speculativeDecodingConfig?.toJson(),
  };
}

/// Configuration for a LiteRT-LM conversation.
class ConversationConfig extends GenerationConfig {
  /// Creates a conversation configuration.
  const ConversationConfig({
    this.systemMessage,
    this.initialMessages = const [],
    this.tools = const [],
    this.extraContext = const {},
    super.samplerConfig,
    super.loraConfig,
    super.maxOutputTokens,
    super.speculativeDecodingConfig,
    this.chatTemplate,
    this.enableResponseFormat = false,
    this.automaticToolCalling = true,
    this.channels,
  });

  /// The system message for the conversation.
  final Message? systemMessage;

  /// The initial messages for the conversation.
  final List<Message> initialMessages;

  /// A list of tool objects to be used in the conversation.
  final List<Tool> tools;

  /// Optional context passed to prompt template rendering.
  final Map<String, Object?> extraContext;

  /// Optional Jinja chat template overriding the model's template.
  final String? chatTemplate;

  /// Enables per-message [ResponseFormat] constraints on native platforms.
  final bool enableResponseFormat;

  /// Whether tools will be called automatically.
  final bool automaticToolCalling;

  /// Channel definitions for model output, or `null` to use model defaults.
  final List<Channel>? channels;

  /// Converts this configuration to JSON-compatible values.
  @override
  Map<String, Object?> toJson() {
    return {
      ...super.toJson(),
      if (systemMessage case final systemMessage?)
        'systemMessage': systemMessage.toJson(),
      if (initialMessages.isNotEmpty)
        'initialMessages': initialMessages
            .map((message) => message.toJson())
            .toList(),
      if (tools.isNotEmpty)
        'tools': tools.map((tool) => tool.getToolDescription()).toList(),
      if (extraContext.isNotEmpty) 'extraContext': extraContext,
      'chatTemplate': ?chatTemplate,
      'enableResponseFormat': enableResponseFormat,
      'automaticToolCalling': automaticToolCalling,
      if (channels case final channels?)
        'channels': channels.map((channel) => channel.toJson()).toList(),
    };
  }
}

/// Configuration for a LiteRT-LM session.
class SessionConfig extends GenerationConfig {
  /// Creates a session configuration.
  const SessionConfig({
    super.samplerConfig,
    super.loraConfig,
    super.maxOutputTokens,
    super.speculativeDecodingConfig,
    this.applyPromptTemplateInSession,
  });

  /// Whether to apply prompt template for this session.
  final bool? applyPromptTemplateInSession;

  /// Converts this configuration to JSON-compatible values.
  @override
  Map<String, Object?> toJson() {
    return {
      ...super.toJson(),
      'applyPromptTemplateInSession': ?applyPromptTemplateInSession,
    };
  }
}

/// Configuration for LoRA weights.
class LoraConfig {
  /// Creates a LoRA configuration.
  const LoraConfig({this.loraPath, this.audioLoraPath});

  /// Optional file path to the LoRA weights file.
  final String? loraPath;

  /// Optional file path to the Audio LoRA weights file.
  final String? audioLoraPath;

  /// Converts this configuration to JSON-compatible values.
  Map<String, Object?> toJson() {
    return {'loraPath': ?loraPath, 'audioLoraPath': ?audioLoraPath};
  }
}

/// Configuration for the sampling process.
class SamplerConfig {
  /// Creates a sampler configuration.
  const SamplerConfig({
    required this.topK,
    required this.topP,
    required this.temperature,
    this.seed = 0,
  });

  /// The number of top logits used during sampling.
  final int topK;

  /// The cumulative probability threshold for nucleus sampling.
  final double topP;

  /// The temperature to use for sampling.
  final double temperature;

  /// The seed to use for randomization.
  final int seed;

  /// Converts this configuration to JSON-compatible values.
  Map<String, Object?> toJson() {
    return {
      'topK': topK,
      'topP': topP,
      'temperature': temperature,
      'seed': seed,
    };
  }
}
