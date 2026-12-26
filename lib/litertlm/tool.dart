import 'dart:async';
import 'dart:convert';

import 'exceptions.dart';

/// Per-message tool selection for constrained decoding.
final class ToolChoice {
  /// Let the model decide whether to call tools.
  const ToolChoice.auto() : _choice = 'auto';

  /// Do not call tools.
  const ToolChoice.none() : _choice = 'none';

  /// Require at least one tool call.
  const ToolChoice.required() : _choice = 'required';

  /// Require a call to the named function.
  ToolChoice.forcedFunction(String name) : _choice = _function(name);

  /// Limit selection to these functions and optionally require a call.
  ToolChoice.allowedTools(List<String> names, {bool required = false})
    : _choice = {
        'type': 'allowed_tools',
        'allowed_tools': {
          'mode': required ? 'required' : 'auto',
          'tools': names.map(_function).toList(growable: false),
        },
      } {
    if (names.isEmpty) throw ArgumentError.value(names, 'names');
  }

  final Object _choice;

  static Map<String, Object> _function(String name) {
    if (name.trim().isEmpty) throw ArgumentError.value(name, 'name');
    return {
      'type': 'function',
      'function': {'name': name},
    };
  }

  /// The OpenAI tool-choice value understood by LiteRT-LM.
  Object toJson() => _choice;
}

/// A tool that can be used by the LiteRT-LM model.
abstract interface class Tool {
  /// Gets the tool description in function schema format.
  Map<String, Object?> getToolDescription();

  /// Executes the tool with the given arguments.
  FutureOr<Object?> execute(Map<String, Object?> arguments);
}

/// Manages tools and provides methods to execute tools and get their specifications.
class ToolManager {
  /// Creates a tool manager with the given tools.
  ToolManager({List<Tool> tools = const []}) : _tools = {} {
    for (final tool in tools) {
      final description = tool.getToolDescription();
      final function = description['function'];
      if (function is! Map || function['name'] is! String) {
        throw const LiteRtLmException(
          'Tool description must contain ["function"]["name"].',
        );
      }
      _tools[function['name'] as String] = tool;
    }
  }

  final Map<String, Tool> _tools;

  /// Whether the conversation has any tool declarations.
  bool get hasTools => _tools.isNotEmpty;

  /// The tools description for all tools.
  String get toolsJsonDescription => jsonEncode(
    _tools.values
        .map((tool) => tool.getToolDescription())
        .toList(growable: false),
  );

  /// Executes a tool function by its name with the given arguments.
  Future<Object?> execute({
    required String name,
    required Map<String, Object?> arguments,
  }) async {
    final tool = _tools[name];
    if (tool == null) {
      throw LiteRtLmException('Tool "$name" was not found.');
    }
    final result = await tool.execute(arguments);
    return _normalizeJsonValue(result);
  }

  Object? _normalizeJsonValue(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key.toString(): _normalizeJsonValue(entry.value),
      };
    }
    if (value is Iterable) {
      return value.map(_normalizeJsonValue).toList(growable: false);
    }
    return value.toString();
  }
}
