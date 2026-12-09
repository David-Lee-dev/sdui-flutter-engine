import 'dart:async';

import '../contract/global_state.dart';
import '../contract/json_value.dart';

/// The default per-key global store. Committed values are immutable JSON.
final class MemoryGlobalState implements GlobalState {
  MemoryGlobalState([Map<String, Object?> initial = const {}])
    : _values = Map.of(JsonValue.normalizeObject(initial))
        ..removeWhere((_, value) => value == null);

  final Map<String, Object?> _values;
  final _changes = StreamController<Set<String>>.broadcast();

  @override
  Object? read(String key) => _values[key];

  @override
  Iterable<String> get keys => _values.keys;

  @override
  Future<void> write(Map<String, Object?> values) async {
    final staged = JsonValue.normalizeObject(values);

    final changed = <String>{};
    for (final entry in staged.entries) {
      if (JsonValue.structurallyEqual(_values[entry.key], entry.value)) {
        continue;
      }
      changed.add(entry.key);
      if (entry.value == null) {
        _values.remove(entry.key);
      } else {
        _values[entry.key] = entry.value;
      }
    }
    if (changed.isNotEmpty) _changes.add(Set.unmodifiable(changed));
  }

  @override
  Future<void> clear() async {
    if (_values.isEmpty) return;
    final removed = Set<String>.unmodifiable(_values.keys);
    _values.clear();
    _changes.add(removed);
  }

  @override
  Stream<Set<String>> get changes => _changes.stream;
}
