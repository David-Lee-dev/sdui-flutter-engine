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
        _scroll(_layer({'repeat': true}), controller: scroll),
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
      await tester.pumpWidget(_scroll(_layer({'repeat': true})));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(_scroll(_layer({'repeat': true}), top: 1000));
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 500)), 0);

      await tester.pumpWidget(_scroll(_layer({'repeat': true})));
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
            child: _layer({'repeat': true}),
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
        _scroll(_layer({'repeat': true}, key: key), top: 1000),
      );
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 200)), 0);

      await tester.pumpWidget(_plain(_layer({'repeat': true}, key: key)));
      await tester.pump();
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
    });
  });

  group('_motion fps', () {
    testWidgets('M1: fps가 없으면 화면 주사율로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(_plain(_layer({'repeat': true})));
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
  });

  group('_motion fps debug log', () {
    late List<String> logs;

    setUp(() {
      logs = [];
      EngineLog.configure(output: logs.add, colors: false);
    });

    tearDown(() => EngineLog.configure(output: debugPrint));

    testWidgets('M7: 제한 없는 끝없는 반복·지원하지 않는 fps는 한 번씩 알린다', (tester) async {
      await tester.pumpWidget(_plain(_layer({'repeat': true})));
      await tester.pumpWidget(_plain(_layer({'repeat': true})));
      await tester.pump(const Duration(milliseconds: 50));
      expect(logs.where((l) => l.contains('no frame limit')), hasLength(1));

      logs.clear();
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
  });
}
