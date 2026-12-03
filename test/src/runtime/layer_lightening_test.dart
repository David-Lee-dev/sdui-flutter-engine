// Layer lightening (kept items): no-op filters add no compositing layer and
// do not remount the child; loop telemetry notifies only on a content change.
// Spec: _docs/spec/layer-lightening.md.
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/interpreter/building/observer/loop_observer.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/runtime/motion/atom/blur.dart';
import 'package:sdui_engine/src/runtime/motion/atom/saturate.dart';
import 'package:sdui_engine/src/runtime/motion/atom/tint.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';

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

Iterable<ColorFilterLayer> _colorLayers(WidgetTester tester) =>
    tester.layers.whereType<ColorFilterLayer>();

Iterable<ImageFilterLayer> _imageLayers(WidgetTester tester) =>
    tester.layers.whereType<ImageFilterLayer>();

Widget _host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: EngineMetrics(scale: 1, child: Center(child: child)),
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
