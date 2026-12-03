import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/runtime/motion/atom/blur.dart';

void main() {
  group('BlurMotion', () {
    group('frame', () {
      testWidgets('sigma가 0.01 미만이면 같은 ImageFiltered를 끈 채 child를 감싼다', (
        tester,
      ) async {
        late BuildContext context;
        await tester.pumpWidget(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        );
        const child = SizedBox(key: ValueKey('child'));

        final result = const BlurMotion().frame(
          context,
          0.5,
          child,
          const MotionParams({'begin': 0.01, 'end': 0}),
        );
        // Same widget type at every sigma: returning the bare child here
        // remounted the subtree when a blur-in ended (layer lightening B1).
        final filtered = result as ImageFiltered;
        expect(filtered.enabled, isFalse);
        expect(identical(filtered.child, child), isTrue);
      });

      testWidgets('기본 8→0에서 t=0은 켠 필터, t=1은 끈 필터다', (tester) async {
        late BuildContext context;
        await tester.pumpWidget(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        );
        const child = SizedBox(key: ValueKey('child'));
        const motion = BlurMotion();

        final start =
            motion.frame(context, 0, child, const MotionParams({}))
                as ImageFiltered;
        final end =
            motion.frame(context, 1, child, const MotionParams({}))
                as ImageFiltered;
        expect(start.enabled, isTrue);
        expect(end.enabled, isFalse);
        expect(identical(end.child, child), isTrue);
      });
    });
  });
}
