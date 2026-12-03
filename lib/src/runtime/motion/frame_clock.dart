import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../wrapper/viewport_visibility.dart';
import 'ticker_mode_source_registry.dart';

/// The frame limits a template may set (`_motion` `fps`, `_morph._fps`): the
/// divisors of 60 that suit animation, so every step lands on an even vsync
/// interval on 60 Hz and 120 Hz panels. 120 is the display rate.
const frameLimits = {10, 12, 15, 20, 30, 60, 120};

/// The frame limit of an endless loop (`_motion` `repeat: true` with no
/// count, `_morph._repeat`) that sets no supported limit of its own.
const endlessFrameLimit = 20;

/// Reads a template frame limit: a value of [frameLimits], or `null` (the
/// display rate) for anything else.
int? frameLimitOf(Object? raw) =>
    raw is num && frameLimits.contains(raw) ? raw.toInt() : null;

/// Grid time unit of the clock, 1/120 s: every frame limit divides it.
const _unitsPerSecond = 120;

Duration _span(int units) => Duration(
  microseconds: (units * Duration.microsecondsPerSecond / _unitsPerSecond)
      .round(),
);

/// The pulse shared by every paced [_ClockedTicker].
///
/// It never requests a frame. On each pulse every waiting ticker whose own
/// slot is due hands itself to Flutter, so tickers due on the same pulse share
/// one frame. It pulses at the finest interval among live tickers (active,
/// unmuted and paced) on a grid whose origin stays put across rate changes,
/// and stops once none is live at the end of the current task, so a ticker
/// restarted from its own tick keeps the grid.
class _FrameClock {
  _FrameClock._();

  static final instance = _FrameClock._();

  final _live = <_ClockedTicker>{};
  Timer? _timer;
  bool _stopPending = false;

  /// Interval of the running timer in grid units.
  int _period = 0;

  /// Grid time of the latest pulse in units; it only grows.
  int _now = 0;

  /// Counts [ticker] as demand while [live].
  void track(_ClockedTicker ticker, {required bool live}) {
    if (live) {
      _live.add(ticker);
      return;
    }
    if (!_live.remove(ticker) || _live.isNotEmpty || _stopPending) return;
    _stopPending = true;
    scheduleMicrotask(() {
      _stopPending = false;
      if (_live.isEmpty) _stop();
    });
  }

  /// Serves a ticker that began to wait. A running clock keeps its rate until
  /// its next pulse, where a finer one takes over on the same grid; a stopped
  /// one starts a grid here and pulses at once, so a run that starts from
  /// rest is not held back.
  ///
  /// In the background it waits for its first pulse instead: a ticker that
  /// forces frames (Flutter 3.50 `forceFrames`) still ticks there, and
  /// pulsing at once would release it again on every one of its ticks.
  void wake() {
    if (_timer != null || _live.isEmpty) return;
    // A stopped clock has no grid time to keep: start past every slot it
    // gave out, so a stale slot counts as due.
    _now = (_now ~/ _unitsPerSecond + 2) * _unitsPerSecond;
    _runFrom(_now, _finest());
    if (SchedulerBinding.instance.framesEnabled) _pulse(_now);
  }

  /// Moves a running clock to a finer interval at once when demand needs
  /// one, on the same grid: the next pulse is the first point of the finer
  /// grid after the latest pulse, counted from now.
  void retime() {
    if (_timer == null || _live.isEmpty) return;
    final period = _finest();
    if (period < _period) _runFrom(_now, period);
  }

  int _finest() => _live.map((t) => t._interval).reduce(math.min);

  /// Pulses every [period] units from the first grid point after [at].
  void _runFrom(int at, int period) {
    _timer?.cancel();
    _period = period;
    final first = (at ~/ period + 1) * period;
    void periodic() => _timer = Timer.periodic(
      _span(period),
      (timer) => _pulse(first + timer.tick * period),
    );

    if (first - at == period) {
      _timer = Timer.periodic(
        _span(period),
        (timer) => _pulse(at + timer.tick * period),
      );
      return;
    }
    _timer = Timer(_span(first - at), () {
      periodic();
      _pulse(first);
    });
  }

  void _pulse(int now) {
    _now = now;
    final tickers = _live.toList();
    if (!SchedulerBinding.instance.framesEnabled) {
      // In the background: every waiter goes to Flutter, which runs it on
      // the frame that resumes the app; its next wait restarts the clock.
      for (final ticker in tickers) {
        ticker._release();
      }
      _stop();
      return;
    }
    for (final ticker in tickers) {
      ticker._pulse(now, _period);
    }
    if (_timer == null || _live.isEmpty) return;
    final period = _finest();
    if (period != _period) _runFrom(now, period);
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// A [Ticker] that, while paced by [fps], asks for frames only on its own
/// slots of the shared [_FrameClock] instead of on every vsync.
///
/// Elapsed time still comes from the vsync timestamps of the frames it runs
/// on. Without a limit (null or 120) it is a stock ticker.
class _ClockedTicker extends Ticker {
  _ClockedTicker(super.onTick, {required this.wantsTick, super.debugLabel});

  /// Asked on a due slot before a frame is requested.
  final bool Function() wantsTick;

  int? _fps;

  /// Whether a paced tick waits for its slot.
  bool _waiting = false;

  /// Grid time of this ticker's next slot; `null` is due on the next pulse.
  int? _due;

  /// Whether the clock counts this ticker as demand.
  bool _live = false;

  int get _interval => _unitsPerSecond ~/ _fps!;

  /// The frame limit; null or 120 runs at the display rate. A change applies
  /// to the running ticker; a faster limit takes effect within its own
  /// interval.
  set fps(int? value) {
    final next = value == null || value >= _unitsPerSecond ? null : value;
    if (next == _fps) return;
    _fps = next;
    _due = null;
    _syncDemand();
    if (next == null) {
      _release();
    } else if (_live) {
      _FrameClock.instance.retime();
    }
  }

  @override
  bool get scheduled => super.scheduled || _waiting;

  @override
  void scheduleTick({bool rescheduling = false}) {
    if (_fps == null) {
      super.scheduleTick(rescheduling: rescheduling);
      return;
    }
    assert(!scheduled);
    _waiting = true;
    _syncDemand();
    _FrameClock.instance.wake();
  }

  @override
  void unscheduleTick() {
    // Cleared first: the base class reads [scheduled] to find its frame
    // callback.
    _waiting = false;
    super.unscheduleTick();
    _syncDemand();
  }

  /// Hands this ticker to Flutter when its slot is due on the pulse at grid
  /// time [now], then moves its slot to the next one of its own grid after
  /// [now]. Missed slots are skipped; half a [period] of tolerance keeps a
  /// slot from slipping a whole pulse.
  void _pulse(int now, int period) {
    if (!_waiting) return;
    final reach = now + period ~/ 2;
    final due = _due;
    if (due != null && due > reach) return;
    if (!wantsTick()) return;
    _due = (reach ~/ _interval + 1) * _interval;
    _release();
  }

  void _release() {
    if (!_waiting) return;
    _waiting = false;
    if (shouldScheduleTick) super.scheduleTick();
  }

  void _syncDemand() {
    final live = _fps != null && isActive && !muted;
    if (live == _live) return;
    _live = live;
    _FrameClock.instance.track(this, live: live);
  }
}

/// Provides one [Ticker] that can run below the display rate and pause while
/// its widget is scrolled out of view.
///
/// A drop-in for Flutter's [SingleTickerProviderStateMixin] (one ticker per
/// State, muted by [TickerMode]; ticker creation, muting and disposal follow
/// `packages/flutter/lib/src/widgets/ticker_provider.dart` of Flutter
/// 3.38.9). [TickerMode] is read through the host's `TickerModeSource`
/// (`Engine.initialize(tickerMode:)`), which may also apply 3.50's
/// `forceFrames`; on a bare mount without one, [TickerMode] is not observed:
///
/// * [tickerFps] paces the ticker to 10, 12, 15, 20, 30 or 60 frames per
///   second on a clock shared by every paced ticker, so tickers due together
///   share one frame; `null` or 120 (or any other value) is the display
///   rate. Elapsed time still comes from vsync, so durations are unchanged.
/// * [pauseOffscreen] mutes the ticker while the widget is outside any
///   ancestor scrollable's viewport. Visibility is re-checked after frames
///   the app draws anyway, so scrolling and layout changes both count, and
///   the ticker resumes where its elapsed time puts it.
/// * [tickerHeld] mutes the ticker until released, keeping its elapsed time.
/// * [wantsTick] is asked on each due slot of a paced ticker before it
///   requests a frame; return false to skip that slot.
@optionalTypeArgs
mixin ClockedTickerProviderStateMixin<T extends StatefulWidget> on State<T>
    implements TickerProvider {
  _ClockedTicker? _ticker;
  int? _fps;
  bool _pauseOffscreen = false;

  /// Whether the last visibility check found the widget out of view; it
  /// starts visible.
  bool _offscreen = false;

  ValueListenable<Object>? _tickerModeNotifier;

  /// Whether the governing [TickerMode] enables ticking, as last applied.
  bool _tickerModeEnabled = true;

  /// Ancestor scrollables the widget is drawn inside; `null` until the next
  /// visibility check looks them up again.
  List<ScrollableState>? _scrollables;
  bool _checkPending = false;

  /// The frame limit of the ticker; `null` is the display rate.
  int? get tickerFps => _fps;
  set tickerFps(int? value) {
    _fps = frameLimitOf(value);
    _ticker?.fps = _fps;
  }

  /// Whether the ticker pauses while the widget is out of view.
  bool get pauseOffscreen => _pauseOffscreen;
  set pauseOffscreen(bool value) {
    if (value == _pauseOffscreen) return;
    _pauseOffscreen = value;
    _offscreen = false;
    _updateTicker();
    _watchVisibility();
  }

  /// Whether the ticker is held: muted, so it requests no frames, while its
  /// elapsed time runs on and is read again on release.
  bool get tickerHeld => _held;
  bool _held = false;
  set tickerHeld(bool value) {
    if (value == _held) return;
    _held = value;
    _updateTicker();
  }

  /// Whether a paced ticker requests a frame on its due slot.
  @protected
  bool get wantsTick => true;

  @override
  Ticker createTicker(TickerCallback onTick) {
    assert(() {
      if (_ticker == null) return true;
      throw FlutterError.fromParts(<DiagnosticsNode>[
        ErrorSummary(
          '$runtimeType is a ClockedTickerProviderStateMixin but multiple '
          'tickers were created.',
        ),
        ErrorDescription(
          'A ClockedTickerProviderStateMixin can only be used as a '
          'TickerProvider once.',
        ),
      ]);
    }());
    _ticker = _ClockedTicker(
      onTick,
      wantsTick: () => wantsTick,
      debugLabel: kDebugMode ? 'created by ${describeIdentity(this)}' : null,
    )..fps = _fps;
    _updateTickerModeNotifier();
    _updateTicker();
    _watchVisibility();
    return _ticker!;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollables = null;
    _watchVisibility();
  }

  @override
  void activate() {
    super.activate();
    // We may have a new TickerMode ancestor and new scrollables. The
    // TickerMode notifier is looked up without a dependency, so this is
    // where a move under another TickerMode is picked up.
    _updateTickerModeNotifier();
    _updateTicker();
    _scrollables = null;
    _watchVisibility();
  }

  @override
  void dispose() {
    assert(() {
      if (_ticker == null || !_ticker!.isActive) return true;
      throw FlutterError.fromParts(<DiagnosticsNode>[
        ErrorSummary('$this was disposed with an active Ticker.'),
        ErrorHint(
          'Dispose the AnimationController before calling super.dispose().',
        ),
        _ticker!.describeForError('The offending ticker was'),
      ]);
    }());
    _tickerModeNotifier?.removeListener(_onTickerMode);
    _tickerModeNotifier = null;
    super.dispose();
  }

  void _onTickerMode() {
    _updateTicker();
    _watchVisibility();
  }

  void _updateTicker() {
    final ticker = _ticker;
    if (ticker == null) return;
    final notifier = _tickerModeNotifier;
    final source = TickerModeSourceRegistry.current;
    if (notifier != null && source != null) {
      _tickerModeEnabled = source.apply(notifier.value, ticker);
    }
    ticker.muted =
        !_tickerModeEnabled || (_pauseOffscreen && _offscreen) || _held;
  }

  void _updateTickerModeNotifier() {
    final source = TickerModeSourceRegistry.current;
    if (source == null) return;
    final notifier = source.notifierOf(context);
    if (notifier == _tickerModeNotifier) return;
    _tickerModeNotifier?.removeListener(_onTickerMode);
    notifier.addListener(_onTickerMode);
    _tickerModeNotifier = notifier;
  }

  bool get _watching =>
      _ticker != null && _pauseOffscreen && _tickerModeEnabled;

  /// Checks visibility after the next frame and after every frame from then
  /// on while watching, one check per frame. It never requests a frame:
  /// while nothing draws, nothing moves.
  void _watchVisibility() {
    if (_checkPending || !_watching) return;
    _checkPending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _checkPending = false;
      if (!mounted || !_watching) return;
      final own = context.findRenderObject();
      final scrollables = _scrollables ??= scrollablesDrawnAround(
        own,
        findAncestorScrollables(context),
      );
      // Without a viewport nothing can hide the widget: stop checking until
      // it moves to another place.
      final offscreen =
          scrollables.isNotEmpty && !isVisibleInViewports(own, scrollables);
      if (offscreen != _offscreen) {
        _offscreen = offscreen;
        _updateTicker();
      }
      if (scrollables.isNotEmpty) _watchVisibility();
    });
  }
}
