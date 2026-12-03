import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../log/engine_log.dart';
import '../motion/_base.dart';
import '../motion/frame_clock.dart';
import 'presence.dart';
import 'viewport_visibility.dart';

/// Owns the controller and lifecycle that turn a declarative [MotionPlan] into frames.
///
/// A throw from the motion's `plan()` or `frame()` turns this layer off for
/// good: [child] is drawn at rest as if the layer were absent, and the
/// failure is only debug-logged, never reported.
///
/// When the platform asks to reduce motion (`MediaQuery.disableAnimations`)
/// the layer draws its end state (t = 1) without running. A repeating layer
/// isolates [child] in a [RepaintBoundary] unless [repaintBoundary] is false
/// (a sliver child); a one-shot layer adds nothing.
///
/// [phase] (`on:`) places the layer in its nearest presence slot: an `enter`
/// layer runs as above; an `exit` layer rests at its end state and plays
/// backwards (t 1 → 0) when the slot removes its content; `both` does both.
class MotionWrapper extends StatefulWidget {
  const MotionWrapper({
    super.key,
    required this.motion,
    required this.params,
    required this.child,
    this.path,
    this.repaintBoundary = true,
    this.phase = MotionPhase.enter,
  });

  final Motion motion;
  final MotionParams params;
  final Widget child;

  /// Template path of the owning node, for diagnostics.
  final String? path;

  /// Whether a repeating layer may isolate [child]; false for a sliver.
  final bool repaintBoundary;

  /// The presence phases this layer plays in.
  final MotionPhase phase;

  @override
  State<MotionWrapper> createState() => _MotionWrapperState();
}

class _MotionWrapperState extends State<MotionWrapper>
    with ClockedTickerProviderStateMixin
    implements PresenceMember {
  late final AnimationController _controller;
  Timer? _delayTimer;
  late MotionPlan _plan;

  /// Ancestor scroll positions (nearest first) found on the last dependency
  /// check, each with the listener subscribed to it (for later removal).
  final Map<ScrollPosition, VoidCallback> _positionListeners = {};

  /// Ancestor scrollables (nearest first), kept for visibility checks.
  List<ScrollableState> _scrollables = const [];

  /// Last pixel sample per watched position, used to detect stillness
  /// between frame checks (covers `position.jumpTo` driven movement, which
  /// never sets `isScrollingNotifier`).
  final Map<ScrollPosition, double> _lastPixels = {};

  /// Last `isScrollingNotifier` sample per watched position, so a true→false
  /// transition can be trusted as an immediate settle signal (the driven
  /// activity's final pixel is already correct the moment it goes idle,
  /// without waiting for a second frame to confirm).
  final Map<ScrollPosition, bool> _lastScrolling = {};

  /// Whether a post-frame gate check is already pending, so notifications
  /// that arrive while one is in flight don't schedule duplicates.
  bool _checkScheduled = false;

  /// Whether the initial post-first-layout gate check has been scheduled.
  bool _initialCheckDone = false;

  /// Whether the start gate has been satisfied (or never applied). Once true
  /// it never flips back, per the "don't restart on scroll away/back" rule.
  bool _gatePassed = false;

  /// Whether the motion has actually been started at least once.
  bool _started = false;

  /// Whether a motion failure turned this layer off; it never turns back on.
  bool _off = false;

  /// Whether reduced motion holds this layer at its end state.
  bool _reduce = false;

  /// Incremented by every run; a repeat leg or pause from an older run stops.
  int _generation = 0;

  /// The run whose repeat legs are being counted, if any.
  int? _legRun;
  int _legIndex = 0;
  bool _legBackwards = false;

  /// How far into its own time the current leg started, carried over from a
  /// previous leg that ended late by more than `repeatDelay`.
  Duration _legInto = Duration.zero;

  /// Whether the current run is the entrance; an exit or a cancelled exit
  /// is a one-shot.
  bool _entrance = true;

  /// Elapsed time the ticker reported last, so a repeat leg that ends on a
  /// late (paced) tick knows its overshoot.
  Duration _tickElapsed = Duration.zero;

  /// Whether [MotionWrapper.child] sits in a [RepaintBoundary], fixed at
  /// mount so the child's subtree is never reparented.
  late final bool _isolate;

  /// The presence slot this layer registered with, if any; it changes when
  /// the layer moves to another slot.
  PresenceHandle? _presence;

  static const _restPlan = MotionPlan(duration: Duration.zero);

  @override
  void initState() {
    super.initState();
    _plan = _planned() ?? _restPlan;
    _isolate = _plan.repeat && widget.repaintBoundary;
    _controller = AnimationController(vsync: this, duration: _plan.duration)
      ..addStatusListener(_onStatus);
    if (widget.phase == MotionPhase.exit) _controller.value = 1;
  }

  /// The motion's plan, or `null` once it failed or cannot run (a repeat
  /// with no duration).
  MotionPlan? _planned() {
    if (_off) return null;
    final MotionPlan plan;
    try {
      plan = widget.motion.plan(widget.params);
    } catch (error) {
      _turnOff('plan failed: ${error.runtimeType}');
      return null;
    }
    if (plan.repeat && plan.duration <= Duration.zero) {
      _turnOff('repeat needs a positive duration');
      return null;
    }
    _noteFrameLimit(plan);
    return plan;
  }

  /// Debug-logs an unsupported `fps` and an endless loop without one; the
  /// layer runs at the display rate either way.
  void _noteFrameLimit(MotionPlan plan) {
    final raw = widget.params.raw('fps');
    final path = widget.path ?? widget.motion.type;
    final name = '_motion "${widget.motion.type}"';
    if (raw != null && plan.fps == null) {
      EngineLog.widget.framing(
        this,
        path,
        '$name "fps" $raw is not one of ${frameLimits.join(", ")}; '
        'it runs at the display rate',
      );
    } else if (raw == null && plan.repeat && plan.repeatCount == null) {
      EngineLog.widget.framing(
        this,
        path,
        '$name repeats endlessly with no frame limit; set "fps" to limit it',
      );
    }
  }

  /// Paces an entrance to the plan's `fps`; an endless entrance loop also
  /// pauses while out of view. An exit runs at the display rate: Presence
  /// removes the child on its own display-rate deadline, which a paced last
  /// step could miss.
  void _applyPolicy({required bool entrance}) {
    _entrance = entrance;
    tickerFps = entrance ? _plan.fps : null;
    pauseOffscreen = entrance && _plan.repeat && _plan.repeatCount == null;
  }

  @override
  Ticker createTicker(TickerCallback onTick) => super.createTicker((elapsed) {
    _tickElapsed = elapsed;
    onTick(elapsed);
  });

  void _turnOff(String reason) {
    _off = true;
    _delayTimer?.cancel();
    if (_started) _controller.stop();
    EngineLog.widget.stilled(
      this,
      widget.path ?? widget.motion.type,
      '_motion "${widget.motion.type}" $reason',
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final presence = PresenceScope.handleOf(context);
    if (!identical(presence, _presence)) {
      _presence?.remove(this);
      _presence = presence?..add(this);
    }
    _reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduce) {
      _holdEnd();
      return;
    }
    if (widget.phase == MotionPhase.exit) {
      // An exit layer has no entrance: it rests at its end state.
      _gatePassed = true;
      _started = true;
    }
    if (_gatePassed) return;
    _removeListeners();
    _scrollables = findAncestorScrollables(context);
    _lastPixels.clear();
    _lastScrolling.clear();
    if (_scrollables.isEmpty || _plan.startAtMount) {
      _passGate();
      return;
    }
    for (final s in _scrollables) {
      final position = s.position;
      void listener() => _scheduleCheck();
      position.addListener(listener);
      position.isScrollingNotifier.addListener(listener);
      _positionListeners[position] = listener;
    }
    if (!_initialCheckDone) {
      _initialCheckDone = true;
      _scheduleCheck();
    }
  }

  void _removeListeners() {
    for (final entry in _positionListeners.entries) {
      entry.key.removeListener(entry.value);
      entry.key.isScrollingNotifier.removeListener(entry.value);
    }
    _positionListeners.clear();
  }

  /// Coalesces gate re-checks to at most one pending post-frame callback,
  /// so bursts of scroll notifications don't queue redundant checks.
  void _scheduleCheck() {
    if (_checkScheduled || _gatePassed) return;
    _checkScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted || _gatePassed) return;
      _evaluateGate();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _evaluateGate() {
    _dropForeignScrollables();
    if (_scrollables.isEmpty) {
      _passGate();
      return;
    }
    var moving = false;
    for (final s in _scrollables) {
      final position = s.position;
      final scrolling = position.isScrollingNotifier.value;
      final wasScrolling = _lastScrolling[position] ?? false;
      _lastScrolling[position] = scrolling;
      if (scrolling) {
        moving = true;
      } else if (!wasScrolling) {
        final last = _lastPixels[position];
        if (last == null || last != position.pixels) moving = true;
      }
      _lastPixels[position] = position.pixels;
    }
    if (moving) {
      // Still settling (or first sample) — check again next frame.
      _scheduleCheck();
      return;
    }
    if (isVisibleInViewports(context.findRenderObject(), _scrollables)) {
      _passGate();
    }
    // Settled but not visible: stop checking and wait for the next
    // position notification, at zero cost while idle.
  }

  /// Stops watching the ancestor scrollables this motion is not drawn inside
  /// (see [scrollablesDrawnAround]).
  void _dropForeignScrollables() {
    final kept = scrollablesDrawnAround(
      context.findRenderObject(),
      _scrollables,
    );
    if (kept.length == _scrollables.length) return;
    for (final s in _scrollables) {
      if (kept.contains(s)) continue;
      final listener = _positionListeners.remove(s.position);
      if (listener == null) continue;
      s.position.removeListener(listener);
      s.position.isScrollingNotifier.removeListener(listener);
    }
    _scrollables = kept;
  }

  void _passGate() {
    _gatePassed = true;
    _removeListeners();
    _lastPixels.clear();
    _lastScrolling.clear();
    if (!_started) {
      _started = true;
      _run();
    }
  }

  /// Stops any run and shows the end state (reduced motion); the gate no
  /// longer applies.
  void _holdEnd() {
    _gatePassed = true;
    _started = true;
    _removeListeners();
    _delayTimer?.cancel();
    _generation++;
    _controller.stop();
    _controller.value = 1;
  }

  void _run() {
    _delayTimer?.cancel();
    final generation = ++_generation;
    if (_off || _reduce) return;
    _applyPolicy(entrance: true);
    void go() {
      if (!mounted) return;
      final plan = _plan;
      if (!plan.repeat) {
        _controller.forward(from: 0);
      } else if (plan.repeatCount == null &&
          plan.repeatDelay <= Duration.zero) {
        _controller.repeat(reverse: plan.reverse);
      } else {
        _legRun = generation;
        _leg(0);
      }
    }

    final delay = _plan.delay + (_presence?.enterDelay ?? Duration.zero);
    if (delay > Duration.zero) {
      _delayTimer = Timer(delay, go);
    } else {
      go();
    }
  }

  /// Runs repeat leg [index], backwards on odd legs when reversing, starting
  /// [into] its own time.
  void _leg(int index, [Duration into = Duration.zero]) {
    _legIndex = index;
    _legBackwards = _plan.reverse && index.isOdd;
    _legInto = into;
    final t = math.min(
      into.inMicroseconds / _controller.duration!.inMicroseconds,
      1.0,
    );
    _legBackwards
        ? _controller.reverse(from: 1 - t)
        : _controller.forward(from: t);
  }

  /// Starts the next repeat leg, after `repeatDelay`, when the current one
  /// ends, until `repeatCount` legs ran. Restarting from inside the status
  /// notification keeps the next leg on the same frame. A leg seen ending on
  /// a late (paced) tick shortens the pause by its overshoot; an overshoot
  /// longer than the pause starts the next leg that far into its time, so
  /// the loop keeps its period.
  void _onStatus(AnimationStatus status) {
    final generation = _generation;
    if (_legRun != generation || _off) return;
    final ended = _legBackwards
        ? status == AnimationStatus.dismissed
        : status == AnimationStatus.completed;
    if (!ended) return;
    final next = _legIndex + 1;
    final count = _plan.repeatCount;
    if (count != null && next >= count) {
      _legRun = null;
      return;
    }
    final overshoot = _tickElapsed + _legInto - _controller.duration!;
    final pause =
        _plan.repeatDelay -
        (overshoot > Duration.zero ? overshoot : Duration.zero);
    if (pause <= Duration.zero) {
      _leg(next, -pause);
      return;
    }
    _delayTimer = Timer(pause, () {
      if (mounted && generation == _generation) _leg(next);
    });
  }

  @override
  void didUpdateWidget(MotionWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    final prev = _plan;
    final next = _planned();
    if (next == null) return;
    _plan = next;

    if (next.duration != prev.duration) _controller.duration = next.duration;
    _applyPolicy(entrance: _entrance);

    if (next.trigger != prev.trigger) {
      // A trigger change always restarts immediately, bypassing the gate.
      _started = true;
      _passGate();
      _run();
    } else if (!next.repeat && next.reverse != prev.reverse) {
      if (_reduce) {
        _controller.value = next.reverse ? 0 : 1;
      } else {
        next.reverse ? _controller.reverse() : _controller.forward();
      }
    }
  }

  @override
  MotionPhase get phase => widget.phase;

  @override
  bool get affectsLayout => widget.motion.affectsLayout;

  @override
  Duration playExit() {
    if (widget.phase == MotionPhase.enter || _off || _reduce) {
      return Duration.zero;
    }
    _delayTimer?.cancel();
    final generation = ++_generation;
    _legRun = null;
    _applyPolicy(entrance: false);
    final from = _controller.value;
    if (from <= 0) return Duration.zero;
    final wait = _plan.exitDelay;
    if (wait <= Duration.zero) {
      _controller.reverse(from: from);
    } else {
      _controller.stop();
      _delayTimer = Timer(wait, () {
        if (mounted && generation == _generation) {
          _controller.reverse(from: from);
        }
      });
    }
    return wait + _plan.duration * from;
  }

  @override
  void cancelExit({bool animate = true}) {
    if (widget.phase == MotionPhase.enter || _off || _reduce) return;
    _generation++;
    _applyPolicy(entrance: false);
    animate ? _controller.forward() : _controller.value = 1;
  }

  @override
  void dispose() {
    _presence?.remove(this);
    _removeListeners();
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The curve is applied here rather than through a CurvedAnimation, which
    // pins t = 0 and 1 to themselves: a segmented curve may end elsewhere.
    return AnimatedBuilder(
      animation: _controller,
      child: _isolate ? RepaintBoundary(child: widget.child) : widget.child,
      builder: (context, child) {
        if (_off) return child!;
        try {
          return widget.motion.frame(
            context,
            _plan.curve.transform(_controller.value),
            child!,
            widget.params,
          );
        } catch (error) {
          _turnOff('frame failed: ${error.runtimeType}');
          return child!;
        }
      },
    );
  }
}
