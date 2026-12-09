/// Exposes the transactional state capability needed by action drivers.
abstract class StateWriter {
  void commit(Map<String, Object?> changes);
}

/// Stages replacements for the roots touched by a set of non-overlapping paths.
Map<String, Object?> stageStatePathPatch(
  Map<String, Object?> values, {
  required ({bool present, Object? value}) Function(String) read,
}) {
  final staged = <String, Object?>{};
  final copies = <String, Map<String, Object?>>{};
  for (final entry in values.entries) {
    final segments = entry.key.split('.');
    final root = segments.first;
    if (segments.length == 1) {
      staged[root] = entry.value;
      continue;
    }

    var prefix = root;
    var parent = copies.putIfAbsent(prefix, () {
      final current = read(root);
      final map = current.present
          ? _copyMap(current.value, prefix)
          : <String, Object?>{};
      staged[root] = map;
      return map;
    });
    for (var index = 1; index < segments.length - 1; index++) {
      final segment = segments[index];
      prefix = '$prefix.$segment';
      final owner = parent;
      parent = copies.putIfAbsent(prefix, () {
        final map = owner.containsKey(segment)
            ? _copyMap(owner[segment], prefix)
            : <String, Object?>{};
        owner[segment] = map;
        return map;
      });
    }
    parent[segments.last] = entry.value;
  }
  return staged;
}

Map<String, Object?> _copyMap(Object? value, String path) {
  if (value is! Map<String, Object?>) {
    throw StatePathConflict(path);
  }
  return Map.of(value);
}

/// A patch tried to traverse a present value that is not a JSON map.
final class StatePathConflict implements Exception {
  const StatePathConflict(this.path);

  final String path;
}
