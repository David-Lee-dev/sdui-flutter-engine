import '../../contract/external_command.dart';
import '../../contract/json_value.dart';
import '../environment/scope/scope_environment.dart';
import '../environment/state_writer.dart';
import '_base.dart';
import 'driver_error.dart';

/// Commits resolved local and global state writes.
class SetDriver extends Driver {
  const SetDriver();

  @override
  String get type => 'set';

  @override
  Future<Object?> run(DriverContext ctx) async {
    final state = ctx.state;
    final global = ctx.globalAction;
    try {
      final prefix = global == null ? null : '${global.root}.';
      if (prefix == null ||
          !ctx.params.keys.any((key) => key.startsWith(prefix))) {
        state.commit(_stageLocal(state, ctx.params));
        return null;
      }

      final localValues = <String, Object?>{};
      final globalValues = <String, Object?>{};
      for (final entry in ctx.params.entries) {
        if (entry.key.startsWith(prefix)) {
          globalValues[entry.key.substring(prefix.length)] = entry.value;
        } else {
          localValues[entry.key] = entry.value;
        }
      }
      final normalized = JsonValue.normalizeObject(localValues);
      final local = JsonValue.normalizeObject(_stageLocal(state, normalized));
      if (state is ScopeEnvironment) {
        for (final key in local.keys) {
          if (!state.has(key)) throw StateError('Undeclared state key "$key".');
        }
      }
      await global!.session.writePatch(globalValues, global.generation);
      if (local.isNotEmpty) state.commit(_stageLocal(state, normalized));
      return null;
    } on StatePathConflict catch (error) {
      throw DriverError(
        'STATE_PATH_CONFLICT',
        'Cannot patch non-map state at "${error.path}".',
      );
    } on CommandFailure catch (error) {
      throw DriverError(error.code, error.message, error.data);
    }
  }

  Map<String, Object?> _stageLocal(
    StateWriter state,
    Map<String, Object?> values,
  ) {
    if (state is! ScopeEnvironment || !state.observesPaths) return values;
    return stageStatePathPatch(
      values,
      read: (key) => (present: state.has(key), value: state.read(key)),
    );
  }
}
