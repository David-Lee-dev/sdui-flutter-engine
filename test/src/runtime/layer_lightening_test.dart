// Layer lightening (stages 1 + 2): settled effects add no compositing layer,
// and a value change never remounts the child. Spec: _docs/spec/layer-lightening.md.
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/ir/model/page_transition.dart';
import 'package:sdui_engine/src/runtime/driver/modal/modal_frame.dart';
import 'package:sdui_engine/src/runtime/interpreter/building/observer/loop_observer.dart';
import 'package:sdui_engine/src/runtime/media/loading_image.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/runtime/motion/atom/blur.dart';
import 'package:sdui_engine/src/runtime/motion/atom/fade.dart';
import 'package:sdui_engine/src/runtime/motion/atom/saturate.dart';
import 'package:sdui_engine/src/runtime/motion/atom/tint.dart';
import 'package:sdui_engine/src/runtime/transition/transition_factory.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/primitive/opacity_widget.dart';
import 'package:sdui_engine/src/runtime/widget/util/settled_opacity.dart';

import '../../support/engine_harness.dart';

/// A stateful leaf whose `State` identity tells a remount from an update.
class _Probe extends StatefulWidget {
  const _Probe();

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  Widget build(BuildContext context) => const SizedBox(
    width: 20,
    height: 20,
    child: ColoredBox(color: Color(0xFF00FF00)),
  );
}

State<_Probe> _probe(WidgetTester tester) =>
    tester.state<_ProbeState>(find.byType(_Probe));

Iterable<OpacityLayer> _opacityLayers(WidgetTester tester) =>
    tester.layers.whereType<OpacityLayer>();

Iterable<ColorFilterLayer> _colorLayers(WidgetTester tester) =>
    tester.layers.whereType<ColorFilterLayer>();

Iterable<ImageFilterLayer> _imageLayers(WidgetTester tester) =>
    tester.layers.whereType<ImageFilterLayer>();

/// Whether the live semantics tree has a node labelled [label].
bool _inSemantics(WidgetTester tester, String label) {
  var found = false;
  bool visit(SemanticsNode node) {
    if (node.label == label) found = true;
    node.visitChildren(visit);
    return !found;
  }

  final owner = tester.binding.renderViews.first.owner;
  final root = owner?.semanticsOwner?.rootSemanticsNode;
  if (root != null) visit(root);
  return found;
}

Widget _host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: EngineMetrics(scale: 1, child: Center(child: child)),
);

Future<void> _catalogOpacity(WidgetTester tester, double opacity) =>
    tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => OpacityWidget.build(
            context,
            {'opacity': opacity},
            const [_Probe()],
          ),
        ),
      ),
    );

/// Mounts the result of a motion's `frame` at [t] around a probe.
Future<void> _motionFrame(
  WidgetTester tester,
  Motion motion,
  double t,
  Map<String, Object?> params,
) => tester.pumpWidget(
  _host(
    Builder(
      builder: (context) =>
          motion.frame(context, t, const _Probe(), MotionParams(params)),
    ),
  ),
);

void main() {
  group('L1 settled opacity — catalog opacity', () {
    testWidgets('O1 opacity 1 adds no layer and no repaint boundary', (
      tester,
    ) async {
      await _catalogOpacity(tester, 1);

      expect(_opacityLayers(tester), isEmpty);
      final render = tester.renderObject(
        find.byWidgetPredicate((w) => w is Opacity),
      );
      expect(render.isRepaintBoundary, isFalse);
      expect(find.byType(_Probe), findsOneWidget);
    });

    testWidgets('O2 opacity 0.5 composites with alpha 128', (tester) async {
      await _catalogOpacity(tester, 0.5);

      expect(_opacityLayers(tester).map((l) => l.alpha), [128]);
      final render = tester.renderObject(
        find.byWidgetPredicate((w) => w is Opacity),
      );
      expect(render.isRepaintBoundary, isTrue);
    });

    testWidgets(
      'O3 opacity 0 paints nothing, drops semantics, still hit-tests',
      (tester) async {
        final semantics = tester.ensureSemantics();
        var taps = 0;
        await tester.pumpWidget(
          _host(
            Builder(
              builder: (context) => OpacityWidget.build(
                context,
                {'opacity': 0},
                [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => taps++,
                    child: Semantics(
                      label: 'hidden',
                      child: const SizedBox(width: 20, height: 20),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(_opacityLayers(tester), isEmpty);
        expect(_inSemantics(tester, 'hidden'), isFalse);
        await tester.tap(find.byType(GestureDetector), warnIfMissed: false);
        expect(taps, 1);
        semantics.dispose();
      },
    );

    testWidgets('O4 1.0 → 0.5 → 1.0 keeps the child State', (tester) async {
      await _catalogOpacity(tester, 1);
      final state = _probe(tester);
      expect(_opacityLayers(tester), isEmpty);

      await _catalogOpacity(tester, 0.5);
      expect(_probe(tester), same(state));
      expect(_opacityLayers(tester), hasLength(1));

      await _catalogOpacity(tester, 1);
      expect(_probe(tester), same(state));
      expect(_opacityLayers(tester), isEmpty);
    });
  });

  group('L1 settled opacity — fade motion', () {
    testWidgets('F1 frame keeps one widget type and the child State', (
      tester,
    ) async {
      const motion = FadeMotion();
      await _motionFrame(tester, motion, 0.5, const {});
      final state = _probe(tester);
      expect(_opacityLayers(tester), hasLength(1));

      await _motionFrame(tester, motion, 1, const {});
      expect(_probe(tester), same(state));
      expect(_opacityLayers(tester), isEmpty);

      await _motionFrame(tester, motion, 0.5, const {});
      expect(_probe(tester), same(state));
    });

    testWidgets('F2 a finished fade entrance leaves no opacity layer', (
      tester,
    ) async {
      const box = {
        '_type': 'container',
        'width': 20,
        'height': 20,
        'color': '#FF00FF00',
      };
      // The harness's MaterialApp owns layers of its own; compare against
      // the same node without the motion.
      await pumpEngineTemplate(tester, box);
      await tester.pumpAndSettle();
      final baseline = _opacityLayers(tester).length;

      await pumpEngineTemplate(tester, {
        ...box,
        '_motion': {'type': 'fade', 'duration': 300},
      });
      await tester.pump(const Duration(milliseconds: 150));
      expect(_opacityLayers(tester).length, baseline + 1);

      await tester.pumpAndSettle();
      expect(_opacityLayers(tester).length, baseline);
    });
  });

  group('L2 settled fade transition', () {
    testWidgets('T1 composites only mid-fade and keeps the child', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final controller = AnimationController(vsync: tester, value: 0.5);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(
          SettledFadeTransition(
            opacity: controller,
            child: Semantics(label: 'faded', child: const _Probe()),
          ),
        ),
      );
      final state = _probe(tester);
      expect(_opacityLayers(tester).map((l) => l.alpha), [128]);
      expect(_inSemantics(tester, 'faded'), isTrue);

      controller.value = 1;
      await tester.pump();
      expect(_opacityLayers(tester), isEmpty);
      expect(
        tester
            .renderObject(find.byType(SettledFadeTransition))
            .isRepaintBoundary,
        isFalse,
      );

      controller.value = 0.5;
      await tester.pump();
      expect(_opacityLayers(tester), hasLength(1));

      controller.value = 0;
      await tester.pump();
      expect(_opacityLayers(tester), isEmpty);
      expect(_inSemantics(tester, 'faded'), isFalse);
      expect(_probe(tester), same(state));
      semantics.dispose();
    });

    for (final type in ['fade', 'slide', 'zoom', 'shared_axis']) {
      testWidgets('T4 a settled $type page keeps no opacity layer', (
        tester,
      ) async {
        Future<void> page(double t) => tester.pumpWidget(
          _host(
            Builder(
              builder: (context) => PageTransitionFactory.resolve(type).build(
                context,
                AlwaysStoppedAnimation(t),
                const AlwaysStoppedAnimation(0),
                const _Probe(),
                PageTransitionSpec(type: type),
              ),
            ),
          ),
        );
        await page(0.5);
        expect(_opacityLayers(tester), isNotEmpty);
        await page(1);
        expect(_opacityLayers(tester), isEmpty);
      });
    }

    testWidgets('T5 an opened dialog keeps no opacity layer', (tester) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(400, 800)),
          child: _host(
            ModalFrame(
              content: const {'_type': 'text', 'value': 'body'},
              variant: ModalVariant.dialog,
              controller: ModalCloseController(),
              onClosed: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(_opacityLayers(tester), isNotEmpty);

      await tester.pumpAndSettle();
      expect(find.text('body'), findsOneWidget);
      expect(_opacityLayers(tester), isEmpty);
    });

    testWidgets('T2 a loaded image settles without an opacity layer', (
      tester,
    ) async {
      Widget frame(bool loaded) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: loadingImageTransition(
            loaded: loaded,
            placeholder: const SizedBox(width: 10, height: 10),
            image: const _Probe(),
          ),
        ),
      );
      await tester.pumpWidget(frame(false));
      await tester.pumpWidget(frame(true));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_opacityLayers(tester), isNotEmpty);

      await tester.pumpAndSettle();
      expect(_opacityLayers(tester), isEmpty);
    });

    testWidgets(
      'T3 fadeInImageFrame fades like AnimatedOpacity, then settles',
      (tester) async {
        Widget frame(int? f) => Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: Builder(
              builder: (context) =>
                  fadeInImageFrame(context, const _Probe(), f, false),
            ),
          ),
        );
        await tester.pumpWidget(frame(null));
        expect(_opacityLayers(tester), isEmpty); // alpha 0 paints nothing
        final state = _probe(tester);

        await tester.pumpWidget(frame(0));
        await tester.pump(const Duration(milliseconds: 100));
        final expected = Color.getAlphaFromOpacity(
          Curves.easeOut.transform(100 / 275),
        );
        expect(_opacityLayers(tester).map((l) => l.alpha), [expected]);

        await tester.pumpAndSettle();
        expect(_opacityLayers(tester), isEmpty);
        expect(_probe(tester), same(state));
      },
    );
  });

  group('L3 stable no-op filters', () {
    testWidgets('B1 blur to 0 keeps the child State and drops the layer', (
      tester,
    ) async {
      const motion = BlurMotion();
      await _motionFrame(tester, motion, 0, const {});
      final state = _probe(tester);
      expect(_imageLayers(tester), hasLength(1));

      await _motionFrame(tester, motion, 1, const {});
      expect(_probe(tester), same(state));
      expect(_imageLayers(tester), isEmpty);
    });

    testWidgets('B2 a transparent src_atop tint adds no color filter layer', (
      tester,
    ) async {
      const motion = TintMotion();
      await _motionFrame(tester, motion, 0, const {});
      final state = _probe(tester);
      expect(_colorLayers(tester), hasLength(1));

      await _motionFrame(tester, motion, 1, const {});
      expect(_probe(tester), same(state));
      expect(_colorLayers(tester), isEmpty);
    });

    testWidgets('B3 a transparent modulate tint keeps its filter', (
      tester,
    ) async {
      await _motionFrame(tester, const TintMotion(), 1, const {
        'blend': 'modulate',
      });
      expect(_colorLayers(tester), hasLength(1));
    });

    testWidgets('B4 saturation 1 adds no layer, 0.5 does, same child', (
      tester,
    ) async {
      const motion = SaturateMotion();
      await _motionFrame(tester, motion, 0.5, const {});
      final state = _probe(tester);
      expect(_colorLayers(tester), hasLength(1));

      await _motionFrame(tester, motion, 1, const {});
      expect(_probe(tester), same(state));
      expect(_colorLayers(tester), isEmpty);
    });
  });

  group('L5 non-scrolling loops', () {
    /// Repaint boundaries between the loop's scroll view and the first item.
    Future<int> itemBoundaries(
      WidgetTester tester,
      String wrap, {
      String? physics,
    }) async {
      await pumpEngineTemplate(tester, {
        '_type': 'container',
        'height': 300,
        '_scope': {
          '_state': {
            'items': ['a', 'b', 'c'],
          },
        },
        '_child': {
          '_type': 'text',
          'value': r'${it}',
          '_loop': {
            '_in': r'${items}',
            '_as': 'it',
            '_key': r'${it}',
            '_wrap': {'_type': wrap, 'physics': ?physics},
          },
        },
      });
      await tester.pump();
      final view = find.byWidgetPredicate((w) => w is ScrollView);
      return find
          .ancestor(
            of: find.text('a'),
            matching: find.descendant(
              of: view,
              matching: find.byType(RepaintBoundary),
            ),
          )
          .evaluate()
          .length;
    }

    for (final wrap in ['grid', 'list']) {
      testWidgets('L1 $wrap with physics never drops per-item boundaries', (
        tester,
      ) async {
        final scrolling = await itemBoundaries(tester, wrap);
        final fixed = await itemBoundaries(tester, wrap, physics: 'never');
        expect(scrolling, greaterThan(0));
        expect(fixed, scrolling - 1);
      });

      testWidgets('L1c $wrap with other physics keeps them', (tester) async {
        final scrolling = await itemBoundaries(tester, wrap);
        final clamping = await itemBoundaries(
          tester,
          wrap,
          physics: 'clamping',
        );
        expect(clamping, scrolling);
      });
    }
  });

  group('L6 lifecycle scope isolation', () {
    /// Repaint boundaries above the scope's text inside the engine.
    Future<int> boundaries(
      WidgetTester tester,
      List<Map<String, Object?>> lifecycle,
    ) async {
      await pumpEngineTemplate(tester, {
        '_type': 'column',
        '_children': [
          {
            '_type': 'container',
            '_scope': {
              '_state': {'n': 0},
              '_action': {
                'tick': {'_type': 'set', 'n': 1},
              },
              '_lifecycle': lifecycle,
            },
            '_child': {'_type': 'text', 'value': 'body'},
          },
        ],
      });
      await tester.pump();
      final count = find
          .ancestor(
            of: find.text('body'),
            matching: find.byType(RepaintBoundary),
          )
          .evaluate()
          .length;
      await tester.pumpWidget(const SizedBox());
      return count;
    }

    testWidgets('C1 a mount-only scope is not isolated', (tester) async {
      final none = await boundaries(tester, const []);
      final mount = await boundaries(tester, const [
        {'on': 'mount', 'action': 'tick'},
      ]);
      expect(mount, none);
    });

    testWidgets('C2 an interval scope is isolated', (tester) async {
      final none = await boundaries(tester, const []);
      final interval = await boundaries(tester, const [
        {'on': 'interval', 'action': 'tick', 'every': 1000},
      ]);
      expect(interval, none + 1);
    });
  });

  group('L7 loop telemetry notification', () {
    testWidgets('N1 equal entries do not notify, changed entries do', (
      tester,
    ) async {
      var builds = 0;
      final dependent = Builder(
        builder: (context) {
          LoopTelemetryScope.maybeOf(context);
          builds++;
          return const SizedBox();
        },
      );
      Widget scope(int index) => LoopTelemetryScope(
        entries: [
          LoopTelemetryEntry(
            index: index,
            key: 'k',
            entity: const {'type': 'partner', 'id': '7'},
          ),
        ],
        child: dependent,
      );

      await tester.pumpWidget(scope(0));
      expect(builds, 1);
      await tester.pumpWidget(scope(0));
      expect(builds, 1);
      await tester.pumpWidget(scope(1));
      expect(builds, 2);
    });
  });
}
