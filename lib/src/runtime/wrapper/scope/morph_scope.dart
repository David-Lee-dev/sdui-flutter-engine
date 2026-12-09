import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../environment/_base.dart';
import '../../environment/map_environment.dart';
import 'package:sdui_engine/src/ir/model/directive/_base.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import '../../interpreter/expression_evaluator.dart';
import '../../log/engine_log.dart';
import '../../motion/frame_clock.dart';
import '../../util/engine_curve.dart';
import '../../util/engine_spring.dart';
import 'scope.dart';

/// Exposes an animated numeric value as a reactive environment entry.
///
/// Reduced motion (`MediaQuery.disableAnimations`) jumps to every target.
/// `_fps` paces the tween (a `_repeat` loop defaults to
/// [endlessFrameLimit]); a `_repeat` loop pauses while out of view.
class MorphScope extends StatefulWidget {
  const MorphScope({super.key, required this.directive, required this.child});

  final MorphDirective directive;
  final Widget child;

  @override
  State<MorphScope> createState() => _MorphScopeState();
}

class _MorphScopeState extends State<MorphScope>
    with ClockedTickerProviderStateMixin {
  late final AnimationController _controller;
  late Curve _curve;

  /// Both `null` until `_to` or `_from` yields a finite number.
  double? _start;
  double? _target;
  Environment _parent = MapEnvironment.empty;
  Listenable? _dep;
  Object? _lastTrigger;
  bool _started = false;
  bool _reduceMotion = false;
  Timer? _delayTimer;

  MorphDirective get d => widget.directive;

  static const _defaultDuration = Duration(milliseconds: 400);

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _duration());
    _curve = EngineCurve.resolve(d.curve, fallback: Curves.easeOut);
  }

  /// A replaced template (the runner recompiles but keeps this State) is
  /// reconciled in place: resubscribe to the new roots, then retarget from
  /// the current value. Changed timing restarts even toward the same target,
  /// so the new duration and curve take effect.
  @override
  void didUpdateWidget(MorphScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.directive;
    if (identical(old, d)) return;
    _rebind(_parent);
    _retarget(force: !old.sameTiming(d));
    _applyPolicy();
  }

  /// Paces the ticker to `_fps`, or [endlessFrameLimit] for a `_repeat` loop
  /// without one (a change applies to the running loop); a `_repeat` loop
  /// also pauses while out of view.
  void _applyPolicy() {
    final limit = frameLimitOf(d.fps);
    tickerFps = limit ?? (d.repeat ? endlessFrameLimit : null);
    pauseOffscreen = d.repeat;
    if (d.fps != null && limit == null) {
      final fallback = d.repeat ? 'fps $endlessFrameLimit' : 'the display rate';
      EngineLog.widget.framing(
        this,
        d.path,
        '_morph "_fps" ${d.fps} is not one of ${frameLimits.join(", ")}; '
        'it runs at $fallback',
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce && !_reduceMotion && _started) {
      _delayTimer?.cancel();
      _controller.stop();
      _start = _target;
    }
    _reduceMotion = reduce;
    _rebind(Scope.envOf(context) ?? MapEnvironment.empty);
    if (!_started) {
      _started = true;
      _lastTrigger = d.trigger == null ? null : _read(d.trigger!);
      final from = _from();
      final target = _eval(d.to) ?? from;
      _run(from ?? target, target, delayed: true);
    }
  }

  void _rebind(Environment env) {
    _parent = env;
    _dep?.removeListener(_onDep);
    _dep = env.observe(d.observedDependencies, {
      ...d.to.roots,
      ...?d.trigger?.roots,
    });
    _dep?.addListener(_onDep);
  }

  void _onDep() => _retarget();

  /// Restarts from `_from` when the trigger fired, otherwise from the current
  /// value when the target moved or [force] is set.
  void _retarget({bool force = false}) {
    final newTrigger = d.trigger == null
        ? null
        : _read(d.trigger!, _lastTrigger);
    final triggerFired = d.trigger != null && newTrigger != _lastTrigger;
    final newTarget = _eval(d.to) ?? _target;
    if (triggerFired) {
      _lastTrigger = newTrigger;
      _run(_from() ?? _current(), newTarget);
    } else if (newTarget != _target || force) {
      _run(_current() ?? newTarget, newTarget);
    }
  }

  Duration _duration() {
    final ms = d.durationMs;
    return ms == null
        ? EngineCurve.settleDuration(d.curve) ?? _defaultDuration
        : Duration(milliseconds: ms);
  }

  /// The value now: `null` until a finite target was ever seen.
  double? _current() {
    final start = _start;
    final target = _target;
    if (start == null || target == null) return target;
    // The curve is applied here rather than through a CurvedAnimation, which
    // pins t = 0 and 1 to themselves: a segmented curve may end elsewhere.
    return start + (target - start) * _curve.transform(_controller.value);
  }

  /// The value's rate of change in `_to` units per second: the curve's slope
  /// times the distance over the duration, negative on a reversing leg.
  double _velocity() {
    final start = _start;
    final target = _target;
    final seconds = _controller.duration!.inMicroseconds / 1e6;
    if (!_controller.isAnimating ||
        start == null ||
        target == null ||
        seconds <= 0) {
      return 0;
    }
    const h = 1e-4;
    final t = _controller.value;
    final a = (t - h).clamp(0.0, 1.0);
    final b = (t + h).clamp(0.0, 1.0);
    final slope = (_curve.transform(b) - _curve.transform(a)) / (b - a);
    final direction = _controller.status == AnimationStatus.reverse ? -1 : 1;
    return _clampVelocity(direction * slope * (target - start) / seconds);
  }

  double? _from() => d.from == null ? null : _eval(d.from!);

  double? _eval(Expression expression) => _finite(_read(expression));

  Object? _read(Expression expression, [Object? orElse]) =>
      _readSafely(this, d, expression, _parent, orElse);

  void _run(double? from, double? to, {bool delayed = false}) {
    _delayTimer?.cancel();
    _applyPolicy();
    _start = _reduceMotion ? to : from;
    _target = to;
    _controller.reset();
    // Timing is read from the directive in force, so a replaced template's
    // duration and curve apply from this run on.
    _controller.duration = _duration();
    _curve = EngineCurve.resolve(d.curve, fallback: Curves.easeOut);
    void go() {
      if (!mounted || to == null || _reduceMotion) return;
      if (d.repeat) {
        _controller.repeat(reverse: d.reverse);
      } else {
        _controller.forward();
      }
    }

    if (delayed && d.delayMs > 0) {
      _delayTimer = Timer(Duration(milliseconds: d.delayMs), go);
    } else {
      go();
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _dep?.removeListener(_onDep);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final env = _MorphEnvironment(
      parent: _parent,
      name: d.as,
      velocityName: d.velocityAs,
      animation: _controller,
      valueOf: _current,
      velocityOf: _velocity,
    );
    return Scope.provideEnv(env: env, child: widget.child);
  }
}

/// Exposes a spring-driven numeric value as a reactive environment entry.
///
/// A target change starts a new simulation from the current value, carrying
/// the current velocity unless the spring is an effect spring. Reduced motion
/// jumps straight to the target.
class SpringMorphScope extends StatefulWidget {
  const SpringMorphScope({
    super.key,
    required this.directive,
    required this.child,
  });

  final MorphDirective directive;
  final Widget child;

  @override
  State<SpringMorphScope> createState() => _SpringMorphScopeState();
}

class _SpringMorphScopeState extends State<SpringMorphScope>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  /// `null` until `_to` or `_from` yields a finite number.
  double? _target;
  Environment _parent = MapEnvironment.empty;
  Listenable? _dep;
  Object? _lastTrigger;
  bool _started = false;
  bool _reduceMotion = false;
  Timer? _delayTimer;

  /// Incremented on every retarget and on dispose; a delayed start belonging
  /// to an older generation is dropped.
  int _generation = 0;

  MorphDirective get d => widget.directive;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this);
    _noteFps();
  }

  /// Debug-logs that `_fps` has no effect on a spring.
  void _noteFps() {
    if (d.fps == null) return;
    EngineLog.widget.framing(
      this,
      d.path,
      '_morph "_fps" is ignored under "_spring", which runs at the display '
      'rate',
    );
  }

  /// A replaced template is reconciled in place like the tween: resubscribe,
  /// then retarget. Changed physics restart even toward the same target.
  @override
  void didUpdateWidget(SpringMorphScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.directive;
    if (identical(old, d)) return;
    if (d.fps != old.fps) _noteFps();
    _rebind(_parent);
    _retarget(force: old.spring != d.spring);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) == true;
    final target = _target;
    if (reduce && !_reduceMotion && _started && target != null) {
      // Same as the tween path: drop the pending start and the simulation,
      // and rest on the target. Setting the value stops the controller.
      _generation++;
      _delayTimer?.cancel();
      _controller.value = target;
    }
    _reduceMotion = reduce;
    _rebind(Scope.envOf(context) ?? MapEnvironment.empty);
    if (!_started) {
      _started = true;
      _lastTrigger = d.trigger == null ? null : _read(d.trigger!);
      final from = _from();
      final target = _eval(d.to) ?? from;
      if (target != null) {
        _run(from ?? target, target, velocity: 0, delayed: true);
      }
    }
  }

  void _rebind(Environment env) {
    _parent = env;
    _dep?.removeListener(_onDep);
    _dep = env.observe(d.observedDependencies, {
      ...d.to.roots,
      ...?d.trigger?.roots,
    });
    _dep?.addListener(_onDep);
  }

  void _onDep() => _retarget();

  /// Restarts from `_from` when the trigger fired, otherwise from the current
  /// value when the target moved or [force] is set.
  void _retarget({bool force = false}) {
    final newTrigger = d.trigger == null
        ? null
        : _read(d.trigger!, _lastTrigger);
    final triggerFired = d.trigger != null && newTrigger != _lastTrigger;
    if (triggerFired) _lastTrigger = newTrigger;
    final newTarget = _eval(d.to) ?? _target;
    if (newTarget == null) return;
    final current = _target == null ? newTarget : _controller.value;
    if (triggerFired) {
      final from = _from();
      _run(
        from ?? current,
        newTarget,
        velocity: from == null ? _handoffVelocity() : 0,
      );
    } else if (newTarget != _target || force) {
      _run(current, newTarget, velocity: _handoffVelocity());
    }
  }

  double _velocity() => _controller.isAnimating && !_reduceMotion
      ? _clampVelocity(_controller.velocity)
      : 0;

  /// The velocity a new simulation inherits. The incoming spring decides:
  /// [EngineSpringSpec.carriesVelocity] says whether the spring about to run
  /// takes momentum (an effect spring starts at rest), also after a
  /// replacement switched specs.
  double _handoffVelocity() =>
      d.spring!.carriesVelocity && _controller.isAnimating
      ? _controller.velocity
      : 0;

  double? _from() => d.from == null ? null : _eval(d.from!);

  double? _eval(Expression expression) => _finite(_read(expression));

  Object? _read(Expression expression, [Object? orElse]) =>
      _readSafely(this, d, expression, _parent, orElse);

  void _run(
    double from,
    double to, {
    required double velocity,
    bool delayed = false,
  }) {
    _delayTimer?.cancel();
    final generation = ++_generation;
    _target = to;
    if (_reduceMotion) {
      _controller.value = to;
      return;
    }
    _controller.value = from;
    void go() {
      if (!mounted || generation != _generation) return;
      _controller.animateWith(
        EngineSpring.simulate(
          d.spring!,
          from: from,
          to: to,
          velocity: velocity,
        ),
      );
    }

    if (delayed && d.delayMs > 0) {
      _delayTimer = Timer(Duration(milliseconds: d.delayMs), go);
    } else {
      go();
    }
  }

  @override
  void dispose() {
    _generation++;
    _delayTimer?.cancel();
    _dep?.removeListener(_onDep);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final env = _MorphEnvironment(
      parent: _parent,
      name: d.as,
      velocityName: d.velocityAs,
      animation: _controller,
      valueOf: () => _target == null ? null : _controller.value,
      velocityOf: _velocity,
    );
    return Scope.provideEnv(env: env, child: widget.child);
  }
}

/// Evaluates a morph [expression] in [env]. Any failure reads as [orElse]
/// and is logged once for [owner], so a morph never takes its subtree down.
Object? _readSafely(
  Object owner,
  MorphDirective directive,
  Expression expression,
  Environment env,
  Object? orElse,
) {
  try {
    return ExpressionEvaluator.evaluate(expression, env);
  } catch (error) {
    EngineLog.widget.stilled(
      owner,
      directive.path,
      '_morph expression failed: ${error.runtimeType}',
    );
    return orElse;
  }
}

double? _finite(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

/// Largest velocity magnitude a `_velocity` variable reports.
const _maxVelocity = 1e4;

double _clampVelocity(double v) =>
    v.isFinite ? v.clamp(-_maxVelocity, _maxVelocity) : 0;

class _MorphEnvironment extends Environment {
  _MorphEnvironment({
    required this.parent,
    required this.name,
    required this.velocityName,
    required this.animation,
    required this.valueOf,
    required this.velocityOf,
  });

  @override
  bool get isTransientFrame => true;

  @override
  final Environment? parent;
  final String name;
  final String? velocityName;
  final Animation<double> animation;
  final double? Function() valueOf;
  final double Function() velocityOf;

  @override
  bool has(String n) => n == name || n == velocityName;

  @override
  Object? read(String n) {
    if (n == name) return valueOf();
    if (n == velocityName) return velocityOf();
    return null;
  }

  @override
  Listenable? listenPaths(DependencyPaths paths, {bool includeGlobal = false}) {
    if (!paths.roots.any(has)) {
      return parent?.listenPaths(paths, includeGlobal: includeGlobal);
    }
    final rest = parent?.listenPaths(
      DependencyPaths(paths.segments.where((path) => !has(path.first))),
      includeGlobal: includeGlobal,
    );
    return rest == null ? animation : Listenable.merge([animation, rest]);
  }
}
