import 'package:flutter/foundation.dart';
import 'package:sdui_engine/src/ir/expression.dart';

/// Defines one lexical layer used to resolve and observe template bindings.
///
/// Lookup methods inspect only this layer; expression evaluation follows [parent].
abstract class Environment {
  const Environment();

  Environment? get parent;

  /// Whether rebuilding this frame leaves its underlying binding owner intact.
  bool get isTransientFrame => false;

  bool has(String name);

  Object? read(String name);

  String? get globalRoot => parent?.globalRoot;

  static const absentBinding = Object();

  Object? lookup(String name, {required bool includeGlobal}) {
    if (has(name)) return read(name);
    final outer = parent;
    return outer == null
        ? absentBinding
        : outer.lookup(name, includeGlobal: includeGlobal);
  }

  Object? readBinding(String name) {
    final value = lookup(name, includeGlobal: globalRoot != null);
    return identical(value, absentBinding) ? null : value;
  }

  bool get observesPaths => parent?.observesPaths ?? false;

  Listenable? observe(DependencyPaths? paths, Set<String> roots) {
    final global = globalRoot;
    if (paths == null || (!observesPaths && global == null)) {
      return listen(roots);
    }
    final projected = observesPaths
        ? paths
        : DependencyPaths(
            paths.segments.map(
              (path) => path.first == global ? path : [path.first],
            ),
          );
    return listenPaths(projected, includeGlobal: global != null);
  }

  Listenable? listen(Set<String> keys) => listenPaths(
    DependencyPaths.fromRoots(keys),
    includeGlobal: globalRoot != null,
  );

  Listenable? listenPaths(DependencyPaths paths, {bool includeGlobal = false});
}
