import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/log/engine_log.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/runtime/wrapper/motion.dart';
import 'package:sdui_engine/src/runtime/wrapper/presence.dart';

/// Frame limits and offscreen pause of `_motion` layers (spec
/// motion-frame-clock R3, R5–R7).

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

/// Shows progress t as opacity; schedule options come from the params.
class _Probe extends Motion {
  const _Probe();

  @override
  String get type => 'probe';

  @override
  MotionPlan plan(MotionParams params) => MotionPlan.from(
    params,
    duration: const Duration(seconds: 1),
    curve: Curves.linear,
  );

  @override
  Widget frame(BuildContext context, double t, Widget child, MotionParams p) =>
      Opacity(opacity: t, child: child);
}

double _t(WidgetTester tester) =>
    tester.widget<Opacity>(find.byType(Opacity)).opacity;

Widget _layer(
  Map<String, Object?> params, {
  Key? key,
  MotionPhase phase = MotionPhase.enter,
}) => MotionWrapper(
  key: key,
  motion: const _Probe(),
  params: MotionParams({'start': 'mount', ...params}),
  phase: phase,
  child: const SizedBox(width: 10, height: 10),
);

/// [child] at [top] inside a 300 px scroll viewport.
Widget _scroll(Widget child, {ScrollController? controller, double top = 0}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 100,
          height: 300,
          child: SingleChildScrollView(
            controller: controller,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(height: top),
                child,
                const SizedBox(height: 2000),
              ],
            ),
          ),
        ),
      ),
    );

Widget _plain(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: child);

void main() {
  setUp(() => _frames = 0);

  group('_motion offscreen pause', () {
    testWidgets('V1: 끝없는 반복은 스크롤로 밖에 나가면 쉬고, 돌아오면 경과 시간 위상에서 잇는다', (
      tester,
    ) async {
      _countFrames(tester);
      final scroll = ScrollController();
      await tester.pumpWidget(
        _scroll(_layer({'repeat': true, 'fps': 120}), controller: scroll),
      );
      await tester.pump(const Duration(milliseconds: 100));
      scroll.jumpTo(1000);
      await tester.pump();
      // The frame its last tick already asked for.
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 500)), 0);

      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(_t(tester), closeTo(0.616, 1e-6));
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('V2: 스크롤 없이 레이아웃만 바뀌어 밖으로 나가도 쉬고, 돌아오면 잇는다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_scroll(_layer({'repeat': true, 'fps': 120})));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(
        _scroll(_layer({'repeat': true, 'fps': 120}), top: 1000),
      );
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 500)), 0);

      await tester.pumpWidget(_scroll(_layer({'repeat': true, 'fps': 120})));
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('V3: 한 번 도는 모션은 밖에서도 끝까지 간다', (tester) async {
      final scroll = ScrollController();
      await tester.pumpWidget(_scroll(_layer({}), controller: scroll));
      await tester.pump(const Duration(milliseconds: 200));
      scroll.jumpTo(1000);
      await tester.pump();
      await _step(tester, const Duration(milliseconds: 850));
      expect(_t(tester), 1);
    });

    testWidgets('V4: 조상 스크롤이 없으면 쉬지 않는다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(
        _plain(
          Transform.translate(
            offset: const Offset(-5000, 0),
            child: _layer({'repeat': true, 'fps': 120}),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('V5: 화면 밖 스크롤 자리에서 스크롤 밖으로 옮기면 다시 돈다', (tester) async {
      _countFrames(tester);
      final key = GlobalKey();
      await tester.pumpWidget(
        _scroll(_layer({'repeat': true, 'fps': 120}, key: key), top: 1000),
      );
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 200)), 0);

      await tester.pumpWidget(
        _plain(_layer({'repeat': true, 'fps': 120}, key: key)),
      );
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });
  });

  group('_motion fps', () {
    testWidgets('M1: fps가 없는 끝없는 반복은 초당 20프레임', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true})));
      await _step(tester, const Duration(milliseconds: 200));
      expect(await _step(tester, const Duration(seconds: 1)), 20);
    });

    testWidgets('M1b: repeat_delay가 있는 끝없는 반복도 fps가 없으면 초당 20프레임', (
      tester,
    ) async {
      _countFrames(tester);
      await tester.pumpWidget(
        _plain(_layer({'repeat': true, 'repeat_delay': 1})),
      );
      await _step(tester, const Duration(milliseconds: 200));
      expect(
        await _step(tester, const Duration(seconds: 1)),
        inInclusiveRange(19, 21),
      );
    });

    testWidgets('M1c: 끝없는 반복에 fps 60을 쓰면 초당 60프레임', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true, 'fps': 60})));
      await _step(tester, const Duration(milliseconds: 200));
      expect(await _step(tester, const Duration(seconds: 1)), 60);
    });

    testWidgets('M1d: 끝없는 반복에 fps 120을 쓰면 화면 주사율로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true, 'fps': 120})));
      await tester.pump(const Duration(milliseconds: 100));
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('M1e: fps가 없는 한 번 도는 모션은 화면 주사율로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({})));
      await tester.pump(const Duration(milliseconds: 100));
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('M1f: fps가 없는 횟수 반복은 화면 주사율로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': 3})));
      await tester.pump(const Duration(milliseconds: 100));
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('M2: fps 10이면 초당 10프레임', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true, 'fps': 10})));
      await _step(tester, const Duration(milliseconds: 200));
      expect(await _step(tester, const Duration(seconds: 1)), 10);
    });

    testWidgets('M3: 횟수가 있는 반복은 밖에서도 쉬지 않는다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_scroll(_layer({'repeat': 3}), top: 1000));
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('M4: both 퇴장은 끝없는 입장의 정책을 잇지 않고 밖에서도 화면 주사율로 끝까지 간다', (
      tester,
    ) async {
      _countFrames(tester);
      Widget host({double top = 0}) => _scroll(
        _layer({'repeat': true, 'fps': 10}, phase: MotionPhase.both),
        top: top,
      );
      await tester.pumpWidget(host());
      await _step(tester, const Duration(milliseconds: 250));
      await tester.pumpWidget(host(top: 1000));
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 300)), 0);

      final member = tester.state(find.byType(MotionWrapper)) as PresenceMember;
      final length = member.playExit();
      expect(length, greaterThan(Duration.zero));
      final frames = await _step(tester, length + const Duration(seconds: 1));
      expect(_t(tester), 0);
      // An exit ignores the frame limit (Presence removes the child on its
      // own display-rate deadline): a frame every millisecond of the run.
      expect(frames, greaterThanOrEqualTo(length.inMilliseconds - 1));
    });

    testWidgets('M5: 템플릿 갱신으로 fps가 바뀌면 그 값으로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true, 'fps': 10})));
      await _step(tester, const Duration(milliseconds: 200));
      await tester.pumpWidget(_plain(_layer({'repeat': true, 'fps': 30})));
      await _step(tester, const Duration(milliseconds: 100));
      expect(
        await _step(tester, const Duration(seconds: 1)),
        inInclusiveRange(29, 31),
      );
    });

    testWidgets('M5b: 템플릿 갱신으로 끝없는 반복이 횟수 반복이 되면 그 횟수로 끝난다', (tester) async {
      _countFrames(tester);
      Widget layer(Object repeat) => _plain(
        _layer({'repeat': repeat, 'duration': 100, 'repeat_delay': 50}),
      );
      await tester.pumpWidget(layer(true));
      await _step(tester, const Duration(milliseconds: 230));
      await tester.pumpWidget(layer(2));
      // Two legs take 250 ms; a restarted run is well over by now.
      await _step(tester, const Duration(seconds: 1));
      expect(await _step(tester, const Duration(seconds: 1)), 0);
      expect(_t(tester), 1);
    });

    testWidgets('M6: 낮은 fps에서도 repeat_delay 주기를 지킨다', (tester) async {
      await tester.pumpWidget(
        _plain(
          _layer({
            'repeat': 4,
            'fps': 10,
            'duration': 250,
            'repeat_delay': 100,
          }),
        ),
      );
      final starts = <int>[0];
      var last = _t(tester);
      for (var ms = 1; ms <= 1300; ms++) {
        await tester.pump(const Duration(milliseconds: 1));
        final t = _t(tester);
        if (last == 1 && t < 1) starts.add(ms);
        last = t;
      }
      expect(starts, hasLength(4));
      for (var i = 1; i < starts.length; i++) {
        expect(starts[i] - starts[i - 1], inInclusiveRange(345, 360));
      }
    });

    testWidgets('M6b: 늦게 본 끝이 repeat_delay보다 길면 남는 시간을 다음 레그로 넘긴다', (
      tester,
    ) async {
      await tester.pumpWidget(
        _plain(
          _layer({'repeat': 4, 'fps': 10, 'duration': 250, 'repeat_delay': 20}),
        ),
      );
      // Each leg's start, read back from the value on its first frame.
      final starts = <double>[0];
      var last = _t(tester);
      for (var ms = 1; ms <= 1200; ms++) {
        await tester.pump(const Duration(milliseconds: 1));
        final t = _t(tester);
        if (t < last) starts.add(ms - t * 250);
        last = t;
      }
      expect(starts, hasLength(4));
      for (var i = 1; i < starts.length; i++) {
        expect(starts[i] - starts[i - 1], closeTo(270, 3));
      }
    });

    // A paced tick that lands a whole leg (or more) late: at 10 fps a 30 ms
    // leg with a 20 ms delay has a 50 ms period, so each 100 ms tick skips
    // two legs. 6 legs end at 5 × 50 + 30 = 280 ms.
    for (final reverse in [false, true]) {
      testWidgets('M6c: 한 틱이 레그 여럿을 건너뛰어도 멈추지 않고 모든 레그를 돌아 제때 끝난다 '
          '(reverse: $reverse)', (tester) async {
        _countFrames(tester);
        await tester.pumpWidget(
          _plain(
            _layer({
              'repeat': 6,
              'reverse': reverse,
              'fps': 10,
              'duration': 30,
              'repeat_delay': 20,
            }),
          ),
        );
        var lastFrame = 0;
        for (var ms = 1; ms <= 1000; ms++) {
          final before = _frames;
          await tester.pump(const Duration(milliseconds: 1));
          if (_frames != before) lastFrame = ms;
        }
        expect(tester.takeException(), isNull);
        // Ends on the first pulse at or after 280 ms.
        expect(lastFrame, inInclusiveRange(280, 381));
        // The sixth leg (index 5) runs backwards when reversing.
        expect(_t(tester), reverse ? 0 : 1);
        expect(tester.hasRunningAnimations, isFalse);
      });
    }

    testWidgets('M6d: 끝없는 reverse 반복이 한 틱에 레그 여럿을 건너뛰어도 동기 재진입 없이 계속 돈다', (
      tester,
    ) async {
      _countFrames(tester);
      await tester.pumpWidget(
        _plain(
          _layer({
            'repeat': true,
            'reverse': true,
            'fps': 10,
            'duration': 30,
            'repeat_delay': 20,
          }),
        ),
      );
      await _step(tester, const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(await _step(tester, const Duration(seconds: 1)), 10);
    });

    testWidgets('M6e: 다른 페이싱 티커가 허브를 계속 돌려도 repeat_delay 주기가 밀리지 않는다', (
      tester,
    ) async {
      const probe = Key('probe');
      await tester.pumpWidget(
        _plain(
          Column(
            children: [
              _layer({'repeat': true, 'fps': 10}),
              _layer({
                'repeat': 6,
                'fps': 10,
                'duration': 250,
                'repeat_delay': 100,
              }, key: probe),
            ],
          ),
        ),
      );
      double t() => tester
          .widget<Opacity>(
            find.descendant(
              of: find.byKey(probe),
              matching: find.byType(Opacity),
            ),
          )
          .opacity;
      // Each leg's start, read back from the value on its first frame.
      final starts = <double>[0];
      var last = t();
      for (var ms = 1; ms <= 2100; ms++) {
        await tester.pump(const Duration(milliseconds: 1));
        final now = t();
        if (now < last) starts.add(ms - now * 250);
        last = now;
      }
      expect(starts, hasLength(6));
      for (var i = 1; i < starts.length; i++) {
        expect(starts[i] - starts[i - 1], closeTo(350, 3));
      }
      expect(starts.last - starts.first, closeTo(5 * 350, 3));
    });
  });

  group('_motion fps debug log', () {
    late List<String> logs;

    setUp(() {
      logs = [];
      EngineLog.configure(output: logs.add, colors: false);
    });

    tearDown(() => EngineLog.configure(output: debugPrint));

    testWidgets('M7: 지원하지 않는 fps만 한 번 알리고 횟수 반복은 화면 주사율로 돈다', (tester) async {
      await tester.pumpWidget(_plain(_layer({'repeat': true})));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        _plain(_layer({'repeat': true, 'fps': 30}, key: const Key('b'))),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(logs.where((l) => l.contains('fps')), isEmpty);

      logs.clear();
      _countFrames(tester);
      await tester.pumpWidget(
        _plain(_layer({'repeat': 2, 'fps': 24}, key: const Key('c'))),
      );
      await tester.pumpWidget(
        _plain(_layer({'repeat': 2, 'fps': 24}, key: const Key('c'))),
      );
      expect(logs.where((l) => l.contains('"fps" 24')), hasLength(1));
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });

    testWidgets('M7b: 끝없는 반복의 지원하지 않는 fps는 알리고 기본 20프레임으로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true, 'fps': 24})));
      await _step(tester, const Duration(milliseconds: 200));
      expect(await _step(tester, const Duration(seconds: 1)), 20);
      expect(logs.where((l) => l.contains('"fps" 24')), hasLength(1));
      expect(logs.where((l) => l.contains('fps 20')), hasLength(1));
    });
  });
}
