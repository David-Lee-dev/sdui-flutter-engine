import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/animated_text/animated_text_hangul_jamo.dart';

List<String> _rendered(String text) {
  final graphemes = text.characters.toList();
  return [
    for (final step in HangulJamo.jamoSteps(graphemes)) step.render(graphemes),
  ];
}

void main() {
  test('jamo keystrokes follow the IME reference sequence exactly', () {
    expect(_rendered('쇼핑몰 와 툭'), [
      'ㅅ',
      '쇼',
      '숖',
      '쇼피',
      '쇼핑',
      '쇼핑ㅁ',
      '쇼핑모',
      '쇼핑몰',
      '쇼핑몰 ',
      '쇼핑몰 ㅇ',
      '쇼핑몰 오',
      '쇼핑몰 와',
      '쇼핑몰 와 ',
      '쇼핑몰 와 ㅌ',
      '쇼핑몰 와 투',
      '쇼핑몰 와 툭',
    ]);
  });

  test(
    'compound finals split and initials that cannot be finals do not carry',
    () {
      expect(_rendered('닭'), ['ㄷ', '다', '달', '닭']);
      // ㄸ cannot be a final: no carry onto 아.
      expect(_rendered('아때'), ['ㅇ', '아', '아ㄸ', '아때']);
    },
  );

  test('non-Hangul graphemes take one keystroke each', () {
    expect(_rendered('a👍🏽b'), ['a', 'a👍🏽', 'a👍🏽b']);
    expect(HangulJamo.graphemeSteps(3), const [
      TypeStep(1),
      TypeStep(2),
      TypeStep(3),
    ]);
  });
}
