import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/sdui_engine.dart';
import 'package:sdui_engine/src/runtime/motion/ticker_mode_source_registry.dart';

import '../../../support/test_ticker_mode_source.dart';

/// Frames drawn so far (a persistent callback counts every drawn frame).
int _frames = 0;
bool _counting = false;

void _countFrames(WidgetTester tester) {
  if (_counting) return;
  _counting = true;
  tester.binding.addPersistentFrameCallback((_) => _frames++);
}

/// Steps fake time 1 ms at a time for [span]; returns the frames drawn.
Future<int> _step(WidgetTester tester, Duration span) async {
  final before = _frames;
  for (var ms = 0; ms < span.inMilliseconds; ms++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
  return _frames - before;
}

class _Probe extends StatefulWidget {
  const _Probe({
    super.key,
    this.fps,
    this.duration = const Duration(seconds: 1),
    this.repeat = true,
    this.autostart = true,
    this.wants,
    this.onTick,
  });

  final int? fps;
  final Duration duration;
  final bool repeat;
  final bool autostart;
  final bool Function()? wants;
  final void Function(_ProbeState state)? onTick;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> with ClockedTickerProviderStateMixin {
  late final AnimationController controller;

  /// Raw (system) timestamps of the frames this ticker ran on.
  final stamps = <Duration>[];

  /// Controller values at those frames.
  final values = <double>[];
  late final Duration startStamp;

  @override
  void initState() {
    super.initState();
    tickerFps = widget.fps;
    startStamp = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    controller = AnimationController(vsync: this, duration: widget.duration)
      ..addListener(() {
        stamps.add(SchedulerBinding.instance.currentSystemFrameTimeStamp);
        values.add(controller.value);
        widget.onTick?.call(this);
      });
    if (widget.autostart) start();
  }

  void start() => widget.repeat ? controller.repeat() : controller.forward();

  @override
  bool get wantsTick => widget.wants?.call() ?? true;

  @override
  void didUpdateWidget(_Probe oldWidget) {
    super.didUpdateWidget(oldWidget);
    tickerFps = widget.fps;
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  /// Frames this ticker ran on after [from].
  int ticksSince(Duration from) => stamps.where((s) => s > from).toSet().length;

  @override
  Widget build(BuildContext context) => const SizedBox(width: 10, height: 10);
}

Widget _row(List<Widget> children) => Directionality(
  textDirection: TextDirection.ltr,
  child: Row(children: children),
);

_ProbeState _state(WidgetTester tester, Key key) =>
    tester.state<_ProbeState>(find.byKey(key));

/// Fake time now, on the scale of the frame timestamps the test binding
/// hands out.
Duration _now(WidgetTester tester) =>
    Duration(microseconds: tester.binding.clock.now().microsecondsSinceEpoch);

void main() {
  setUp(() => _frames = 0);

  group('frame clock pacing', () {
    testWidgets('H1: 10 하나는 초당 10틱·10프레임', (tester) async {
      _countFrames(tester);
      const a = Key('a');
      await tester.pumpWidget(_row(const [_Probe(key: a, fps: 10)]));
      await _step(tester, const Duration(milliseconds: 200));
      final from = _now(tester);
      final frames = await _step(tester, const Duration(seconds: 1));
      expect(frames, 10);
      expect(_state(tester, a).ticksSince(from), 10);
    });

    Future<void> mixed(
      WidgetTester tester,
      int slow,
      int fast, {
      required int frames,
      required int slowTicks,
      required int fastTicks,
    }) async {
      _countFrames(tester);
      const a = Key('slow');
      const b = Key('fast');
      await tester.pumpWidget(
        _row([_Probe(key: a, fps: slow), _Probe(key: b, fps: fast)]),
      );
      await _step(tester, const Duration(milliseconds: 200));
      final from = _now(tester);
      final drawn = await _step(tester, const Duration(seconds: 1));
      final s = _state(tester, a);
      final f = _state(tester, b);
      expect(drawn, inInclusiveRange(frames - 1, frames));
      expect(
        s.ticksSince(from),
        inInclusiveRange(slowTicks - 1, slowTicks + 1),
      );
      expect(f.ticksSince(from), inInclusiveRange(fastTicks - 1, fastTicks));
      // Every slow tick rides a frame the fast node ticks on too.
      final fastStamps = f.stamps.toSet();
      expect(
        s.stamps.where((t) => t > from).every(fastStamps.contains),
        isTrue,
      );
    }

    testWidgets('H2: 10 + 20은 20프레임에 함께 탄다', (tester) async {
      await mixed(tester, 10, 20, frames: 20, slowTicks: 10, fastTicks: 20);
    });

    testWidgets('H3: 15 + 20은 20프레임, 15는 평균 15틱', (tester) async {
      await mixed(tester, 15, 20, frames: 20, slowTicks: 15, fastTicks: 20);
    });

    testWidgets('H4: 20 + 30은 30프레임', (tester) async {
      await mixed(tester, 20, 30, frames: 30, slowTicks: 20, fastTicks: 30);
    });

    testWidgets('H5: 20 + 60은 60프레임', (tester) async {
      await mixed(tester, 20, 60, frames: 60, slowTicks: 20, fastTicks: 60);
    });

    testWidgets('H6: fps null·120은 매 프레임 vsync로 돈다', (tester) async {
      const a = Key('a');
      const b = Key('b');
      await tester.pumpWidget(
        _row(const [_Probe(key: a), _Probe(key: b, fps: 120)]),
      );
      final from = _now(tester);
      for (var i = 0; i < 10; i++) {
        expect(tester.binding.hasScheduledFrame, isTrue);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(_state(tester, a).ticksSince(from), 10);
      expect(_state(tester, b).ticksSince(from), 10);
    });

    testWidgets('H7: 값은 vsync 경과 시간을 따른다', (tester) async {
      const a = Key('a');
      await tester.pumpWidget(
        _row(const [_Probe(key: a, fps: 10, repeat: false)]),
      );
      await _step(tester, const Duration(milliseconds: 650));
      final s = _state(tester, a);
      expect(s.stamps, isNotEmpty);
      for (var i = 0; i < s.stamps.length; i++) {
        final elapsed = s.stamps[i] - s.startStamp;
        expect(s.values[i], closeTo(elapsed.inMicroseconds / 1e6, 1e-9));
      }
    });

    testWidgets('H8: 기다리는 중 멈추면 더 틱하지 않고 프레임도 없다', (tester) async {
      _countFrames(tester);
      const a = Key('a');
      await tester.pumpWidget(_row(const [_Probe(key: a, fps: 10)]));
      await _step(tester, const Duration(milliseconds: 150));
      final s = _state(tester, a);
      s.controller.stop();
      final ticks = s.stamps.length;
      expect(await _step(tester, const Duration(seconds: 1)), 0);
      expect(s.stamps.length, ticks);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('H9: 같은 프레임의 다른 노드 틱이 멈추게 해도 안전하다', (tester) async {
      const a = Key('a');
      final bKey = GlobalKey<_ProbeState>();
      await tester.pumpWidget(
        _row([
          _Probe(
            key: a,
            fps: 10,
            onTick: (s) {
              if (s.stamps.length == 3) bKey.currentState!.controller.stop();
            },
          ),
          _Probe(key: bKey, fps: 10),
        ]),
      );
      await _step(tester, const Duration(milliseconds: 350));
      final ticks = bKey.currentState!.stamps.length;
      await _step(tester, const Duration(milliseconds: 500));
      expect(bKey.currentState!.stamps.length, ticks);
      expect(_state(tester, a).stamps.length, greaterThan(6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('H10: 자기 틱 안에서 다시 시작해도 속도를 지킨다', (tester) async {
      _countFrames(tester);
      final key = GlobalKey<_ProbeState>();
      await tester.pumpWidget(
        _row([
          _Probe(
            key: key,
            fps: 10,
            repeat: false,
            duration: const Duration(milliseconds: 250),
          ),
        ]),
      );
      key.currentState!.controller.addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          key.currentState!.controller.forward(from: 0);
        }
      });
      await _step(tester, const Duration(milliseconds: 200));
      final from = _now(tester);
      final frames = await _step(tester, const Duration(seconds: 1));
      expect(frames, 10);
      expect(key.currentState!.ticksSince(from), 10);
    });

    testWidgets('H11: 백그라운드에서는 프레임이 없고 돌아오면 이어 돈다', (tester) async {
      _countFrames(tester);
      const a = Key('a');
      await tester.pumpWidget(
        _row(const [
          _Probe(
            key: a,
            fps: 10,
            repeat: false,
            duration: Duration(seconds: 10),
          ),
        ]),
      );
      await _step(tester, const Duration(milliseconds: 250));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(await _step(tester, const Duration(seconds: 1)), 0);

      final s = _state(tester, a);
      final ticks = s.stamps.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      // One tick on the resuming frame, reading the whole gap from vsync.
      expect(s.stamps.length, ticks + 1);
      final elapsed = s.stamps.last - s.startStamp;
      expect(s.values.last, closeTo(elapsed.inMicroseconds / 1e7, 1e-9));
      expect(elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 1250)));

      final from = _now(tester);
      await _step(tester, const Duration(seconds: 1));
      expect(s.ticksSince(from), inInclusiveRange(9, 11));
    });

    testWidgets('H12: wantsTick이 false면 그 슬롯에 프레임을 청하지 않는다', (tester) async {
      _countFrames(tester);
      var wants = false;
      const a = Key('a');
      await tester.pumpWidget(
        _row([_Probe(key: a, fps: 10, wants: () => wants)]),
      );
      expect(await _step(tester, const Duration(seconds: 1)), 0);
      wants = true;
      final from = _now(tester);
      await _step(tester, const Duration(milliseconds: 101));
      expect(_state(tester, a).ticksSince(from), 1);
    });

    group('TickerMode는 host가 주입한 계약으로 읽는다 (R11)', () {
      tearDown(TickerModeSourceRegistry.reset);

      Widget host(bool enabled, {bool forceFrames = false}) => TickerMode(
        enabled: enabled,
        forceFrames: forceFrames,
        child: _row(const [_Probe(key: Key('a'), fps: 10)]),
      );

      testWidgets('H13/T1: 주입한 계약이 꺼짐을 알리면 틱·프레임이 없고 켜지면 이어 돈다', (
        tester,
      ) async {
        final source = _RecordingSource();
        TickerModeSourceRegistry.install(source);
        _countFrames(tester);
        const a = Key('a');
        await tester.pumpWidget(host(false));
        expect(await _step(tester, const Duration(seconds: 1)), 0);
        expect(_state(tester, a).stamps, isEmpty);
        await tester.pumpWidget(host(true));
        final from = _now(tester);
        await _step(tester, const Duration(seconds: 1));
        expect(_state(tester, a).ticksSince(from), inInclusiveRange(9, 11));
        // Both values reached the ticker through the contract.
        expect(source.applied, containsAllInOrder([false, true]));
      });

      testWidgets('T2: 계약은 엔진의 ticker를 받아 forceFrames를 반영할 수 있다', (
        tester,
      ) async {
        final source = _RecordingSource();
        TickerModeSourceRegistry.install(source);
        await tester.pumpWidget(host(false, forceFrames: true));
        expect(source.ticker?.forceFrames, isTrue);
      });

      testWidgets('T5: GlobalKey로 다른 TickerMode 아래로 옮기면 새 TickerMode를 따른다', (
        tester,
      ) async {
        TickerModeSourceRegistry.install(const TestTickerModeSource());
        final key = GlobalKey<_ProbeState>();
        Widget moved({required bool left}) => Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              TickerMode(
                enabled: true,
                child: left ? _Probe(key: key, fps: 10) : const SizedBox(),
              ),
              TickerMode(
                enabled: false,
                child: left ? const SizedBox() : _Probe(key: key, fps: 10),
              ),
            ],
          ),
        );
        await tester.pumpWidget(moved(left: true));
        await _step(tester, const Duration(milliseconds: 300));
        expect(key.currentState!.stamps, isNotEmpty);

        await tester.pumpWidget(moved(left: false));
        final from = _now(tester);
        await _step(tester, const Duration(seconds: 1));
        expect(key.currentState!.ticksSince(from), 0);
      });

      testWidgets('T6: forceFrames ticker도 백그라운드에서 자기 fps를 넘지 않는다', (
        tester,
      ) async {
        TickerModeSourceRegistry.install(const TestTickerModeSource());
        const a = Key('a');
        await tester.pumpWidget(
          TickerMode(
            enabled: true,
            forceFrames: true,
            child: _row(const [_Probe(key: a, fps: 10)]),
          ),
        );
        await _step(tester, const Duration(milliseconds: 250));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        final from = _now(tester);
        await _step(tester, const Duration(seconds: 1));
        expect(_state(tester, a).ticksSince(from), lessThanOrEqualTo(11));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });

      testWidgets('T3: 계약이 없는 bare mount는 TickerMode를 따르지 않는다', (tester) async {
        const a = Key('a');
        await tester.pumpWidget(host(false));
        final from = _now(tester);
        await _step(tester, const Duration(seconds: 1));
        expect(_state(tester, a).ticksSince(from), inInclusiveRange(9, 11));
      });
    });

    testWidgets('H14: 실행 중 fps를 바꾸면 컨트롤러를 다시 시작하지 않고 따른다', (tester) async {
      _countFrames(tester);
      const a = Key('a');
      Future<void> set(int? fps) =>
          tester.pumpWidget(_row([_Probe(key: a, fps: fps)]));

      await set(10);
      var from = _now(tester);
      await _step(tester, const Duration(seconds: 1));
      expect(_state(tester, a).ticksSince(from), inInclusiveRange(9, 11));

      await set(null);
      from = _now(tester);
      await _step(tester, const Duration(milliseconds: 100));
      expect(_state(tester, a).ticksSince(from), greaterThan(90));

      await set(10);
      from = _now(tester);
      await _step(tester, const Duration(seconds: 1));
      expect(_state(tester, a).ticksSince(from), inInclusiveRange(9, 11));

      await set(30);
      await _step(tester, const Duration(milliseconds: 100));
      from = _now(tester);
      await _step(tester, const Duration(seconds: 1));
      expect(_state(tester, a).ticksSince(from), inInclusiveRange(29, 31));

      // One run throughout: every value is its elapsed time on the loop.
      final s = _state(tester, a);
      for (var i = 0; i < s.stamps.length; i++) {
        final elapsed = (s.stamps[i] - s.startStamp).inMicroseconds / 1e6;
        expect(s.values[i], closeTo(elapsed % 1, 1e-6));
      }
    });

    testWidgets('H14b: 혼자 도는 ticker가 10→60으로 빨라지면 새 간격 안에 따른다', (tester) async {
      const a = Key('a');
      await tester.pumpWidget(_row(const [_Probe(key: a, fps: 10)]));
      await _step(tester, const Duration(milliseconds: 230));
      final s = _state(tester, a);
      // 30 ms past its last slot: the old timer would wait 70 ms more.
      final last = s.stamps.last;
      expect(
        _now(tester) - last,
        greaterThanOrEqualTo(const Duration(milliseconds: 20)),
      );

      await tester.pumpWidget(_row(const [_Probe(key: a, fps: 60)]));
      final from = _now(tester);
      await _step(tester, const Duration(milliseconds: 18));
      expect(s.ticksSince(from), greaterThanOrEqualTo(1));
      final settled = _now(tester);
      await _step(tester, const Duration(milliseconds: 500));
      expect(s.ticksSince(settled), inInclusiveRange(29, 31));
    });

    testWidgets('H15: Timer에서 시작해도 첫 틱은 한 펄스 안에 온다', (tester) async {
      final key = GlobalKey<_ProbeState>();
      await tester.pumpWidget(
        _row([_Probe(key: key, fps: 10, autostart: false)]),
      );
      late Duration started;
      Timer(const Duration(milliseconds: 37), () {
        started = _now(tester);
        key.currentState!.start();
      });
      await _step(tester, const Duration(milliseconds: 140));
      final s = key.currentState!;
      expect(s.stamps, isNotEmpty);
      expect(
        s.stamps.first - started,
        lessThanOrEqualTo(const Duration(milliseconds: 100)),
      );
    });
  });

  testWidgets('A1: State 하나에 ticker는 하나만 만든다', (tester) async {
    await tester.pumpWidget(const _TwoTickers());
    expect(tester.takeException(), isA<FlutterError>());
  });
}

/// The test host source, recording what passes through the contract.
final class _RecordingSource implements TickerModeSource {
  final applied = <bool>[];
  Ticker? ticker;

  @override
  ValueListenable<Object> notifierOf(BuildContext context) =>
      const TestTickerModeSource().notifierOf(context);

  @override
  bool apply(Object mode, Ticker ticker) {
    this.ticker = ticker;
    final enabled = const TestTickerModeSource().apply(mode, ticker);
    applied.add(enabled);
    return enabled;
  }
}

class _TwoTickers extends StatefulWidget {
  const _TwoTickers();

  @override
  State<_TwoTickers> createState() => _TwoTickersState();
}

class _TwoTickersState extends State<_TwoTickers>
    with ClockedTickerProviderStateMixin {
  @override
  void initState() {
    super.initState();
    createTicker((_) {});
    createTicker((_) {});
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}
