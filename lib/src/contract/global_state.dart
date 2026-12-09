/// A shared store of committed, immutable JSON values.
///
/// Host keys are literal strings. Writing a top-level null removes the key.
/// Writes and clears commit atomically in call order and publish the actual
/// changed keys to a broadcast stream after each real commit. Failed operations
/// leave the preceding state intact and emit no event. Successful completion
/// means reads see the committed operation.
abstract interface class GlobalState {
  /// Returns null for missing keys and a stable immutable value otherwise.
  Object? read(String key);

  /// Enumerates present keys without constructing a snapshot of their values.
  Iterable<String> get keys;

  /// Replaces or removes all supplied keys as one operation.
  Future<void> write(Map<String, Object?> values);

  /// Removes all current keys as one operation.
  Future<void> clear();

  /// Broadcasts a nonempty set of structurally changed keys after each commit.
  Stream<Set<String>> get changes;
}
