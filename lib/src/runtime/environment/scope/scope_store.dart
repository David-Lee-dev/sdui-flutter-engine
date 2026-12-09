import 'package:flutter/foundation.dart';
import 'package:sdui_engine/src/contract/json_value.dart';
import 'package:sdui_engine/src/ir/expression.dart';

import '../../log/engine_log.dart';
import 'commit_scheduler.dart';

/// Stores scope state as atomic commits with key-selective notifications.
///
/// The seed fixes the valid key set, preventing misspelled writes from silently
/// extending the scope schema.
final class ScopeStore {
  ScopeStore(Map<String, Object?> initial, {CommitScheduler? scheduler})
    : _values = Map.of(JsonValue.normalizeObject(initial)),
      _scheduler = scheduler ?? const ImmediateCommitScheduler();

  final Map<String, Object?> _values;
  final CommitScheduler _scheduler;
  final Map<String, Set<KeySubscription>> _subscriptionsByKey = {};
  int _nextSubscription = 0;
  bool _disposed = false;

  late final Set<String> keys = Set.unmodifiable(_values.keys);

  bool contains(String key) => _values.containsKey(key);
  Object? read(String key) => _values[key];

  KeySubscription subscribe(Set<String> keys) =>
      subscribePaths(DependencyPaths.fromRoots(keys));

  KeySubscription subscribePaths(DependencyPaths paths) =>
      KeySubscription._(this, paths, _nextSubscription++);

  void _activate(KeySubscription subscription) {
    for (final key in subscription.keys) {
      (_subscriptionsByKey[key] ??= {}).add(subscription);
    }
  }

  void _deactivate(KeySubscription subscription) {
    for (final key in subscription.keys) {
      final bucket = _subscriptionsByKey[key];
      bucket?.remove(subscription);
      if (bucket?.isEmpty ?? false) _subscriptionsByKey.remove(key);
    }
  }

  /// Applies [changes] atomically and notifies each affected subscription once.
  ///
  /// Validation precedes publication, so a [StateError] or [ArgumentError] leaves
  /// the previous values intact. Equal values and post-disposal commits are ignored.
  void commit(Map<String, Object?> changes, {bool immediate = false}) {
    if (_disposed || changes.isEmpty) return;
    final applied = <String, Object?>{};
    final changed = <String>{};
    for (final entry in changes.entries) {
      final key = entry.key;
      if (!_values.containsKey(key)) {
        EngineLog.state.undeclared(key);
        throw StateError('Undeclared state key "$key".');
      }
      final next = JsonValue.isScalar(entry.value)
          ? entry.value
          : JsonValue.normalize(entry.value);
      final previous = _values[key];
      if (identical(previous, next)) continue;
      final depth = (_subscriptionsByKey[key] ?? const <KeySubscription>{})
          .expand((sub) => sub.paths.segments)
          .where((path) => path.first == key)
          .fold(1, (max, path) => path.length > max ? path.length : max);
      final changes = diffPaths(
        previous,
        next,
        DependencyPaths.encodeSegment(key),
        depth > 9 ? 8 : depth - 1,
      );
      if (changes.isEmpty) continue;
      changed.addAll(changes);
      applied[key] = next;
    }
    if (applied.isEmpty) return;
    _values.addAll(applied);
    EngineLog.state.commit(applied);
    if (immediate) {
      _deliver(changed);
    } else {
      _scheduler.schedule(changed, _deliver);
    }
  }

  static List<String> diffPaths(
    Object? previous,
    Object? next,
    String path,
    int remaining,
  ) {
    if (identical(previous, next)) return const [];
    if (remaining == 0 ||
        previous is! Map<String, Object?> ||
        next is! Map<String, Object?>) {
      return JsonValue.structurallyEqual(previous, next) ? const [] : [path];
    }

    final changes = <String>[];
    var changedSiblings = 0;
    for (final key in {...previous.keys, ...next.keys}) {
      final member = path + DependencyPaths.encodeSegment(key);
      final nested = !previous.containsKey(key) || !next.containsKey(key)
          ? [member]
          : diffPaths(previous[key], next[key], member, remaining - 1);
      if (nested.isEmpty) continue;
      if (++changedSiblings > 32) return [path];
      changes.addAll(nested);
    }
    return changes;
  }

  void _deliver(Set<String> changes) {
    if (_disposed) return;
    final matches = <KeySubscription>{};
    for (final change in changes) {
      final key = DependencyPaths.firstSegment(change);
      final bucket = _subscriptionsByKey[key];
      if (bucket == null) continue;
      for (final sub in bucket) {
        if (sub.paths.byKey.keys.any(
          (path) => DependencyPaths.overlap(path, change),
        )) {
          matches.add(sub);
        }
      }
    }
    final affected = matches.toList()
      ..sort((a, b) => a._order.compareTo(b._order));
    for (final sub in affected) {
      if (_disposed) return;
      sub._deliver();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _scheduler.dispose();
    final active = {for (final bucket in _subscriptionsByKey.values) ...bucket};
    for (final sub in active) {
      sub.dispose();
    }
  }
}

/// Notifies listeners when a commit intersects its dependency keys.
final class KeySubscription extends ChangeNotifier {
  KeySubscription._(this._store, this.paths, this._order);

  final ScopeStore _store;
  final DependencyPaths paths;
  late final Set<String> keys = Set.unmodifiable(paths.roots);
  final int _order;
  int _deliveryDepth = 0;
  bool _disposed = false;

  @override
  void addListener(VoidCallback listener) {
    if (_store._disposed || _disposed) {
      throw StateError('Cannot subscribe to a disposed scope store.');
    }
    final wasActive = hasListeners;
    super.addListener(listener);
    if (!wasActive) _store._activate(this);
  }

  @override
  void removeListener(VoidCallback listener) {
    final wasActive = hasListeners;
    super.removeListener(listener);
    if (wasActive && !hasListeners) _store._deactivate(this);
  }

  void _deliver() {
    if (_disposed || !hasListeners) return;
    _deliveryDepth++;
    try {
      notifyListeners();
    } finally {
      _deliveryDepth--;
      if (_disposed && _deliveryDepth == 0) super.dispose();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _store._deactivate(this);
    if (_deliveryDepth == 0) super.dispose();
  }
}
