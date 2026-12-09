import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/widgets.dart' hide Action;

import 'package:sdui_engine/src/ir/model/action/command.dart';
import 'package:sdui_engine/src/ir/model/lifecycle_hook.dart';
import '../../environment/_base.dart';
import '../../environment/global_environment.dart';
import '../../environment/map_environment.dart';
import '../../environment/scope/commit_scheduler.dart';
import 'package:sdui_engine/src/contract/json_value.dart';
import '../../environment/scope/scope_environment.dart';
import 'package:sdui_engine/src/contract/error_observer.dart';
import '../../engine_errors.dart';
import '../../engine_host.dart';
import '../../telemetry/telemetry.dart';
import '../presence.dart';
import 'action_host.dart';
import 'lifecycle_runner.dart';
import 'skeleton_scope.dart';
import 'package:sdui_engine/src/ir/model/presence_config.dart';
import 'package:sdui_engine/src/ir/model/scope_config.dart';
import 'package:sdui_engine/src/ir/model/skeleton_style_override.dart';

class _ScopeLayer extends InheritedWidget {
  _ScopeLayer({required this.env, required super.child})
    : _owners = env.observesPaths || env.globalRoot != null
          ? [
              for (
                Environment? layer = env;
                layer != null;
                layer = layer.parent
              )
                if (!layer.isTransientFrame) layer,
            ]
          : const [];

  // Capture actual owner identities for gated subscriptions that must rebind
  // on reparenting. Morph and press frames can be recreated during a build.
  final List<Environment> _owners;

  final Environment env;

  static Environment? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ScopeLayer>()?.env;

  @override
  bool updateShouldNotify(_ScopeLayer oldWidget) =>
      env != oldWidget.env || !listEquals(_owners, oldWidget._owners);
}

class _ActionLayer extends InheritedWidget {
  const _ActionLayer({required this.host, required super.child});

  final ActionHost host;

  static ActionHost? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ActionLayer>()?.host;

  @override
  bool updateShouldNotify(_ActionLayer oldWidget) => host != oldWidget.host;
}

/// Introduces a state and action boundary into the widget tree.
class Scope extends StatefulWidget {
  const Scope({
    super.key,
    required this.config,
    required this.child,
    this.actions = const {},
    this.lifecycle = const [],
    this.skeleton,
    this.tracksLoading = false,
    this.presence = const PresenceConfig(),
    this.skeletonStyle,
    this.pathObservation,
    this.globalStateRoot,
  });

  Scope.ofState(
    Map<String, Object?> state, {
    super.key,
    required this.child,
    this.pathObservation,
    this.globalStateRoot,
  }) : config = ScopeConfig(state: state),
       actions = const {},
       lifecycle = const [],
       skeleton = null,
       tracksLoading = false,
       presence = const PresenceConfig(),
       skeletonStyle = null;

  final ScopeConfig config;

  final bool? pathObservation;
  final String? globalStateRoot;

  final Map<String, Action> actions;

  final List<LifecycleHook> lifecycle;

  /// Placeholder displayed while this scope's mount actions are completing.
  final Widget? skeleton;

  /// Whether the mount actions gate the node skeletons below: [child] then
  /// sees this scope's loading state through a [LoadingScope].
  final bool tracksLoading;

  /// How [skeleton] swaps to [child].
  final PresenceConfig presence;

  /// The skeleton paint this scope overrides for its skeleton and the
  /// skeletons below.
  final SkeletonStyleOverride? skeletonStyle;

  final Widget child;

  /// Returns the nearest engine environment visible from [context].
  static Environment? envOf(BuildContext context) => _ScopeLayer.of(context);

  /// Inserts [env] without creating another state or action owner.
  static Widget provideEnv({required Environment env, required Widget child}) =>
      _ScopeLayer(env: env, child: child);

  /// Inserts the nearest presence slot's view of the environment, so the
  /// subtree keeps the values it last read while the slot exits.
  static Widget retained({required Widget child}) =>
      _RetainedLayer(child: child);

  /// Returns the nearest action host visible from [context]; none while a
  /// presence slot around [context] exits, so nothing there dispatches.
  static ActionHost? actionHost(BuildContext context) =>
      PresenceScope.exitingOf(context) ? null : _ActionLayer.of(context);

  @override
  ScopeState createState() => ScopeState();
}

class _RetainedLayer extends StatelessWidget {
  const _RetainedLayer({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final outer = _ScopeLayer.of(context) ?? MapEnvironment.empty;
    final slot = PresenceScope.handleOf(context);
    return _ScopeLayer(env: slot?.view(outer) ?? outer, child: child);
  }
}

/// Coordinates a [Scope] environment, action host, and lifecycle hooks.
class ScopeState extends State<Scope> with WidgetsBindingObserver {
  late final ScopeEnvironment _env;
  late final ActionHost _host;
  late final ValueNotifier<bool> _loading;
  late final LifecycleRunner _lifecycle;

  late Map<String, Object?> _acceptedSeed;

  bool _observerRegistered = false;
  GlobalEnvironment? _global;

  @override
  void initState() {
    super.initState();
    _acceptedSeed = JsonValue.normalizeObject(widget.config.state);
    _env = ScopeEnvironment(_acceptedSeed, scheduler: FlutterCommitScheduler())
      ..pathObservation = widget.pathObservation;
    _host = ActionHost(actions: widget.actions, env: _env);
    _loading = ValueNotifier(
      _gatesMount &&
          widget.lifecycle.any(
            (hook) => hook.trigger == LifecycleTrigger.mount,
          ),
    );
    _lifecycle =
        LifecycleRunner(
            host: _host,
            isMounted: () => mounted,
            onMountSettled: () => _loading.value = false,
          )
          ..hooks = widget.lifecycle
          ..deferMountForSkeleton = _gatesMount;
    if (widget.lifecycle.isNotEmpty) {
      WidgetsBinding.instance.addObserver(this);
      _observerRegistered = true;
    }
  }

  /// Whether a skeleton waits for this scope's mount actions.
  bool get _gatesMount => widget.skeleton != null || widget.tracksLoading;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rebindEnvironment();
    final telemetry = TelemetryScope.maybeOf(context);
    _host.wire(
      parent: _ActionLayer.of(context),
      host: EngineHostScope.of(context),
      screenId: telemetry?.screenId,
      screenViewId: telemetry?.screenViewId,
    );
    _lifecycle.suspended = PresenceScope.exitingOf(context);

    if (widget.lifecycle.isEmpty) return;
    _lifecycle.visibilityChanged(_isVisible());
  }

  void _rebindEnvironment() {
    final outer = _ScopeLayer.of(context);
    if (widget.pathObservation == null) {
      _global = null;
      _env.updateParent(outer);
      return;
    }
    final root = widget.globalStateRoot;
    if (_global == null || _global!.globalRoot != root) {
      _global = GlobalEnvironment(root, parent: outer);
    } else {
      _global!.parent = outer;
    }
    _env.updateParent(_global);
  }

  bool _isVisible() {
    // ModalRoute also catches transparent routes; TickerMode catches nested
    // Navigators hidden behind the root overlay and inactive go_router
    // branches.
    final isCurrentRoute = ModalRoute.of(context)?.isCurrent ?? true;
    return isCurrentRoute && TickerMode.of(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _lifecycle.appLifecycleChanged(state);

  @override
  void didUpdateWidget(Scope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _host.actions = widget.actions;
    if (widget.pathObservation != oldWidget.pathObservation ||
        widget.globalStateRoot != oldWidget.globalStateRoot) {
      _env.pathObservation = widget.pathObservation;
      _rebindEnvironment();
    }
    if (!identical(widget.lifecycle, oldWidget.lifecycle)) {
      _lifecycle
        ..hooks = widget.lifecycle
        ..deferMountForSkeleton = _gatesMount;
      if (widget.lifecycle.isNotEmpty && !_observerRegistered) {
        WidgetsBinding.instance.addObserver(this);
        _observerRegistered = true;
      } else if (widget.lifecycle.isEmpty && _observerRegistered) {
        WidgetsBinding.instance.removeObserver(this);
        _observerRegistered = false;
      }
      _lifecycle.reconcile();
      // A hookless scope never read its visibility (didChangeDependencies
      // returns early), so a scope gaining hooks in place reads it now.
      if (oldWidget.lifecycle.isEmpty && widget.lifecycle.isNotEmpty) {
        _lifecycle.visibilityChanged(_isVisible());
      }
    }
    final newSeed = widget.config.state;
    final declared = _env.declaredKeys.toSet();
    if (!setEquals(newSeed.keys.toSet(), declared)) {
      EngineErrors.report(
        SduiError(
          scope: SduiErrorScope.scopeReseed,
          error: StateError(
            'Scope state keyset changed on reseed '
            '(declared: $declared, incoming: ${newSeed.keys.toSet()}). '
            'Schema changes need a remount — key the Scope/template by revision. '
            'Keeping the old state.',
          ),
          screenId: _host.screenId,
        ),
      );
      return;
    }
    final accepted = <String, Object?>{};
    var changed = false;
    try {
      for (final entry in newSeed.entries) {
        final previous = _acceptedSeed[entry.key];
        if (JsonValue.structurallyEqual(previous, entry.value)) {
          accepted[entry.key] = previous;
        } else {
          accepted[entry.key] = JsonValue.normalize(entry.value);
          changed = true;
        }
      }
    } on ArgumentError catch (error, stack) {
      EngineErrors.report(
        SduiError(
          scope: SduiErrorScope.scopeReseed,
          error: error,
          stack: stack,
          screenId: _host.screenId,
        ),
      );
      return;
    }
    if (!changed) return;

    PresenceGroup.settleFrame(context);
    _env.syncState(accepted);
    _acceptedSeed = accepted;
  }

  @override
  void dispose() {
    // Dispose hooks need a live host; invalidation follows their dispatch.
    _lifecycle.dispose();
    if (_observerRegistered) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _host.dispose();
    _env.dispose();
    _loading.dispose();
    super.dispose();
  }

  void set(String key, Object? value) => _env.set(key, value);

  @override
  Widget build(BuildContext context) {
    final child = widget.skeleton != null
        ? SkeletonScope(
            loading: _loading,
            skeleton: widget.skeleton!,
            presence: widget.presence,
            child: widget.child,
          )
        : widget.tracksLoading
        ? LoadingScope(loading: _loading, child: widget.child)
        : widget.child;
    final style = widget.skeletonStyle;
    return _ScopeLayer(
      env: _env,
      child: _ActionLayer(
        host: _host,
        child: style == null
            ? child
            : SkeletonStyleScope(style: style, child: child),
      ),
    );
  }
}
