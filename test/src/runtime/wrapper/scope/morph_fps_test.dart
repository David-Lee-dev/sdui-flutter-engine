import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/engine_runner.dart';
import 'package:sdui_engine/src/runtime/log/engine_log.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/morph_scope.dart';

/// Frame limits and offscreen pause of `_morph` (spec motion-frame-clock R2,
/// R3, R6, R7).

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

double _value(WidgetTester tester) =>
    double.parse(tester.widget<Text>(find.byType(Text)).data!);

/// A text showing the morph value `n`, [top] px down a 300 px scroll view.
Widget _mount(
  Map<String, Object?> morph, {
  double top = 0,
  ScrollController? controller,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: SizedBox(
    height: 300,
    child: SingleChildScrollView(
      controller: controller,
      child: Column(
        children: [
          SizedBox(height: top),
          SizedBox(
            height: 40,
            child: EngineRunner(
              template: {'_type': 'text', '_morph': morph, 'value': r'${n}'},
            ),
          ),
          const SizedBox(height: 2000),
        ],
      ),
    ),
  ),
);

Map<String, Object?> _loop([Map<String, Object?> extra = const {}]) => {
  '_from': 0,
  '_to': 1000,
  '_as': 'n',
  '_duration': 1000,
  '_curve': 'linear',
  '_repeat': true,
  ...extra,
};

void main() {
  setUp(() => _frames = 0);

  testWidgets('F1: _fps 15면 초당 15프레임', (tester) async {
    _countFrames(tester);
    await tester.pumpWidget(_mount(_loop({'_fps': 15})));
    await _step(tester, const Duration(milliseconds: 300));
    expect(
      await _step(tester, const Duration(seconds: 1)),
      inInclusiveRange(14, 16),
    );
  });

  testWidgets('F1b: _fps가 없는 _repeat는 초당 20프레임', (tester) async {
    _countFrames(tester);
    await tester.pumpWidget(_mount(_loop()));
    await _step(tester, const Duration(milliseconds: 300));
    expect(
      await _step(tester, const Duration(seconds: 1)),
      inInclusiveRange(19, 21),
    );
  });

  testWidgets('F1c: _repeat에 _fps 120을 쓰면 화면 주사율로 돈다', (tester) async {
    _countFrames(tester);
    await tester.pumpWidget(_mount(_loop({'_fps': 120})));
    await _step(tester, const Duration(milliseconds: 100));
    expect(await _step(tester, const Duration(milliseconds: 50)), 50);
  });

  testWidgets('F1d: _fps가 없는 한 번 도는 morph는 화면 주사율로 돈다', (tester) async {
    _countFrames(tester);
    await tester.pumpWidget(
      _mount({
        '_from': 0,
        '_to': 1000,
        '_as': 'n',
        '_duration': 1000,
        '_curve': 'linear',
      }),
    );
    await _step(tester, const Duration(milliseconds: 100));
    expect(await _step(tester, const Duration(milliseconds: 50)), 50);
  });

  testWidgets('F2: _repeat는 밖에서 쉬고, 한 번 도는 morph는 밖에서도 끝난다', (tester) async {
    _countFrames(tester);
    final scroll = ScrollController();
    await tester.pumpWidget(_mount(_loop(), controller: scroll));
    await tester.pump(const Duration(milliseconds: 100));
    scroll.jumpTo(1000);
    await tester.pump();
    await tester.pump();
    expect(await _step(tester, const Duration(milliseconds: 300)), 0);

    await tester.pumpWidget(const SizedBox());
    final once = ScrollController();
    await tester.pumpWidget(
      _mount({
        '_from': 0,
        '_to': 1000,
        '_as': 'n',
        '_duration': 1000,
        '_curve': 'linear',
      }, controller: once),
    );
    await tester.pump(const Duration(milliseconds: 100));
    once.jumpTo(1000);
    await tester.pump();
    await _step(tester, const Duration(milliseconds: 950));
    expect(_value(tester), 1000);
  });

  testWidgets('F3: _fps만 바뀐 템플릿은 다시 시작하지 않고 새 속도로 잇는다', (tester) async {
    _countFrames(tester);
    await tester.pumpWidget(_mount(_loop({'_fps': 10})));
    final state = tester.state(find.byType(MorphScope));
    await _step(tester, const Duration(milliseconds: 400));
    await tester.pumpWidget(_mount(_loop({'_fps': 30})));
    expect(tester.state(find.byType(MorphScope)), same(state));
    await _step(tester, const Duration(milliseconds: 100));
    // Not restarted: about half way through the 1 s loop (one 30 fps slot).
    expect(_value(tester), closeTo(500, 34));
    expect(
      await _step(tester, const Duration(seconds: 1)),
      inInclusiveRange(29, 31),
    );
  });

  group('debug log', () {
    late List<String> logs;

    setUp(() {
      logs = [];
      EngineLog.configure(output: logs.add, colors: false);
    });

    tearDown(() => EngineLog.configure(output: debugPrint));

    testWidgets('F4: _spring의 _fps는 무시하고 화면 주사율로 돈다', (tester) async {
      _countFrames(tester);
      await tester.pumpWidget(
        _mount({
          '_from': 0,
          '_to': 1000,
          '_as': 'n',
          '_spring': 'spatial_slow',
          '_fps': 10,
        }),
      );
      expect(await _step(tester, const Duration(milliseconds: 50)), 50);
      expect(logs.where((l) => l.contains('ignored under')), hasLength(1));
    });

    testWidgets('F4b: 마운트된 _spring에 템플릿 갱신으로 _fps가 붙어도 한 번 알린다', (
      tester,
    ) async {
      Map<String, Object?> spring([Map<String, Object?> extra = const {}]) => {
        '_from': 0,
        '_to': 1000,
        '_as': 'n',
        '_spring': 'spatial_slow',
        ...extra,
      };
      await tester.pumpWidget(_mount(spring()));
      await _step(tester, const Duration(milliseconds: 20));
      expect(logs.where((l) => l.contains('ignored under')), isEmpty);

      await tester.pumpWidget(_mount(spring({'_fps': 10})));
      await _step(tester, const Duration(milliseconds: 20));
      expect(logs.where((l) => l.contains('ignored under')), hasLength(1));
    });

    testWidgets('F5: _repeat의 지원하지 않는 _fps는 한 번 알리고 기본 20프레임으로 돈다', (
      tester,
    ) async {
      _countFrames(tester);
      await tester.pumpWidget(_mount(_loop()));
      await _step(tester, const Duration(milliseconds: 20));
      expect(logs.where((l) => l.contains('_fps')), isEmpty);

      logs.clear();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_mount(_loop({'_fps': 24})));
      await _step(tester, const Duration(milliseconds: 300));
      expect(
        await _step(tester, const Duration(seconds: 1)),
        inInclusiveRange(19, 21),
      );
      expect(logs.where((l) => l.contains('"_fps" 24')), hasLength(1));
      expect(logs.where((l) => l.contains('fps 20')), hasLength(1));
    });
  });
}
