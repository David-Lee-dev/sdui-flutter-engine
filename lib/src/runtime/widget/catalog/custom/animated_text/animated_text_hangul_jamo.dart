/// One typewriter keystroke: the first [full] graphemes are shown as they
/// are, and the grapheme at index [full] (if any) shows [partial] instead.
///
/// [partial] is either a syllable still being assembled or, for the IME
/// final-consonant carry, the previous syllable with the next initial
/// borrowed as its final (in which case the grapheme at [full] is that
/// previous syllable).
final class TypeStep {
  const TypeStep(this.full, [this.partial]);

  final int full;
  final String? partial;

  /// The visible string after this keystroke, given the content [graphemes].
  String render(List<String> graphemes) =>
      graphemes.take(full).join() + (partial ?? '');

  @override
  bool operator ==(Object other) =>
      other is TypeStep && other.full == full && other.partial == partial;

  @override
  int get hashCode => Object.hash(full, partial);

  @override
  String toString() => 'TypeStep($full, $partial)';
}

/// Keystroke sequences for the `typewriter` effect.
///
/// Hangul syllables (U+AC00–U+D7A3) are decomposed with Unicode arithmetic
/// only (19 initials × 21 medials × 28 finals) and assembled like a Korean
/// IME: initial → compound vowel halves → syllable without final → compound
/// final halves → full syllable. When a syllable without a final is followed
/// directly by a syllable whose initial can be a final, that initial is first
/// shown as the previous syllable's final (쇼 → 숖 → 쇼피 → 쇼핑).
abstract final class HangulJamo {
  static const _base = 0xAC00;
  static const _last = 0xD7A3;

  /// Compatibility jamo for each of the 19 initials.
  static const _initialJamo = [
    0x3131, 0x3132, 0x3134, 0x3137, 0x3138, 0x3139, 0x3141, 0x3142, 0x3143, //
    0x3145, 0x3146, 0x3147, 0x3148, 0x3149, 0x314A, 0x314B, 0x314C, 0x314D,
    0x314E,
  ];

  /// Final index each initial takes when borrowed as a final; 0 = cannot.
  static const _initialAsFinal = [
    1, 2, 4, 7, 0, 8, 16, 17, 0, 19, 20, 21, 22, 0, 23, 24, 25, 26, 27, //
  ];

  /// First half of a compound medial (ㅘ → ㅗ, ...).
  static const _medialHead = {
    9: 8,
    10: 8,
    11: 8,
    14: 13,
    15: 13,
    16: 13,
    19: 18,
  };

  /// First half of a compound final (ㄺ → ㄹ, ...).
  static const _finalHead = {
    3: 1, 5: 4, 6: 4, 9: 8, 10: 8, 11: 8, 12: 8, 13: 8, 14: 8, 15: 8, 18: 17, //
  };

  /// Whether [grapheme] is a single precomposed Hangul syllable.
  static bool isSyllable(String grapheme) {
    if (grapheme.length != 1) return false;
    final c = grapheme.codeUnitAt(0);
    return c >= _base && c <= _last;
  }

  /// One keystroke per grapheme.
  static List<TypeStep> graphemeSteps(int count) => [
    for (var i = 0; i < count; i++) TypeStep(i + 1),
  ];

  /// IME-style keystrokes for [graphemes]; non-Hangul graphemes take one.
  static List<TypeStep> jamoSteps(List<String> graphemes) {
    final steps = <TypeStep>[];
    for (var i = 0; i < graphemes.length; i++) {
      final g = graphemes[i];
      if (!isSyllable(g)) {
        steps.add(TypeStep(i + 1));
        continue;
      }
      final code = g.codeUnitAt(0) - _base;
      final initial = code ~/ 588;
      final medial = (code % 588) ~/ 28;
      final finalIndex = code % 28;

      final carry = _carryFrom(graphemes, i, initial);
      if (carry != null) {
        steps.add(TypeStep(i - 1, carry));
      } else {
        steps.add(TypeStep(i, String.fromCharCode(_initialJamo[initial])));
      }
      final medialHead = _medialHead[medial];
      if (medialHead != null) {
        steps.add(TypeStep(i, _compose(initial, medialHead, 0)));
      }
      if (finalIndex == 0) {
        steps.add(TypeStep(i + 1));
        continue;
      }
      steps.add(TypeStep(i, _compose(initial, medial, 0)));
      final finalHead = _finalHead[finalIndex];
      if (finalHead != null) {
        steps.add(TypeStep(i, _compose(initial, medial, finalHead)));
      }
      steps.add(TypeStep(i + 1));
    }
    return steps;
  }

  /// The previous syllable with [initial] borrowed as its final, when the
  /// grapheme before [index] is a syllable without a final and [initial]
  /// can be a final.
  static String? _carryFrom(List<String> graphemes, int index, int initial) {
    if (index == 0) return null;
    final borrowed = _initialAsFinal[initial];
    if (borrowed == 0) return null;
    final prev = graphemes[index - 1];
    if (!isSyllable(prev)) return null;
    final code = prev.codeUnitAt(0) - _base;
    if (code % 28 != 0) return null;
    return String.fromCharCode(_base + code + borrowed);
  }

  static String _compose(int initial, int medial, int finalIndex) =>
      String.fromCharCode(_base + initial * 588 + medial * 28 + finalIndex);
}
