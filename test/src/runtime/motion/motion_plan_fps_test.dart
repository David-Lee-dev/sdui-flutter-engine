import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/runtime/motion/composite/presets.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/animated_text/animated_text_effects.dart';

void main() {
  group('MotionPlan fps', () {
    test('P1: 허용 값은 그대로 싣는다', () {
      for (final fps in [10, 12, 15, 20, 30, 60, 120]) {
        final plan = MotionPlan.from(MotionParams({'fps': fps}));
        expect(plan.fps, fps, reason: '$fps');
      }
    });

    test('P2: 없거나 지원하지 않는 값은 null(화면 주사율)', () {
      expect(MotionPlan.from(const MotionParams({})).fps, isNull);
      for (final bad in <Object?>[24, 40, 121, 240, 0, -10, '30', 30.5, true]) {
        final plan = MotionPlan.from(MotionParams({'fps': bad}));
        expect(plan.fps, isNull, reason: '$bad');
      }
    });

    test('P3: 프리셋은 펼친 모든 모션에 fps를 넘긴다', () {
      final atoms = [
        ...MotionPresets.expand('float', {'fps': 15}),
        ...MotionPresets.expand('tada', {'fps': 15}),
      ];
      for (final atom in atoms) {
        expect(MotionPlan.from(MotionParams(atom.params)).fps, 15);
      }
    });

    test('P4: animated_text 모션 계획도 fps를 옮긴다', () {
      final plan = TextEffects.all['rise']!.plan(
        const MotionParams({'fps': 20, '_count': 3}),
      );
      expect(plan.fps, 20);
    });
  });
}
