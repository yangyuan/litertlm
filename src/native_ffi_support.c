#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define FFI_PLUGIN_EXPORT __declspec(dllexport)
#else
#define FFI_PLUGIN_EXPORT __attribute__((visibility("default")))
#endif

typedef void (*LiteRtLmDartStreamCallback)(const char *text, bool is_final,
                                           int status, const char *error,
                                           const char *reason, const char *stats);

typedef struct LiteRtLmStreamChunk LiteRtLmStreamChunk;
typedef int (*LiteRtLmStreamChunkGetString)(const LiteRtLmStreamChunk *chunk,
                                             const char **value);
typedef int (*LiteRtLmStreamChunkIsFinal)(const LiteRtLmStreamChunk *chunk,
                                          bool *value);
typedef int (*LiteRtLmStreamChunkGetStatus)(const LiteRtLmStreamChunk *chunk,
                                             int *value);
typedef const char *(*LiteRtLmGetLastError)(void);

typedef struct LiteRtLmStreamCallbackContext {
  LiteRtLmDartStreamCallback callback;
  LiteRtLmStreamChunkGetString get_text;
  LiteRtLmStreamChunkIsFinal is_final;
  LiteRtLmStreamChunkGetString get_error;
  LiteRtLmStreamChunkGetStatus get_status;
  LiteRtLmStreamChunkGetString get_reason;
  LiteRtLmStreamChunkGetString get_stats;
  LiteRtLmGetLastError last_error;
} LiteRtLmStreamCallbackContext;

static char *copy_string(const char *value) {
  if (value == NULL) return NULL;
  size_t size = strlen(value) + 1;
  char *copy = (char *)malloc(size);
  if (copy != NULL) memcpy(copy, value, size);
  return copy;
}

#ifdef __cplusplus
extern "C" {
#endif

FFI_PLUGIN_EXPORT void litertlm_free(void *pointer) { free(pointer); }

FFI_PLUGIN_EXPORT void *litertlm_stream_callback_context_create(
    LiteRtLmDartStreamCallback callback,
    LiteRtLmStreamChunkGetString get_text,
    LiteRtLmStreamChunkIsFinal is_final,
    LiteRtLmStreamChunkGetString get_error,
    LiteRtLmStreamChunkGetStatus get_status,
    LiteRtLmStreamChunkGetString get_reason,
    LiteRtLmStreamChunkGetString get_stats,
    LiteRtLmGetLastError last_error) {
  LiteRtLmStreamCallbackContext *context =
      (LiteRtLmStreamCallbackContext *)malloc(sizeof(*context));
  if (context == NULL) {
    return NULL;
  }
  context->callback = callback;
  context->get_text = get_text;
  context->is_final = is_final;
  context->get_error = get_error;
  context->get_status = get_status;
  context->get_reason = get_reason;
  context->get_stats = get_stats;
  context->last_error = last_error;
  return context;
}

FFI_PLUGIN_EXPORT void litertlm_stream_callback_context_delete(
    void *callback_data) {
  free(callback_data);
}

FFI_PLUGIN_EXPORT void litertlm_stream_callback_bridge(
    void *callback_data, const LiteRtLmStreamChunk *chunk) {
  LiteRtLmStreamCallbackContext *context =
      (LiteRtLmStreamCallbackContext *)callback_data;
  bool is_final = false;
  int status = 0;
  const char *text = NULL, *error = NULL, *reason = NULL, *stats = NULL;
  int result = context->is_final(chunk, &is_final);
  if (!result) result = context->get_status(chunk, &status);
  if (!result) result = context->get_error(chunk, &error);
  if (!result) result = context->get_text(chunk, &text);
  if (!result && is_final) result = context->get_reason(chunk, &reason);
  if (!result && is_final) result = context->get_stats(chunk, &stats);
  if (result) {
    status = result;
    error = context->last_error();
  }

  // A NativeCallable.listener runs after the library has released the chunk.
  char *text_copy = copy_string(text);
  char *error_copy = copy_string(error);
  char *reason_copy = copy_string(reason);
  char *stats_copy = copy_string(stats);
  if ((text && !text_copy) || (error && !error_copy) ||
      (reason && !reason_copy) || (stats && !stats_copy)) {
    status = -1;
  }
  context->callback(text_copy, is_final, status, error_copy, reason_copy,
                    stats_copy);
}

#ifdef __cplusplus
}
#endif