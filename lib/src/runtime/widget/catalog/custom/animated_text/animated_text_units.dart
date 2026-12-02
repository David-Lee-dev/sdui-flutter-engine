import 'package:flutter/widgets.dart';

import 'animated_text_hangul_jamo.dart';

/// How an `animated_text` effect splits its content into animated units.
enum TextUnit {
  /// Each non-whitespace grapheme is a unit.
  grapheme,

  /// Each run of non-whitespace graphemes is a unit.
  word,

  /// Each explicit `\n` line is a unit; soft-wrapped visual lines of one
  /// hard line move together.
  line;

  /// The unit named [raw], or [fallback] for anything else.
  static TextUnit parse(Object? raw, TextUnit fallback) => switch (raw) {
    'grapheme' => grapheme,
    'word' => word,
    'line' => line,
    _ => fallback,
  };
}

/// The string-based analysis of one `animated_text` content: graphemes,
/// their UTF-16 offsets, the unit each belongs to and the typewriter
/// keystrokes.
///
/// It is computed once per build from the same content object the paragraph
/// lays out, so counts used for timing and indices used for painting agree.
final class TextUnits {
  TextUnits._({
    required this.text,
    required this.graphemes,
    required this.starts,
    required this.unitOf,
    required this.count,
    required this.lines,
    required this.steps,
    required this.rtl,
  });

  /// Analyzes [text] by [unit]; [jamo] assembles Hangul keystroke by
  /// keystroke instead of one keystroke per grapheme.
  factory TextUnits.of(
    String text, {
    TextUnit unit = TextUnit.grapheme,
    bool jamo = false,
  }) {
    final graphemes = text.characters.toList(growable: false);
    final starts = <int>[0];
    for (final g in graphemes) {
      starts.add(starts.last + g.length);
    }

    final unitOf = List<int>.filled(graphemes.length, 0);
    var count = 0;
    var line = 0;
    var inWord = false;
    for (var i = 0; i < graphemes.length; i++) {
      final g = graphemes[i];
      final blank = g.trim().isEmpty;
      switch (unit) {
        case TextUnit.grapheme:
          // Whitespace takes the index of the next visible grapheme.
          unitOf[i] = count;
          if (!blank) count++;
        case TextUnit.word:
          if (!blank && !inWord) count++;
          inWord = !blank;
          unitOf[i] = blank ? count : count - 1;
        case TextUnit.line:
          unitOf[i] = line;
          if (g == '\n' || g == '\r\n') line++;
      }
    }
    if (unit == TextUnit.line) count = graphemes.isEmpty ? 0 : line + 1;
    final last = count == 0 ? 0 : count - 1;
    for (var i = 0; i < unitOf.length; i++) {
      unitOf[i] = unitOf[i].clamp(0, last);
    }

    return TextUnits._(
      text: text,
      graphemes: graphemes,
      starts: starts,
      unitOf: unitOf,
      count: count,
      lines: graphemes.isEmpty
          ? 0
          : 1 + graphemes.where((g) => g == '\n' || g == '\r\n').length,
      steps: jamo
          ? HangulJamo.jamoSteps(graphemes)
          : HangulJamo.graphemeSteps(graphemes.length),
      rtl: _strongRtl.hasMatch(text),
    );
  }

  /// Hebrew, Arabic, Syriac, Thaana, NKo and their presentation forms.
  static final _strongRtl = RegExp(
    r'[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFF]',
    unicode: true,
  );

  /// The content's plain text.
  final String text;

  /// The content split into extended grapheme clusters.
  final List<String> graphemes;

  /// UTF-16 start offset of each grapheme, plus the end offset last.
  final List<int> starts;

  /// Unit index of each grapheme, clamped to `[0, count - 1]`.
  final List<int> unitOf;

  /// Number of units; 0 when the content has nothing to animate.
  final int count;

  /// Number of explicit `\n` lines; 0 for empty content.
  final int lines;

  /// Typewriter keystrokes, one state per keystroke.
  final List<TypeStep> steps;

  /// Whether the content has strong right-to-left characters.
  final bool rtl;
}
