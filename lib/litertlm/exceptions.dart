/// Native LiteRT-LM operation that failed.
enum LiteRtLmOperation {
  /// Native engine initialization.
  engineInitialization(0),

  /// Native conversation creation.
  conversationCreation(1),

  /// Native session creation.
  sessionCreation(2);

  const LiteRtLmOperation(this.nativeValue);

  /// Stable value transported across the native boundary.
  final int nativeValue;
}

/// Exception thrown for LiteRT-LM runtime failures.
class LiteRtLmException implements Exception {
  /// Creates a LiteRT-LM exception.
  const LiteRtLmException(this.message);

  /// The error message.
  final String message;

  @override
  String toString() => 'LiteRtLmException: $message';
}

/// Canonical status codes shared by the C and web LiteRT-LM APIs.
enum LiteRtLmStatusCode {
  /// The operation succeeded.
  ok(0, 'OK'),

  /// The operation was cancelled.
  cancelled(1, 'CANCELLED'),

  /// An unknown error occurred.
  unknown(2, 'UNKNOWN'),

  /// An argument was invalid.
  invalidArgument(3, 'INVALID_ARGUMENT'),

  /// The operation timed out.
  deadlineExceeded(4, 'DEADLINE_EXCEEDED'),

  /// A requested resource was not found.
  notFound(5, 'NOT_FOUND'),

  /// A requested resource already exists.
  alreadyExists(6, 'ALREADY_EXISTS'),

  /// Permission was denied.
  permissionDenied(7, 'PERMISSION_DENIED'),

  /// A resource limit was reached, including context-window capacity.
  resourceExhausted(8, 'RESOURCE_EXHAUSTED'),

  /// The current state prevents this operation.
  failedPrecondition(9, 'FAILED_PRECONDITION'),

  /// The operation was aborted.
  aborted(10, 'ABORTED'),

  /// A value was outside its valid range.
  outOfRange(11, 'OUT_OF_RANGE'),

  /// The operation is not implemented.
  unimplemented(12, 'UNIMPLEMENTED'),

  /// An internal error occurred.
  internal(13, 'INTERNAL'),

  /// The requested service is unavailable.
  unavailable(14, 'UNAVAILABLE'),

  /// Data was lost or corrupted.
  dataLoss(15, 'DATA_LOSS'),

  /// Authentication is required.
  unauthenticated(16, 'UNAUTHENTICATED');

  const LiteRtLmStatusCode(this.value, this.wireName);

  /// Stable C API value.
  final int value;

  /// Name reported by the web SDK.
  final String wireName;

  /// Decodes a C API value or a web SDK name.
  static LiteRtLmStatusCode fromValue(Object value) => values.firstWhere(
    (code) => code.value == value || code.wireName == value,
    orElse: () => unknown,
  );
}

/// A failure reported by LiteRT-LM, including a failed stream.
class LiteRtLmNativeException extends LiteRtLmException {
  /// Creates an exception from an upstream diagnostic.
  const LiteRtLmNativeException(super.message, {this.statusCode});

  /// The upstream status, or null if the platform only provided a message.
  final LiteRtLmStatusCode? statusCode;

  @override
  String toString() => statusCode == null
      ? 'LiteRtLmNativeException: $message'
      : 'LiteRtLmNativeException: ${statusCode!.wireName}: $message';
}

/// A C++ exception caught by the package's guard. Dispose the affected engine.
class LiteRtLmRuntimeException extends LiteRtLmException {
  /// Native error code for allocation failure.
  static const int outOfMemoryCode = 2;

  /// Native error code for an otherwise unidentified C++ exception.
  static const int unexpectedExceptionCode = 3;

  /// Creates a native exception for [operation].
  const LiteRtLmRuntimeException(
    super.message,
    this.operation, {
    required this.code,
  });

  /// Operation that encountered the native exception.
  final LiteRtLmOperation operation;

  /// Stable native error code, including codes unknown to this package version.
  final int code;

  @override
  String toString() =>
      'LiteRtLmRuntimeException: $message (code: $code, operation: ${operation.name})';
}

/// Exception thrown when a native LiteRT-LM allocation fails.
final class LiteRtLmOutOfMemoryException extends LiteRtLmRuntimeException {
  /// Creates an out-of-memory exception for [operation].
  const LiteRtLmOutOfMemoryException(LiteRtLmOperation operation)
    : super(
        'Native memory allocation failed.',
        operation,
        code: LiteRtLmRuntimeException.outOfMemoryCode,
      );

  @override
  String toString() =>
      'LiteRtLmOutOfMemoryException: $message (${operation.name})';
}
