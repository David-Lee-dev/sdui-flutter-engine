import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:sdui_engine/src/contract/error_observer.dart';
import 'package:sdui_engine/src/ir/model/action/command.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import '../../environment/_base.dart';
import '../../environment/global_environment.dart';
import '../../environment/map_environment.dart';
import '../../environment/scope/scope_environment.dart';
import '../../interpreter/expression_evaluator.dart';
import '../../driver/_base.dart';
import '../../driver/driver_error.dart';
import '../../driver/driver_registry.dart';
import '../../engine_errors.dart';
import '../../engine_host.dart';
import '../../log/engine_log.dart';
import '../../telemetry/command_observer.dart';
import '../../telemetry/telemetry.dart';
import '../../widget/contract/action_sink.dart';

/// Runs a scope’s compiled actions against its state and host capabilities.
///
/// Batches run sequentially while commands within a batch run concurrently.
/// Separate invocations may overlap; actions marked for deduplication suppress
/// only another invocation of the same name until its foreground flow ends.
/// Background commands deliberately do not extend that interval because their
/// futures may represent long-lived services rather than actionable work.
final class ActionHost implements ActionSink {
  ActionHost({required this.actions, required this.env, this.parent});

  Map<String, Action> actions;

  final ScopeEnvironment env;

  ActionHost? parent;

  EngineHost? host;

  String? get screenId => _observer.screenId;

  String? get screenViewId => _observer.screenViewId;

  /// Establishes the host's context wiring in one call — parent chain, mount
  /// capabilities, and telemetry attribution.
  ///
  /// The owning scope calls this from `didChangeDependencies` (and again on
  /// dependency changes); one method instead of five field writes makes the
  /// set-before-first-use ordering explicit rather than incidental.
  void wire({
    required ActionHost? parent,
    required EngineHost? host,
    required String? screenId,
    required String? screenViewId,
  }) {
    this.parent = parent;
    this.host = host;
    _observer
      ..screenId = screenId
      ..screenViewId = screenViewId;
  }

  /// Telemetry is the observer's job — the executor only marks start/end.
  final CommandObserver _observer = CommandObserver(
    screenId: null,
    screenViewId: null,
  );

  final Set<String> _inflight = {};

  // Drivers register resources whose lifetime belongs to this mounted scope.
  final List<void Function()> _disposalCallbacks = [];

  bool _disposed = false;

  void Function() _registerDisposal(void Function() cleanup) {
    // Late registration must not resurrect a resource after owner disposal.
    if (_disposed) {
      cleanup();
      return () {};
    }
    _disposalCallbacks.add(cleanup);
    return () => _disposalCallbacks.remove(cleanup);
  }

  @override
  /// Starts [name] without waiting for its foreground flow to complete.
  ///
  /// Unknown names are offered to [parent]. When [event] is provided, commands
  /// can resolve it from the temporary `event` environment entry.
  void handle(String name, {Object? event, ActionInvocation? invocation}) {
    if (_disposed) return;
    final current =
        invocation ??
        ActionInvocation(
          invocationId: Telemetry.newId(),
          origin: ActionOrigin.background,
        );
    final action = actions[name];
    if (action == null) {
      parent?.handle(name, event: event, invocation: current);
      return;
    }
    final readEnv = event == null ? env : _shadow(env, {'event': event});
    final globalAction = GlobalEnvironment.actionFor(env);
    if (action.dedupe) {
      if (_inflight.contains(name)) {
        EngineLog.action.deduped(name);
        return;
      }
      _inflight.add(name);
      unawaited(
        _runLogged(
          name,
          () => _runFlow(
            action.steps,
            readEnv,
            <Future<void>>[],
            current,
            globalAction: globalAction,
            event: event,
          ),
        ).whenComplete(() => _inflight.remove(name)),
      );
    } else {
      unawaited(
        _runLogged(
          name,
          () => _runFlow(
            action.steps,
            readEnv,
            <Future<void>>[],
            current,
            globalAction: globalAction,
            event: event,
          ),
        ),
      );
    }
  }

  @override
  /// Runs [name] until its foreground flow completes.
  ///
  /// This entry point omits deduplication so widgets that already serialize
  /// calls, such as refresh controls, can await their own invocation.
  Future<void> handleAwaitable(
    String name, {
    Object? event,
    ActionInvocation? invocation,
  }) async {
    if (_disposed) return;
    final current =
        invocation ??
        ActionInvocation(
          invocationId: Telemetry.newId(),
          origin: ActionOrigin.background,
        );
    final action = actions[name];
    if (action == null) {
      if (parent != null) {
        await parent!.handleAwaitable(name, event: event, invocation: current);
      }
      return;
    }
    final readEnv = event == null ? env : _shadow(env, {'event': event});
    final globalAction = GlobalEnvironment.actionFor(env);
    await _runLogged(
      name,
      () => _runFlow(
        action.steps,
        readEnv,
        <Future<void>>[],
        current,
        globalAction: globalAction,
        event: event,
      ),
    );
  }

  Future<void> _runLogged(String name, Future<void> Function() run) async {
    if (!kDebugMode) {
      await run();
      return;
    }
    final sw = Stopwatch()..start();
    EngineLog.action.start(name);
    try {
      await run();
    } finally {
      EngineLog.action.done(name, sw.elapsed);
    }
  }

  Future<void> _runFlow(
    Flow flow,
    Environment readEnv,
    List<Future<void>> background,
    ActionInvocation invocation, {
    String? branchOrigin,
    required Object? event,
    required GlobalAction? globalAction,
  }) async {
    for (final batch in flow) {
      // A completed driver cannot be cancelled, but its continuations can.
      if (_disposed) return;
      await Future.wait(
        batch.map(
          (command) => _runCommand(
            command,
            readEnv,
            background,
            invocation,
            branchOrigin: branchOrigin,
            event: event,
            globalAction: globalAction,
          ),
        ),
      );
    }
  }

  DriverContext _context(
    Command command,
    Environment readEnv,
    Map<String, Object?> params,
    ActionInvocation invocation,
    String? branchOrigin,
    Object? event,
    GlobalAction? globalAction,
  ) => DriverContext(
    params: params,
    event: event,
    state: env,
    isCancelled: () => _disposed,
    invocation: invocation,
    branchOrigin: branchOrigin,
    globalAction: globalAction,
    host: host,
    onOwnerDispose: _registerDisposal,
    watchTruthy: (name, onTruthy) {
      final expression = command.params[name];
      if (expression is! Expression) return () {};
      final listenable = readEnv.observe(expression.paths, expression.roots);
      var removed = false;
      late void Function() check;
      void remove() {
        if (removed) return;
        removed = true;
        listenable?.removeListener(check);
      }

      check = () {
        if (removed) return;
        bool truthy;
        try {
          truthy = ExpressionEvaluator.evaluateTruthy(expression, readEnv);
        } catch (error, stack) {
          _report(error, stack);
          return;
        }
        if (!truthy || removed) return;
        remove();
        onTruthy();
      };
      listenable?.addListener(check);
      check();
      return remove;
    },
  );

  Future<void> _runCommand(
    Command command,
    Environment readEnv,
    List<Future<void>> background,
    ActionInvocation invocation, {
    String? branchOrigin,
    required Object? event,
    required GlobalAction? globalAction,
  }) async {
    if (_disposed) return;
    final guard = command.when;
    if (guard != null) {
      bool pass;
      try {
        pass = ExpressionEvaluator.evaluateTruthy(guard, readEnv);
      } catch (error, stack) {
        _report(error, stack);
        return;
      }
      if (!pass) return;
    }
    if (command.background) {
      background.add(
        _fireBackground(command, readEnv, invocation, event, globalAction),
      );
      return;
    }
    try {
      try {
        Object? data;
        var ok = true;
        final params = _resolveParams(command, readEnv, globalAction);
        final ctx = _context(
          command,
          readEnv,
          params,
          invocation,
          branchOrigin,
          event,
          globalAction,
        );
        final pending = _observer.begin(
          command,
          params,
          invocation,
          branchOrigin,
        );
        // Await only when measurement is async (reserved span) — an
        // unconditional await would break synchronous `set` semantics.
        final measurement = pending is CommandMeasurement
            ? pending
            : await pending;
        if (_disposed) {
          measurement.complete(outcome: 'cancelled');
          return;
        }
        try {
          data = await DriverRegistry.resolve(command.type).run(ctx);
          measurement.complete(outcome: _disposed ? 'cancelled' : 'success');
        } catch (error, stack) {
          ok = false;
          measurement.complete(
            outcome: _outcome(error),
            errorCode: error is DriverError ? error.code : null,
          );
          if (error is DriverError && error.code == DriverError.dismissed) {
            // A dismissal is a normal outcome, not a failure: run `_dismiss` if
            // present, otherwise no-op (never routed to `_error` or reported).
            if (command.dismiss != null) {
              await _runFlow(
                command.dismiss!,
                readEnv,
                background,
                invocation,
                branchOrigin: ActionOrigin.dismiss,
                event: event,
                globalAction: globalAction,
              );
            }
          } else if (error is DriverError &&
              error.code == DriverError.handled) {
            // The shared gateway boundary already dealt with this failure
            // globally (token cleared, user routed, notice shown). Routing it
            // to `_error` too would duplicate that handling per scope.
          } else {
            final branch = _pickOnError(command.onError, error);
            if (branch != null) {
              await _runFlow(
                branch,
                _shadow(readEnv, {'error': _errorData(error)}),
                background,
                invocation,
                branchOrigin: ActionOrigin.error,
                event: event,
                globalAction: globalAction,
              );
            } else {
              _report(error, stack);
            }
          }
        }
        if (ok && command.then != null) {
          await _runFlow(
            command.then!,
            _shadow(readEnv, {'data': data}),
            background,
            invocation,
            branchOrigin: ActionOrigin.then,
            event: event,
            globalAction: globalAction,
          );
        }
      } finally {
        if (command.always != null && !_disposed) {
          await _runFlow(
            command.always!,
            readEnv,
            background,
            invocation,
            branchOrigin: ActionOrigin.always,
            event: event,
            globalAction: globalAction,
          );
        }
      }
    } catch (error, stack) {
      // Handler and normalization failures must not escape the action queue.
      _report(error, stack);
    }
  }

  Future<void> _fireBackground(
    Command command,
    Environment readEnv,
    ActionInvocation invocation,
    Object? event,
    GlobalAction? globalAction,
  ) async {
    CommandMeasurement? measurement;
    try {
      final params = _resolveParams(command, readEnv, globalAction);
      final pending = _observer.begin(
        command,
        params,
        invocation,
        ActionOrigin.background,
      );
      measurement = pending is CommandMeasurement ? pending : await pending;
      if (_disposed) {
        measurement.complete(outcome: 'cancelled');
        return;
      }
      final ctx = _context(
        command,
        readEnv,
        params,
        invocation,
        ActionOrigin.background,
        event,
        globalAction,
      );
      await DriverRegistry.resolve(command.type).run(ctx);
      measurement.complete(outcome: _disposed ? 'cancelled' : 'success');
    } catch (error, stack) {
      measurement?.complete(
        outcome: _outcome(error),
        errorCode: error is DriverError ? error.code : null,
      );
      _reportBackground(error, stack);
    }
  }

  Map<String, Object?> _resolveParams(
    Command command,
    Environment readEnv,
    GlobalAction? globalAction,
  ) {
    final watched =
        DriverRegistry.resolveOrNull(command.type)?.watchedParams ?? const {};
    final params = {
      ...ExpressionEvaluator.resolveMap({
        for (final entry in command.params.entries)
          if (!watched.contains(entry.key)) entry.key: entry.value,
      }, readEnv),
      for (final key in watched)
        if (command.params.containsKey(key)) key: command.params[key],
    };
    return globalAction == null ? params : materializeGlobalParameters(params);
  }

  static String _outcome(Object error) {
    if (error is DriverError && error.code == DriverError.dismissed) {
      return 'dismissed';
    }
    if (error is DriverError && error.code == DriverError.handled) {
      return 'handled';
    }
    return 'error';
  }

  Flow? _pickOnError(Map<String, Flow>? onError, Object error) {
    if (onError == null) return null;
    if (error is DriverError && onError.containsKey(error.code)) {
      return onError[error.code];
    }
    return onError['_'];
  }

  Map<String, Object?> _errorData(Object error) {
    if (error is DriverError) {
      return {'code': error.code, 'message': error.message, 'data': error.data};
    }
    String message;
    try {
      message = error.toString();
    } catch (_) {
      message = error.runtimeType.toString();
    }
    return {'code': null, 'message': message};
  }

  Environment _shadow(Environment base, Map<String, Object?> vars) =>
      MapEnvironment(vars, parent: base);

  void _reportBackground(Object error, StackTrace stack) {
    // Expected domain failures have no consumer in a fire-and-forget lane.
    if (error is DriverError) return;
    _report(error, stack);
  }

  void _report(Object error, StackTrace stack) => EngineErrors.report(
    SduiError(
      scope: SduiErrorScope.action,
      error: error,
      stack: stack,
      screenId: screenId,
    ),
  );

  /// Invalidates future continuations and releases scope-owned resources.
  ///
  /// Cleanup callbacks run after invalidation so any work they trigger sees a
  /// cancelled owner and cannot enqueue new action effects.
  void dispose() {
    _disposed = true;
    final callbacks = List.of(_disposalCallbacks);
    _disposalCallbacks.clear();
    for (final cb in callbacks) {
      try {
        cb();
      } catch (error, stack) {
        _report(error, stack);
      }
    }
  }
}
