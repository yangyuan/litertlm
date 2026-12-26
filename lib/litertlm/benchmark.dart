import 'dart:convert';
import 'dart:math' as math;

import '../native/runtime.dart';
import 'config.dart';

/// Runs a LiteRT-LM benchmark with the given prefill and decode token counts.
Future<BenchmarkInfo> benchmark({
  required String modelPath,
  required Backend backend,
  int prefillTokens = 256,
  int decodeTokens = 256,
  String? cacheDir,
}) {
  if (prefillTokens <= 0) {
    throw ArgumentError.value(
      prefillTokens,
      'prefillTokens',
      'must be positive',
    );
  }
  if (decodeTokens <= 0) {
    throw ArgumentError.value(decodeTokens, 'decodeTokens', 'must be positive');
  }

  return LiteRtLmNativeRuntime.instance.benchmark(
    EngineConfig(
      modelPath: modelPath,
      backend: backend,
      maxNumTokens: math.max(prefillTokens, decodeTokens) + 32,
      cacheDir: cacheDir,
    ),
    prefillTokens: prefillTokens,
    decodeTokens: decodeTokens,
  );
}

/// Data class to hold benchmark information.
class BenchmarkInfo {
  /// Creates benchmark information.
  const BenchmarkInfo({
    required this.initTimeInSecond,
    required this.timeToFirstTokenInSecond,
    required this.lastPrefillTokenCount,
    required this.lastDecodeTokenCount,
    required this.lastPrefillTokensPerSecond,
    required this.lastDecodeTokensPerSecond,
    this.initToFirstTokenTimeInSecond = 0,
    this.maxNumTokens = 0,
  });

  /// Creates benchmark information from JSON-compatible values.
  factory BenchmarkInfo.fromJson(Map<String, Object?> json) {
    return BenchmarkInfo(
      initToFirstTokenTimeInSecond:
          (json['initToFirstTokenTimeInSecond'] as num?)?.toDouble() ?? 0,
      maxNumTokens: (json['maxNumTokens'] as num?)?.toInt() ?? 0,
      initTimeInSecond: (json['initTimeInSecond']! as num).toDouble(),
      timeToFirstTokenInSecond: (json['timeToFirstTokenInSecond']! as num)
          .toDouble(),
      lastPrefillTokenCount: (json['lastPrefillTokenCount']! as num).toInt(),
      lastDecodeTokenCount: (json['lastDecodeTokenCount']! as num).toInt(),
      lastPrefillTokensPerSecond: (json['lastPrefillTokensPerSecond']! as num)
          .toDouble(),
      lastDecodeTokensPerSecond: (json['lastDecodeTokensPerSecond']! as num)
          .toDouble(),
    );
  }

  /// Creates benchmark information from a JSON string.
  factory BenchmarkInfo.fromJsonString(String source) {
    return BenchmarkInfo.fromJson(jsonDecode(source) as Map<String, Object?>);
  }

  /// The time in seconds to create the engine, excluding conversations.
  final double initTimeInSecond;

  /// Cold-start time through the first decode step, or zero if not recorded.
  final double initToFirstTokenTimeInSecond;

  /// Actual context capacity used by the engine, or zero if not reported.
  final int maxNumTokens;

  /// The time in seconds to the first token.
  final double timeToFirstTokenInSecond;

  /// The number of tokens in the last prefill.
  final int lastPrefillTokenCount;

  /// The number of tokens in the last decode.
  final int lastDecodeTokenCount;

  /// The number of tokens processed per second in the last prefill.
  final double lastPrefillTokensPerSecond;

  /// The number of tokens processed per second in the last decode.
  final double lastDecodeTokensPerSecond;

  /// Converts this benchmark information to JSON-compatible values.
  Map<String, Object?> toJson() {
    return {
      'initTimeInSecond': initTimeInSecond,
      'initToFirstTokenTimeInSecond': initToFirstTokenTimeInSecond,
      'maxNumTokens': maxNumTokens,
      'timeToFirstTokenInSecond': timeToFirstTokenInSecond,
      'lastPrefillTokenCount': lastPrefillTokenCount,
      'lastDecodeTokenCount': lastDecodeTokenCount,
      'lastPrefillTokensPerSecond': lastPrefillTokensPerSecond,
      'lastDecodeTokensPerSecond': lastDecodeTokensPerSecond,
    };
  }
}
