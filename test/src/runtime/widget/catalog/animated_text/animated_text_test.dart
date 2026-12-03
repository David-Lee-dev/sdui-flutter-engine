import 'dart:ui' show BoxHeightStyle, BoxWidthStyle, ClipOp, Paragraph;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compiler/template_compiler.dart';
import 'package:sdui_engine/src/compile/template_parser.dart';
import 'package:sdui_engine/src/ir/model/scope_config.dart';
import 'package:sdui_engine/src/runtime/engine_presentation.dart';
import 'package:sdui_engine/src/runtime/interpreter/building/node_builder.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/runtime/motion/frame_clock.dart';
import 'package:sdui_engine/src/runtime/util/engine_curve.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/animated_text/animated_text_paragraph.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/animated_text/animated_text_effects.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/animated_text/animated_text_units.dart';
import 'package:sdui_engine/src/runtime/wrapper/motion.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';

/// `animated_text` through the engine's normal build path: compile a
/// template, build it with [NodeBuilder] inside a [Scope], pump, and inspect
/// the paragraph's render object and what it paints.

Widget _content(Map<String, Object?> template) => NodeBuilder.build(
  TemplateCompiler.buildDirectiveTree(TemplateParser.buildUiTree(template)),
);

Widget _host(
  Widget child, {
  Map<String, Object?> state = const {},
  bool reduceMotion = false,
  double width = 300,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: EngineMetrics(
      scale: 1.0,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          height: 400,
          child: Scope(
            config: ScopeConfig(state: state),
            child: Align(alignment: Alignment.topLeft, child: child),
          ),
        ),
      ),
    ),
  ),
);

Map<String, Object?> _animated(
  Map<String, Object?> effect, {
  Object? value = 'hello',
  Map<String, Object?> extra = const {},
}) => {'_type': 'animated_text', 'value': value, 'effect': effect, ...extra};

ScopeState _scope(WidgetTester tester) =>
    tester.state<ScopeState>(find.byType(Scope).first);

RenderAnimatedParagraph _render(WidgetTester tester) =>
    tester.allRenderObjects.whereType<RenderAnimatedParagraph>().toSet().single;

RenderParagraph _plain(WidgetTester tester) => tester.allRenderObjects
    .whereType<RenderParagraph>()
    .where((r) => r is! RenderAnimatedParagraph)
    .toSet()
    .single;

/// Paints [render] on a recording canvas.
TestRecordingCanvas _record(RenderBox render) {
  final canvas = TestRecordingCanvas();
  render.paint(TestRecordingPaintingContext(canvas), Offset.zero);
  return canvas;
}

int _count(TestRecordingCanvas canvas, Symbol member) =>
    canvas.invocations.where((i) => i.invocation.memberName == member).length;

/// How many times [render] draws its paragraph: once for plain text, once
/// per visible cell while an effect runs.
int _draws(RenderBox render) => _count(_record(render), #drawParagraph);

void main() {
  tearDown(EnginePresentation.reset);

  group('existing text path', () {
    testWidgets('text and rich_text (with _motion) still build Text', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'text',
                'value': 'plain',
                'style': {'font_size': 18},
                '_motion': {'type': 'fade'},
              },
              {
                '_type': 'rich_text',
                'spans': [
                  {
                    'value': 'a',
                    'style': {'font_size': 12},
                  },
                  'malformed',
                  {'value': 'b'},
                ],
              },
            ],
          }),
        ),
      );
      await tester.pumpAndSettle();

      final plain = tester.widget<Text>(find.text('plain'));
      expect(plain.data, 'plain');
      expect(plain.style?.fontSize, 18);
      final rich = tester.widget<Text>(
        find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
      );
      final spans = (rich.textSpan! as TextSpan).children!.cast<TextSpan>();
      expect(spans.map((s) => s.text), ['a', 'b']);
      expect(spans.first.style?.fontSize, 12);
      expect(find.byType(MotionWrapper), findsOneWidget);
      expect(find.byType(AnimatedParagraph), findsNothing);
    });
  });

  group('end state', () {
    const value = 'Hello world, these words wrap across several lines here';
    const style = {'font_size': 20};

    testWidgets('a finished effect lays out and paints like text', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(_content({'_type': 'text', 'value': value, 'style': style})),
      );
      final text = _plain(tester);
      final size = text.size;
      final baseline = text.getDryBaseline(
        text.constraints,
        TextBaseline.alphabetic,
      );
      final span = text.text;
      final lines = text
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: value.length),
          )
          .map((b) => b.top)
          .toSet()
          .length;
      expect(lines, greaterThan(1));

      await tester.pumpWidget(
        _host(
          _content(
            _animated({'type': 'rise'}, value: value, extra: {'style': style}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final animated = _render(tester);
      expect(animated.progress, 1);
      expect(animated.size, size);
      expect(
        animated.getDryBaseline(animated.constraints, TextBaseline.alphabetic),
        baseline,
      );
      expect(animated.text, span);
      expect(
        animated
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: value.length),
            )
            .map((b) => b.top)
            .toSet()
            .length,
        lines,
      );
      expect(_draws(animated), 1);
    });

    testWidgets('spans keep their styles like rich_text', (tester) async {
      const spans = [
        {
          'value': 'big ',
          'style': {'font_size': 30},
        },
        {
          'value': 'small',
          'style': {'font_size': 10},
        },
      ];
      await tester.pumpWidget(
        _host(_content({'_type': 'rich_text', 'spans': spans})),
      );
      final rich = _plain(tester);
      final span = rich.text;
      final size = rich.size;

      await tester.pumpWidget(
        _host(
          _content({
            '_type': 'animated_text',
            'spans': spans,
            'effect': {'type': 'pop'},
          }),
        ),
      );
      await tester.pumpAndSettle();
      expect(_render(tester).text, span);
      expect(_render(tester).size, size);
      expect(_draws(_render(tester)), 1);
    });
  });

  testWidgets('highlight keeps its band in the end and reduced-motion frame', (
    tester,
  ) async {
    for (final reduce in [false, true]) {
      await tester.pumpWidget(_host(const SizedBox()));
      await tester.pumpWidget(
        _host(
          _content(_animated({'type': 'highlight'}, value: 'one\ntwo')),
          reduceMotion: reduce,
        ),
      );
      await tester.pumpAndSettle();
      final canvas = _record(_render(tester));
      expect(_count(canvas, #drawRect), 2, reason: 'one band per line');
      expect(_count(canvas, #drawParagraph), 1);
    }
  });

  testWidgets('reduced motion shows the final static text on the first frame', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_content(_animated({'type': 'rise'}))));
    expect(_draws(_render(tester)), 0, reason: 'rise starts hidden');

    await tester.pumpWidget(
      _host(_content(_animated({'type': 'blur'})), reduceMotion: true),
    );
    expect(_draws(_render(tester)), 1);
    expect(_count(_record(_render(tester)), #clipRect), 0);
  });

  group('semantics', () {
    testWidgets('the label is the full text while the effect runs', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(_content(_animated({'type': 'typewriter', 'speed': 100}))),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(_render(tester).progress, inExclusiveRange(0, 1));
      expect(find.bySemanticsLabel('hello'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('semantics_label replaces the text while the effect runs', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(
          _content(
            _animated(
              {'type': 'typewriter', 'speed': 100},
              extra: {'semantics_label': 'Greeting'},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(_render(tester).progress, inExclusiveRange(0, 1));
      expect(find.bySemanticsLabel('Greeting'), findsOneWidget);
      expect(find.bySemanticsLabel('hello'), findsNothing);
      handle.dispose();
    });
  });

  testWidgets(
    'typewriter reveals graphemes linearly despite a non-linear curve',
    (tester) async {
      await tester.pumpWidget(
        _host(
          _content(
            _animated({
              'type': 'typewriter',
              'speed': 100,
              'curve': 'ease_in',
            }, value: 'abcdefghij'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 550));
      expect(_render(tester).progress, closeTo(0.55, 1e-6));
      expect(_draws(_render(tester)), 5);
      await tester.pump(const Duration(milliseconds: 200));
      expect(_draws(_render(tester)), 7);
    },
  );

  group('timing', () {
    test('stagger total = per-unit duration + stagger × (n - 1)', () {
      final plan = TextEffects.all['rise']!.plan(
        const MotionParams({
          'duration': 300,
          'stagger': 50,
          'curve': 'ease_in_out',
          '_count': 5,
        }),
      );
      expect(plan.duration, const Duration(milliseconds: 500));
      expect(plan.curve, Curves.linear);
    });

    test('a spring curve name keeps the per-unit duration', () {
      final settle = EngineCurve.settleDuration('spatial_default')!;
      final plan = TextEffects.all['fade']!.plan(
        const MotionParams({
          'stagger': 40,
          'curve': 'spatial_default',
          '_count': 4,
        }),
      );
      expect(plan.duration, settle + const Duration(milliseconds: 120));
      expect(plan.curve, Curves.linear);
    });

    testWidgets('the run ends after the derived total', (tester) async {
      await tester.pumpWidget(
        _host(
          _content(
            _animated({
              'type': 'rise',
              'duration': 300,
              'stagger': 50,
            }, value: 'abcde'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 490));
      expect(_render(tester).progress, lessThan(1));
      await tester.pump(const Duration(milliseconds: 20));
      expect(_render(tester).progress, 1);
    });
  });

  group('content changes', () {
    testWidgets('a change mid-run completes the effect at once', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _content(
            _animated({
              'type': 'fade',
              'duration': 400,
              'stagger': 0,
            }, value: r'${msg}'),
          ),
          state: {'msg': 'hello'},
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(_draws(_render(tester)), 5);

      _scope(tester).set('msg', 'world!');
      await tester.pump();
      expect(_render(tester).progress, lessThan(1));
      expect(_draws(_render(tester)), 1);
      await tester.pumpAndSettle();
      expect(_draws(_render(tester)), 1);
    });

    testWidgets('a unit change with the same text replays by the new unit', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _content(
            _animated({
              'type': 'fade',
              'duration': 100,
              'stagger': 100,
              'curve': 'linear',
              'unit': r'${unit}',
              'trigger': r'${run}',
            }, value: 'ab cd'),
          ),
          state: {'unit': 'grapheme', 'run': 0},
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_draws(_render(tester)), 1, reason: 'graphemes: only a has begun');
      await tester.pumpAndSettle();

      _scope(tester).set('unit', 'word');
      await tester.pump();
      _scope(tester).set('run', 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_render(tester).progress, closeTo(0.25, 1e-6));
      expect(
        _draws(_render(tester)),
        2,
        reason: 'words: a and b fade together',
      );
    });

    testWidgets('content that arrives before the start plays the entrance', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _content(
            _animated({
              'type': 'fade',
              'duration': 400,
              'stagger': 0,
              'delay': 300,
            }, value: r'${msg}'),
          ),
          state: {'msg': ''},
        ),
      );
      await tester.pump();
      _scope(tester).set('msg', 'hi');
      await tester.pump();
      _scope(tester).set('msg', 'hello');
      await tester.pump(const Duration(milliseconds: 100));
      expect(_render(tester).progress, 0);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_render(tester).progress, inExclusiveRange(0, 1));
      expect(_draws(_render(tester)), 5);
      await tester.pumpAndSettle();
      expect(_draws(_render(tester)), 1);
    });
  });

  group('fallbacks draw static text without throwing', () {
    Future<void> midRun(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);
    }

    testWidgets('right-to-left content', (tester) async {
      await tester.pumpWidget(
        _host(_content(_animated({'type': 'rise'}, value: 'שלום עולם'))),
      );
      await midRun(tester);
      expect(_render(tester).progress, inExclusiveRange(0, 1));
      expect(_render(tester).fallback, isTrue);
      expect(_draws(_render(tester)), 1);
    });

    testWidgets('ellipsized lines', (tester) async {
      await tester.pumpWidget(
        _host(
          _content(
            _animated(
              {'type': 'rise'},
              value: 'a long line of words that cannot fit in one line',
              extra: {'max_lines': 1, 'overflow': 'ellipsis'},
            ),
          ),
        ),
      );
      await midRun(tester);
      expect(_render(tester).progress, inExclusiveRange(0, 1));
      expect(_draws(_render(tester)), 1);
    });

    testWidgets('more than 200 graphemes', (tester) async {
      await tester.pumpWidget(
        _host(_content(_animated({'type': 'rise'}, value: 'a' * 201))),
      );
      await midRun(tester);
      expect(find.byType(MotionWrapper), findsNothing);
      expect(_draws(_render(tester)), 1);
    });
  });

  test('a geometry failure paints the plain text once, balanced', () {
    final units = TextUnits.of('hello');
    final render = _ThrowingParagraph(units);
    render.layout(const BoxConstraints(maxWidth: 300));

    final canvas = _record(render);
    expect(_count(canvas, #drawParagraph), 1);
    expect(
      _count(canvas, #save) + _count(canvas, #saveLayer),
      _count(canvas, #restore),
    );
    expect(_count(canvas, #clipRect), 0);
    expect(canvas.getSaveCount(), 0);
    expect(render.fallback, isTrue);
    expect(_draws(render), 1, reason: 'the fallback stays');
  });

  test('mask shows only its own line inside each line window', () {
    const value = 'AAAA\nBBBB';
    final units = TextUnits.of(value, unit: TextUnit.line);
    final effect = TextEffects.all['mask']!;
    final params = MotionParams({
      'curve': 'linear',
      '_count': units.count,
      '_steps': units.steps.length,
      '_lines': units.lines,
    });
    // 600 ms per line, 120 ms apart: at 180 ms the second line is 10% in.
    final total = effect.length(params).inMicroseconds;
    final render = RenderAnimatedParagraph(
      const TextSpan(text: value, style: TextStyle(fontSize: 20)),
      textDirection: TextDirection.ltr,
      units: units,
      effect: effect,
      params: params,
      progress: 180000 / total,
    );
    render.layout(const BoxConstraints(maxWidth: 300));

    Rect line(int from, int to) => render
        .getBoxesForSelection(
          TextSelection(baseOffset: from, extentOffset: to),
          boxHeightStyle: BoxHeightStyle.max,
        )
        .map((b) => b.toRect())
        .reduce((a, b) => a.expandToInclude(b));
    final lines = [line(0, 4), line(5, 9)];
    expect(lines[1].top, greaterThanOrEqualTo(lines[0].bottom - 0.5));

    final canvas = _ClipTracker();
    render.paint(TestRecordingPaintingContext(canvas), Offset.zero);
    expect(canvas.visible, isNotEmpty);
    for (final region in canvas.visible) {
      final shown = [
        for (final l in lines)
          if (region.top < l.bottom - 0.5 && region.bottom > l.top + 0.5) l,
      ];
      expect(shown.length, lessThanOrEqualTo(1), reason: '$region');
    }
  });

  testWidgets('ZWJ emoji, combining marks and ligatures end as plain text', (
    tester,
  ) async {
    const value = 'Family 👩‍👩‍👧 café é office ﬃ fi';
    await tester.pumpWidget(_host(_content({'_type': 'text', 'value': value})));
    final size = _plain(tester).size;

    for (final type in ['rise', 'typewriter', 'scramble', 'split_flap']) {
      await tester.pumpWidget(_host(const SizedBox()));
      await tester.pumpWidget(
        _host(
          _content(_animated({'type': type, 'unit': 'jamo'}, value: value)),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 90));
        expect(_draws(_render(tester)), greaterThanOrEqualTo(0));
        expect(_render(tester).fallback, isFalse, reason: type);
        expect(tester.takeException(), isNull, reason: type);
      }
      await tester.pumpAndSettle();
      expect(_render(tester).size, size, reason: type);
      expect(_draws(_render(tester)), 1, reason: type);
    }
  });

  group('wave and exit', () {
    testWidgets('wave repeats in its own repaint boundary', (tester) async {
      await tester.pumpWidget(
        _host(
          _content(_animated({'type': 'wave', 'duration': 1000, 'fps': 120})),
        ),
      );
      expect(_render(tester).isRepaintBoundary, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1250));
      expect(_render(tester).progress, closeTo(0.25, 1e-6));
      expect(_draws(_render(tester)), 5);
      expect(tester.binding.transientCallbackCount, greaterThan(0));
    });

    testWidgets('an endless effect or preset defaults to 20 fps unless set', (
      tester,
    ) async {
      List<int?> limits() => tester
          .stateList(find.byType(MotionWrapper))
          .map((s) => (s as ClockedTickerProviderStateMixin).tickerFps)
          .toList();
      Future<List<int?>> mount(Map<String, Object?> template) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(_host(_content(template)));
        await tester.pump();
        return limits();
      }

      expect(await mount(_animated({'type': 'wave'})), [20]);
      expect(await mount(_animated({'type': 'wave', 'fps': 60})), [60]);
      expect(await mount(_animated({'type': 'fade'})), [null]);
      final preset = await mount({
        '_type': 'text',
        'value': 'x',
        '_motion': {'type': 'float'},
      });
      expect(preset, isNotEmpty);
      expect(preset, everyElement(20));
    });

    testWidgets('on: exit plays the effect backwards while leaving', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'animated_text',
                '_if': r'${show}',
                '_presence': true,
                'value': 'bye',
                'effect': {'type': 'fade', 'on': 'exit', 'duration': 300},
              },
            ],
          }),
          state: {'show': true},
        ),
      );
      await tester.pumpAndSettle();
      expect(_render(tester).progress, 1);

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final first = _render(tester).progress;
      expect(first, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_render(tester).progress, lessThan(first));
      await tester.pumpAndSettle();
      expect(find.byType(AnimatedParagraph), findsNothing);
    });
  });
}

/// A canvas that tracks translate/scale and rectangular clips, and records,
/// for each paragraph draw, the visible region in paragraph coordinates.
class _ClipTracker implements Canvas {
  final _stack = <(Matrix4, Rect)>[(Matrix4.identity(), Rect.largest)];

  /// Per paragraph draw: the clip region mapped back to paragraph space.
  final visible = <Rect>[];

  Matrix4 get _m => _stack.last.$1;
  Rect get _clip => _stack.last.$2;

  @override
  void save() => _stack.add((_m.clone(), _clip));

  @override
  void saveLayer(Rect? bounds, Paint paint) => save();

  @override
  void restore() {
    if (_stack.length > 1) _stack.removeLast();
  }

  @override
  void restoreToCount(int count) {
    while (_stack.length > count) {
      _stack.removeLast();
    }
  }

  @override
  int getSaveCount() => _stack.length;

  @override
  void translate(double dx, double dy) => _m.translateByDouble(dx, dy, 0, 1);

  @override
  void scale(double sx, [double? sy]) => _m.scaleByDouble(sx, sy ?? sx, 1, 1);

  @override
  void clipRect(
    Rect rect, {
    ClipOp clipOp = ClipOp.intersect,
    bool doAntiAlias = true,
  }) {
    final device = MatrixUtils.transformRect(_m, rect);
    final last = _stack.removeLast();
    _stack.add((last.$1, last.$2.intersect(device)));
  }

  @override
  void drawParagraph(Paragraph paragraph, Offset offset) {
    final inverse = Matrix4.inverted(_m);
    visible.add(MatrixUtils.transformRect(inverse, _clip));
  }

  @override
  void drawRect(Rect rect, Paint paint) {}

  @override
  void drawRRect(RRect rrect, Paint paint) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

/// A paragraph whose glyph boxes cannot be measured.
class _ThrowingParagraph extends RenderAnimatedParagraph {
  _ThrowingParagraph(TextUnits units)
    : super(
        TextSpan(text: units.text),
        textDirection: TextDirection.ltr,
        units: units,
        effect: TextEffects.all['rise'],
        params: MotionParams({'_count': units.count}),
        progress: 0.5,
      );

  @override
  List<TextBox> getBoxesForSelection(
    TextSelection selection, {
    BoxHeightStyle boxHeightStyle = BoxHeightStyle.tight,
    BoxWidthStyle boxWidthStyle = BoxWidthStyle.tight,
  }) => throw StateError('boxes unavailable');
}
