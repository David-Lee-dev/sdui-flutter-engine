import 'expression.dart';

/// Traverses values that may contain precompiled expressions.
final class CompiledValue {
  const CompiledValue._();

  static Set<String> rootsOf(Map<String, Object?> values) =>
      expressionsIn(values).expand((expression) => expression.roots).toSet();

  static Iterable<List<String>> pathsOf(Map<String, Object?> values) =>
      expressionsIn(values).expand((expression) => expression.paths.segments);

  static Set<String> callsOf(Map<String, Object?> values) =>
      expressionsIn(values).expand((expression) => expression.calls).toSet();

  static Iterable<Expression> expressionsIn(Object? value) => switch (value) {
    Expression() => [value],
    Interpolation() => value.parts.whereType<Expression>(),
    Map<Object?, Object?>() => value.values.expand(expressionsIn),
    List<Object?>() => value.expand(expressionsIn),
    _ => const [],
  };
}
