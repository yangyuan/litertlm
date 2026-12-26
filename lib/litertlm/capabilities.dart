import '../native/runtime.dart';
import 'exceptions.dart';

/// Provides information about capabilities supported by a LiteRT-LM file.
class Capabilities {
  /// Loads capability information for the LiteRT-LM model at [modelPath].
  Capabilities(this.modelPath) : _info = ModelInfo(modelPath);

  /// The file path to the LiteRT-LM model.
  final String modelPath;

  ModelInfo? _info;

  /// Whether these capabilities are still loaded.
  bool get isAlive => _info != null;

  /// Whether the loaded LiteRT-LM file supports speculative decoding.
  bool hasSpeculativeDecodingSupport() {
    final info = _info;
    if (info == null) {
      throw const LiteRtLmException('Capabilities is already disposed.');
    }
    return info.hasSpeculativeDecodingSupport;
  }

  /// Releases the loaded capability snapshot.
  Future<void> dispose() async {
    _info = null;
  }
}

/// The kind of model stored in a LiteRT-LM file.
enum ModelType {
  /// The file has no recognized model metadata.
  unknown,

  /// A generative language model.
  llm,

  /// An embedding model.
  embedding,
}

/// A model input modality.
enum Modality {
  /// Text tokens.
  text,

  /// Still images.
  vision,

  /// Audio input.
  audio,

  /// Sequences of video frames.
  video,
}

/// A backend advertised by a model, not a device availability check.
enum BackendType {
  /// CPU execution.
  cpu,

  /// GPU execution.
  gpu,

  /// NPU execution.
  npu,
}

/// Sampling algorithm stored in the model.
enum SamplerType {
  /// No sampling algorithm was specified.
  unspecified,

  /// Sample among the top K tokens.
  topK,

  /// Sample from the most probable tokens up to a probability threshold.
  topP,

  /// Select the most likely token.
  greedy,
}

/// Sampler defaults from the model, including zeroes for unspecified fields.
class SamplerParameters {
  SamplerParameters._(Map<String, Object?> json)
    : type = SamplerType.values[json['type']! as int],
      topK = json['topK']! as int,
      topP = (json['topP']! as num).toDouble(),
      temperature = (json['temperature']! as num).toDouble();

  /// Sampling algorithm.
  final SamplerType type;

  /// Maximum number of candidate tokens.
  final int topK;

  /// Cumulative probability threshold.
  final double topP;

  /// Sampling temperature.
  final double temperature;
}

/// A snapshot of model metadata. No engine or live native handle is retained.
final class ModelInfo {
  /// Reads a local model file. Not supported on web.
  ModelInfo(String modelPath)
    : this._(
        modelPath,
        LiteRtLmNativeRuntime.instance.loadModelInfo(modelPath),
      );

  ModelInfo._(this.modelPath, Map<String, Object?> json)
    : modelType = ModelType.values[json['modelType']! as int],
      minRuntimeVersion = json['minRuntimeVersion'] as String?,
      maxContextTokens = json['maxContextTokens'] as int?,
      isDynamicContext = json['isDynamicContext']! as bool,
      maxVisionTokenBudget = json['maxVisionTokenBudget'] as int?,
      hasSpeculativeDecodingSupport =
          json['hasSpeculativeDecodingSupport']! as bool,
      supportsThinking = json['supportsThinking']! as bool,
      supportsFunctionCalling = json['supportsFunctionCalling']! as bool,
      defaultSamplerParams = switch (json['defaultSamplerParams']) {
        Map<String, Object?> params => SamplerParameters._(params),
        _ => null,
      },
      _backends = {
        for (final modality in Modality.values)
          if (json[modality.name] case final List<Object?> backends)
            modality: List.unmodifiable(
              backends.map((value) => BackendType.values[(value as int) - 1]),
            ),
      };

  /// Path to the inspected model.
  final String modelPath;

  /// Model family.
  final ModelType modelType;

  /// Minimum LiteRT-LM version, if the file declares one.
  final String? minRuntimeVersion;

  /// Maximum context length, if known.
  final int? maxContextTokens;

  /// Whether the model allows choosing the context length.
  final bool isDynamicContext;

  /// Maximum vision tokens, if specified.
  final int? maxVisionTokenBudget;

  /// Whether the model includes a speculative decoding drafter.
  final bool hasSpeculativeDecodingSupport;

  /// Whether the model supports thinking.
  final bool supportsThinking;

  /// Whether the model supports tool calls.
  final bool supportsFunctionCalling;

  /// Sampler metadata, absent for non-language models.
  final SamplerParameters? defaultSamplerParams;

  final Map<Modality, List<BackendType>> _backends;

  /// Inputs supported by the model, regardless of the current device.
  Set<Modality> get inputModalities => Set.unmodifiable(_backends.keys);

  /// Supported backends in model priority order for this input.
  List<BackendType> supportedBackends(Modality modality) =>
      _backends[modality] ?? const [];
}
