import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../compile/schema/builtin_language.dart';
import '../../contract/external_command.dart';
import '../../contract/global_state.dart';
import '../../contract/json_value.dart';
import '../../impl/memory_global_state.dart';
import '../../ir/expression.dart';
import '../log/engine_log.dart';
import '_base.dart';
import 'scope/commit_scheduler.dart';
import 'scope/scope_store.dart';
import 'state_writer.dart';

/// Owns the installed source and serializes all writes to it.
final class GlobalStateSession implements GlobalState {
  GlobalStateSession._(this._backend) {
    _source = _backend.changes.listen(
      _onSourceChange,
      onError: (Object error) {
        EngineLog.warn('Global state change stream failed.', tag: 'global');
      },
      onDone: () {
        EngineLog.warn('Global state change stream closed.', tag: 'global');
      },
    );
  }

  static GlobalStateSession? _current;

  static GlobalStateSession get current =>
      _current ??= GlobalStateSession._(MemoryGlobalState());

  static void validate(GlobalState? state, String root) {
    if (!BuiltinLanguage.stateIdentifier.hasMatch(root) ||
        Expression.keywords.contains(root) ||
        const {'event', 'data', 'error'}.contains(root)) {
      throw ArgumentError.value(
        root,
        'globalStateRoot',
        'invalid global binding',
      );
    }
    if (state != null && !state.changes.isBroadcast) {
      throw ArgumentError('globalState.changes must be a broadcast stream.');
    }
  }

  static void install(GlobalState source) {
    reset();
    _current = GlobalStateSession._(source);
  }

  static void reset() {
    final session = _current;
    _current = null;
    session?._dispose();
  }

  final GlobalState _backend;
  late _GlobalView _view = _GlobalView(this);
  final _cache = <String, ({Object raw, Object? value})>{};
  final _delivered = <String, ({bool present, Object? value})>{};
  final _keyed = <String, Set<_GlobalSubscription>>{};
  final _whole = <_GlobalSubscription>{};
  final _scheduler = FlutterCommitScheduler();
  final _changes = StreamController<Set<String>>.broadcast();
  late final StreamSubscription<Set<String>> _source;
  Future<void> _tail = Future<void>.value();
  bool _disposed = false;
  int _generation = 0;
  int _pendingClears = 0;
  bool _clearFailed = false;

  @override
  Object? read(String key) => _readEntry(key).value;

  ({bool present, Object? value}) _readEntry(String key) {
    final raw = _disposed ? null : _backend.read(key);
    if (raw == null) {
      _cache.remove(key);
      return (present: false, value: null);
    }
    final cached = _cache[key];
    if (cached != null && identical(cached.raw, raw)) {
      return (present: true, value: cached.value);
    }
    Object? normalized;
    try {
      normalized = JsonValue.normalize(raw);
    } on ArgumentError {
      EngineLog.warn(
        'Invalid global state JSON for key "$key".',
        tag: 'global',
      );
    }
    _cache[key] = (raw: raw, value: normalized);
    return (present: true, value: normalized);
  }

  @override
  Iterable<String> get keys => _disposed ? const [] : _backend.keys;

  @override
  Stream<Set<String>> get changes => _changes.stream;

  @override
  Future<void> write(Map<String, Object?> values) async {
    final generation = _generation;
    _checkWrite(generation);
    final staged = JsonValue.normalizeObject(values);
    await _enqueue(() {
      _checkWrite(generation);
      return _backend.write(staged);
    });
  }

  Future<void> writePatch(Map<String, Object?> paths, int generation) async {
    _checkWrite(generation);
    final values = JsonValue.normalizeObject(paths);
    await _enqueue(() {
      _checkWrite(generation);
      final patch = stageStatePathPatch(values, read: _readEntry);
      return _backend.write(JsonValue.normalizeObject(patch));
    });
  }

  @override
  Future<void> clear() {
    _generation++;
    _pendingClears++;
    return _enqueue(() async {
      try {
        await _backend.clear();
        _clearFailed = false;
      } catch (_) {
        _clearFailed = true;
        rethrow;
      } finally {
        _pendingClears--;
      }
    });
  }

  void _checkWrite(int generation) {
    if (_disposed) throw StateError('Global state handle is no longer active.');
    if (generation != _generation || _pendingClears != 0 || _clearFailed) {
      throw const CommandFailure(
        'GLOBAL_STATE_CLEARED',
        message: 'Global state is unavailable for this account generation.',
      );
    }
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final pending = _tail.then((_) async {
      if (_disposed) {
        throw StateError('Global state handle is no longer active.');
      }
      await operation();
    });
    _tail = pending.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return pending;
  }

  Listenable subscribe(Iterable<List<String>> paths) {
    if (paths.any((path) => path.isEmpty)) {
      return _GlobalSubscription(this, null);
    }
    return _GlobalSubscription(this, DependencyPaths(paths));
  }

  void _activate(_GlobalSubscription subscription) {
    final paths = subscription.paths;
    if (paths == null) {
      _whole.add(subscription);
      return;
    }
    for (final key in paths.roots.toSet()) {
      final bucket = _keyed.putIfAbsent(key, () {
        _delivered[key] = _readEntry(key);
        return {};
      });
      bucket.add(subscription);
    }
  }

  void _deactivate(_GlobalSubscription subscription) {
    final paths = subscription.paths;
    if (paths == null) {
      _whole.remove(subscription);
      return;
    }
    for (final key in paths.roots.toSet()) {
      final bucket = _keyed[key];
      bucket?.remove(subscription);
      if (bucket?.isEmpty ?? false) {
        _keyed.remove(key);
        _delivered.remove(key);
      }
    }
  }

  void _onSourceChange(Set<String> keys) {
    if (_disposed || keys.isEmpty) return;
    _view = _GlobalView(this);
    final changes = <String>{if (_whole.isNotEmpty) ''};
    for (final key in keys) {
      final previous = _delivered[key];
      if (previous == null && !_cache.containsKey(key)) continue;
      final next = _readEntry(key);
      if (previous == null) continue;
      _delivered[key] = next;
      final encoded = DependencyPaths.encodeSegment(key);
      if (previous.present != next.present) {
        changes.add(encoded);
        continue;
      }
      if (identical(previous.value, next.value)) continue;
      final depth = _keyed[key]!
          .expand((sub) => sub.paths!.segments)
          .where((path) => path.first == key)
          .fold(1, (max, path) => path.length > max ? path.length : max);
      changes.addAll(
        ScopeStore.diffPaths(
          previous.value,
          next.value,
          encoded,
          depth > 9 ? 8 : depth - 1,
        ),
      );
    }
    if (changes.isNotEmpty) _scheduler.schedule(changes, _deliver);
    if (!_disposed) _changes.add(Set.unmodifiable(keys));
  }

  void _deliver(Set<String> changes) {
    if (_disposed) return;
    final affected = <_GlobalSubscription>{};
    for (final change in changes) {
      if (change.isEmpty) {
        affected.addAll(_whole);
        continue;
      }
      final bucket = _keyed[DependencyPaths.firstSegment(change)];
      if (bucket == null) continue;
      for (final sub in bucket) {
        if (sub.paths!.byKey.keys.any(
          (path) => DependencyPaths.overlap(path, change),
        )) {
          affected.add(sub);
        }
      }
    }
    for (final sub in affected) {
      if (_disposed) return;
      sub.deliver();
    }
  }

  void _dispose() {
    _disposed = true;
    _scheduler.dispose();
    _cache.clear();
    _delivered.clear();
    _keyed.clear();
    _whole.clear();
    unawaited(_source.cancel());
    unawaited(_changes.close());
  }
}

typedef GlobalAction = ({
  GlobalStateSession session,
  String root,
  int generation,
});

/// Introduces the global binding at a compile boundary and retains the rest of
/// the inherited lexical environment.
final class GlobalEnvironment extends Environment {
  GlobalEnvironment(this.globalRoot, {required this.parent})
    : session = globalRoot == null ? null : GlobalStateSession.current;

  static GlobalAction? actionFor(Environment from) {
    for (Environment? env = from; env != null; env = env.parent) {
      if (env case GlobalEnvironment(:final session?, :final globalRoot?)) {
        return (
          session: session,
          root: globalRoot,
          generation: session._generation,
        );
      }
      if (env is GlobalEnvironment) return null;
    }
    return null;
  }

  @override
  final String? globalRoot;
  @override
  Environment? parent;
  final GlobalStateSession? session;

  @override
  bool has(String name) => name == globalRoot;

  @override
  Object? read(String name) => has(name) ? session?._view : null;

  @override
  Object? lookup(String name, {required bool includeGlobal}) {
    if (includeGlobal && has(name)) return read(name);
    final outer = parent;
    return outer == null
        ? Environment.absentBinding
        : outer.lookup(name, includeGlobal: includeGlobal);
  }

  @override
  Listenable? listenPaths(DependencyPaths paths, {bool includeGlobal = false}) {
    if (!includeGlobal || session == null || !paths.roots.any(has)) {
      return parent?.listenPaths(paths, includeGlobal: includeGlobal);
    }
    final local = session!.subscribe(
      paths.segments
          .where((path) => has(path.first))
          .map((path) => path.sublist(1)),
    );
    final rest = parent?.listenPaths(
      DependencyPaths(paths.segments.where((path) => !has(path.first))),
      includeGlobal: includeGlobal,
    );
    return rest == null ? local : Listenable.merge([local, rest]);
  }
}

final class _GlobalSubscription extends ChangeNotifier {
  _GlobalSubscription(this.session, this.paths);

  final GlobalStateSession session;
  final DependencyPaths? paths;

  @override
  void addListener(VoidCallback listener) {
    final wasActive = hasListeners;
    super.addListener(listener);
    if (!wasActive && !session._disposed) session._activate(this);
  }

  @override
  void removeListener(VoidCallback listener) {
    final wasActive = hasListeners;
    super.removeListener(listener);
    if (wasActive && !hasListeners) session._deactivate(this);
  }

  void deliver() {
    if (hasListeners) notifyListeners();
  }
}

final class _GlobalView extends MapBase<String, Object?> {
  _GlobalView(this.session);

  final GlobalStateSession session;

  @override
  Iterable<String> get keys => session.keys;

  @override
  Object? operator [](Object? key) => key is String ? session.read(key) : null;

  @override
  bool containsKey(Object? key) =>
      key is String && !session._disposed && session._backend.read(key) != null;

  @override
  void operator []=(String key, Object? value) =>
      throw UnsupportedError('Global state views are read-only.');

  @override
  Object? remove(Object? key) =>
      throw UnsupportedError('Global state views are read-only.');

  @override
  void clear() => throw UnsupportedError('Global state views are read-only.');
}

/// Replaces every live global view embedded in command parameters.
Map<String, Object?> materializeGlobalParameters(Map<String, Object?> values) {
  Object? materialize(Object? value) {
    if (value is _GlobalView) return JsonValue.normalizeObject(value);
    if (value is Map<Object?, Object?>) {
      Map<Object?, Object?>? snapshot;
      for (final entry in value.entries) {
        final key = materialize(entry.key);
        final next = materialize(entry.value);
        if (!identical(key, entry.key) || !identical(next, entry.value)) {
          snapshot ??= Map.of(value);
          if (!identical(key, entry.key)) snapshot.remove(entry.key);
          snapshot[key] = next;
        }
      }
      return snapshot ?? value;
    }
    if (value is List<Object?>) {
      List<Object?>? snapshot;
      for (var i = 0; i < value.length; i++) {
        final next = materialize(value[i]);
        if (!identical(next, value[i])) (snapshot ??= List.of(value))[i] = next;
      }
      return snapshot ?? value;
    }
    return value;
  }

  return {
    for (final entry in values.entries) entry.key: materialize(entry.value),
  };
}
