import 'package:flutter/foundation.dart';
import 'package:sdui_engine/src/ir/expression.dart';

import '../_base.dart';
import '../state_writer.dart';
import 'commit_scheduler.dart';
import 'scope_store.dart';

/// Adapts a reactive [ScopeStore] into an [Environment] chain node.
///
/// Local subscriptions survive reparenting, while combined subscriptions are
/// invalidated so they cannot retain the previous outer scope.
class ScopeEnvironment extends Environment implements StateWriter {
  ScopeEnvironment(Map<String, Object?> initial, {CommitScheduler? scheduler})
    : _store = ScopeStore(initial, scheduler: scheduler);

  final ScopeStore _store;

  Environment? _parent;

  bool? pathObservation;

  @override
  bool get observesPaths => pathObservation ?? super.observesPaths;

  final Map<String, Listenable?> _listenCache = {};

  final Map<String, KeySubscription> _localSubs = {};

  @override
  Environment? get parent => _parent;

  set parent(Environment? value) {
    if (identical(_parent, value)) return;
    updateParent(value);
  }

  void updateParent(Environment? value) {
    _parent = value;
    _listenCache.clear();
  }

  Iterable<String> get declaredKeys => _store.keys;

  @override
  bool has(String name) => name != globalRoot && _store.contains(name);

  @override
  Object? read(String name) => _store.read(name);

  @override
  Listenable? listenPaths(DependencyPaths paths, {bool includeGlobal = false}) {
    if (paths.byKey.isEmpty) return null;
    return _listenCache.putIfAbsent(
      '${includeGlobal ? 1 : 0}${paths.cacheKey}',
      () => _resolveListen(paths, includeGlobal),
    );
  }

  Listenable? _resolveListen(DependencyPaths paths, bool includeGlobal) {
    final mine = <List<String>>[];
    final rest = <List<String>>[];
    for (final path in paths.segments) {
      (has(path.first) ? mine : rest).add(path);
    }
    final restListenable = rest.isEmpty
        ? null
        : parent?.listenPaths(
            DependencyPaths(rest),
            includeGlobal: includeGlobal,
          );
    if (mine.isEmpty) return restListenable;
    final ownPaths = DependencyPaths(mine);
    final localSub = _localSubs.putIfAbsent(
      ownPaths.cacheKey,
      () => _store.subscribePaths(ownPaths),
    );
    return restListenable == null
        ? localSub
        : Listenable.merge([localSub, restListenable]);
  }

  void set(String key, Object? value) => _store.commit({key: value});

  @override
  void commit(Map<String, Object?> changes) => _store.commit(changes);

  void syncState(Map<String, Object?> next) =>
      _store.commit(next, immediate: true);

  void dispose() => _store.dispose();
}
