import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../../motion/_base.dart';
import '../../../../util/engine_curve.dart';
import '../../../../util/props_resolver.dart';
import 'animated_text_hangul_jamo.dart';
import 'animated_text_units.dart';

/// One painted cell of an animated paragraph, as the effect sees it.
final class TextCell {
  const TextCell({
    required this.grapheme,
    required this.text,
    required this.unit,
    required this.height,
  });

  /// Index of the cell's first grapheme.
  final int grapheme;

  /// The cell's first grapheme.
  final String text;

  /// Unit index of the cell's first grapheme.
  final int unit;

  /// Height of the cell's visual line.
  final double height;
}

/// How one cell is drawn at a moment of the effect.
final class CellLook {
  const CellLook({
    this.opacity = 1,
    this.dy = 0,
    this.scale = 1,
    this.squash = 1,
    this.blur = 0,
    this.substitute,
    this.tile,
    this.clipBeforeMove = false,
  });

  static const rest = CellLook();
  static const hidden = CellLook(opacity: 0);

  /// 0..1; below 1 the cell is drawn through an opacity layer.
  final double opacity;

  /// Vertical offset in logical pixels.
  final double dy;

  /// Uniform scale about the cell centre.
  final double scale;

  /// Extra vertical scale about the cell centre (a flipping flap).
  final double squash;

  /// Gaussian blur sigma; above 0 the cell is drawn through a blur layer.
  final double blur;

  /// Glyph drawn instead of the cell's own text.
  final String? substitute;

  /// Tile colour drawn behind the cell (a split flap).
  final Color? tile;

  /// Whether the clip stays in place while the cell moves (a mask).
  final bool clipBeforeMove;
}

/// What an effect draws for one progress value.
final class TextLooks {
  const TextLooks(
    this.look, {
    this.caretAfter,
    this.caretColor,
    this.band,
    this.bandColor = const Color(0x00000000),
    this.bandHeight = 0,
  });

  /// The look of each cell.
  final CellLook Function(TextCell cell) look;

  /// Grapheme index the caret follows (-1 = before the first); `null` for
  /// no caret.
  final int? caretAfter;

  /// Caret colour; `null` uses the text colour.
  final Color? caretColor;

  /// For `highlight`: the drawn fraction (0..1) of visual line `line` of
  /// `lines`; `null` draws no band.
  final double Function(int line, int lines)? band;

  /// Band colour.
  final Color bandColor;

  /// Band height as a fraction of the line height, from the line bottom.
  final double bandHeight;
}

/// The paragraph leaf a [TextMotion] frame drives: it paints itself at a
/// progress.
abstract interface class TextProgressLeaf implements Widget {
  /// This leaf at progress [t].
  Widget at(double t);
}

/// An `animated_text` effect: a [Motion] whose frame hands progress straight
/// to the [TextProgressLeaf] the widget built, which paints it.
///
/// The plan's duration is derived from content counts the widget put in the
/// params (`_count`, `_steps`, `_lines`), and its curve is always linear:
/// the template's `curve` shapes each unit's own interpolation in [looks].
/// Only the schedule keys of [MotionPlan.from] are reused.
abstract class TextMotion extends Motion {
  const TextMotion();

  /// The unit the effect animates by for [p].
  TextUnit unit(MotionParams p) =>
      TextUnit.parse(p.raw('unit'), TextUnit.grapheme);

  /// Whether Hangul is typed keystroke by keystroke.
  bool jamo(MotionParams p) => false;

  /// Whether the effect repeats unless `repeat` says otherwise.
  bool get repeats => false;

  /// Whether progress 0 also shows the plain text (a wave at rest).
  bool get restsAtStart => false;

  /// Whether the end state draws a decoration besides the plain text.
  bool get keepsDecoration => false;

  /// The run length (one leg when repeating) for the counts in [p].
  Duration length(MotionParams p);

  /// What to draw at progress [t] (0 < t < 1 unless [keepsDecoration]).
  TextLooks looks(double t, MotionParams p, TextUnits units);

  static int count(MotionParams p, String key) =>
      math.max(0, p.number(key, 0).toInt());

  @override
  MotionPlan plan(MotionParams p) {
    final s = MotionPlan.from(p, repeat: repeats);
    return MotionPlan(
      duration: length(p),
      delay: s.delay,
      repeat: s.repeat,
      repeatCount: s.repeatCount,
      reverse: s.reverse,
      repeatDelay: s.repeatDelay,
      trigger: s.trigger,
      startAtMount: s.startAtMount,
      exitDelay: s.exitDelay,
      fps: s.fps,
    );
  }

  @override
  Widget frame(BuildContext context, double t, Widget child, MotionParams p) =>
      (child as TextProgressLeaf).at(t);
}

/// Units start [stagger] apart and each runs for [perUnit].
abstract class StaggeredTextMotion extends TextMotion {
  const StaggeredTextMotion();

  Duration get defaultDuration;

  Duration get defaultStagger => const Duration(milliseconds: 30);

  Curve get defaultCurve => Curves.easeOutCubic;

  /// The content count the stagger spreads over.
  int units(MotionParams p) => TextMotion.count(p, '_count');

  /// One unit's duration; a spring curve name without `duration` runs for
  /// its settle time.
  Duration perUnit(MotionParams p) => p.duration(
    'duration',
    EngineCurve.settleDuration(p.raw('curve')) ?? defaultDuration,
  );

  Duration stagger(MotionParams p) => p.duration('stagger', defaultStagger);

  @override
  Duration length(MotionParams p) =>
      perUnit(p) + stagger(p) * math.max(0, units(p) - 1);

  /// The look of a cell whose unit is at curved progress [v].
  CellLook lookAt(double v, MotionParams p, TextCell cell);

  @override
  TextLooks looks(double t, MotionParams p, TextUnits units) {
    final total = length(p).inMicroseconds;
    final per = perUnit(p).inMicroseconds;
    final gap = stagger(p).inMicroseconds;
    final curve = p.curve('curve', defaultCurve);
    final elapsed = t * total;
    return TextLooks((cell) {
      final local = per <= 0
          ? (elapsed >= gap * cell.unit ? 1.0 : 0.0)
          : ((elapsed - gap * cell.unit) / per).clamp(0.0, 1.0);
      if (local >= 1) return CellLook.rest;
      return lookAt(curve.transform(local), p, cell);
    });
  }
}

final class RiseTextMotion extends StaggeredTextMotion {
  const RiseTextMotion();

  @override
  String get type => 'rise';

  @override
  Duration get defaultDuration => const Duration(milliseconds: 500);

  @override
  CellLook lookAt(double v, MotionParams p, TextCell cell) => CellLook(
    opacity: v.clamp(0.0, 1.0),
    dy: (1 - v) * p.number('distance', 14).toDouble(),
  );
}

final class FadeTextMotion extends StaggeredTextMotion {
  const FadeTextMotion();

  @override
  String get type => 'fade';

  @override
  Duration get defaultDuration => const Duration(milliseconds: 400);

  @override
  Curve get defaultCurve => Curves.easeOut;

  @override
  CellLook lookAt(double v, MotionParams p, TextCell cell) =>
      CellLook(opacity: v.clamp(0.0, 1.0));
}

final class BlurTextMotion extends StaggeredTextMotion {
  const BlurTextMotion();

  @override
  String get type => 'blur';

  @override
  Duration get defaultDuration => const Duration(milliseconds: 500);

  @override
  Curve get defaultCurve => Curves.easeOut;

  @override
  CellLook lookAt(double v, MotionParams p, TextCell cell) => CellLook(
    opacity: v.clamp(0.0, 1.0),
    blur: math.max(0, (1 - v) * p.number('blur', 8).toDouble()),
  );
}

final class PopTextMotion extends StaggeredTextMotion {
  const PopTextMotion();

  @override
  String get type => 'pop';

  @override
  Duration get defaultDuration => const Duration(milliseconds: 450);

  @override
  Curve get defaultCurve => Curves.easeOutBack;

  @override
  CellLook lookAt(double v, MotionParams p, TextCell cell) => CellLook(
    opacity: (v * 2).clamp(0.0, 1.0),
    scale: math.max(0, 0.4 + 0.6 * v),
  );
}

/// Each explicit line slides up from under its own (fixed) clip.
final class MaskTextMotion extends StaggeredTextMotion {
  const MaskTextMotion();

  @override
  String get type => 'mask';

  @override
  TextUnit unit(MotionParams p) => TextUnit.line;

  @override
  int units(MotionParams p) => TextMotion.count(p, '_lines');

  @override
  Duration get defaultDuration => const Duration(milliseconds: 600);

  @override
  Duration get defaultStagger => const Duration(milliseconds: 120);

  @override
  CellLook lookAt(double v, MotionParams p, TextCell cell) =>
      CellLook(dy: (1 - v) * cell.height, clipBeforeMove: true);
}

/// Per-glyph vertical sine offset, phase-shifted by [stagger]; one leg is
/// one period (`duration`), repeating by default.
final class WaveTextMotion extends TextMotion {
  const WaveTextMotion();

  @override
  String get type => 'wave';

  @override
  bool get repeats => true;

  @override
  bool get restsAtStart => true;

  @override
  TextUnit unit(MotionParams p) => TextUnit.grapheme;

  @override
  Duration length(MotionParams p) =>
      p.duration('duration', const Duration(milliseconds: 1200));

  @override
  TextLooks looks(double t, MotionParams p, TextUnits units) {
    final period = length(p).inMicroseconds;
    final gap = p
        .duration('stagger', const Duration(milliseconds: 60))
        .inMicroseconds;
    final amplitude = p.number('amplitude', 4).toDouble();
    return TextLooks((cell) {
      final phase = period <= 0 ? 0.0 : cell.unit * gap / period;
      return CellLook(dy: -amplitude * math.sin(2 * math.pi * (t - phase)));
    });
  }
}

/// Units appear one keystroke at a time; progress maps linearly to the
/// keystroke count.
final class TypewriterTextMotion extends TextMotion {
  const TypewriterTextMotion();

  @override
  String get type => 'typewriter';

  @override
  TextUnit unit(MotionParams p) => TextUnit.grapheme;

  @override
  bool jamo(MotionParams p) => p.raw('unit') == 'jamo';

  Duration _speed(MotionParams p) =>
      p.duration('speed', const Duration(milliseconds: 50));

  @override
  Duration length(MotionParams p) => _speed(p) * TextMotion.count(p, '_steps');

  @override
  TextLooks looks(double t, MotionParams p, TextUnits units) {
    final steps = units.steps;
    final done = math.min(steps.length, (t * steps.length).floor());
    final step = done == 0 ? const TypeStep(0) : steps[done - 1];
    final caret = p.flag('caret', fallback: false);
    final elapsedMs = t * length(p).inMilliseconds;
    final blinkOn = (elapsedMs ~/ 500).isEven;
    return TextLooks(
      (cell) {
        if (cell.grapheme < step.full) return CellLook.rest;
        if (cell.grapheme == step.full && step.partial != null) {
          return CellLook(substitute: step.partial);
        }
        return CellLook.hidden;
      },
      caretAfter: caret && blinkOn
          ? (step.partial != null ? step.full : step.full - 1)
          : null,
      caretColor: PropsResolver.color(p.raw('caret_color')),
    );
  }
}

/// Deterministic glyph noise for `scramble` and `split_flap`.
abstract final class _Noise {
  static const _latin = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

  static int _mix(int a, int b) {
    var h = (a * 0x2C1B3C6D + b * 0x297A2D39 + 0x165667B1) & 0x7FFFFFFF;
    h ^= h >> 15;
    h = (h * 0x2C1B3C6D) & 0x7FFFFFFF;
    h ^= h >> 13;
    return h;
  }

  /// A random glyph for the cell at [index] in time bucket [bucket]: a
  /// Hangul syllable for a Hangul cell, otherwise A–Z0–9.
  static String glyph(String original, int index, int bucket) {
    final h = _mix(index, bucket);
    if (HangulJamo.isSyllable(original)) {
      return String.fromCharCode(0xAC00 + h % 11172);
    }
    return _latin[h % _latin.length];
  }
}

/// Cells cycle random glyphs and lock left to right, one every `speed` ms
/// after `cycles` frames.
abstract class _NoiseTextMotion extends TextMotion {
  const _NoiseTextMotion();

  Duration get defaultSpeed;

  int get defaultCycles;

  @override
  TextUnit unit(MotionParams p) => TextUnit.grapheme;

  Duration _speed(MotionParams p) => p.duration('speed', defaultSpeed);

  int _cycles(MotionParams p) =>
      p.number('cycles', defaultCycles).toInt().clamp(0, 1000);

  @override
  Duration length(MotionParams p) =>
      _speed(p) * (math.max(0, TextMotion.count(p, '_count') - 1) + _cycles(p));

  CellLook spinning(String glyph, double flip, MotionParams p);

  @override
  TextLooks looks(double t, MotionParams p, TextUnits units) {
    final speed = _speed(p).inMicroseconds;
    final cycles = _cycles(p);
    final elapsed = t * length(p).inMicroseconds;
    final frames = speed <= 0 ? double.infinity : elapsed / speed;
    return TextLooks((cell) {
      if (cell.text.trim().isEmpty) return CellLook.rest;
      if (frames >= cell.unit + cycles) return CellLook.rest;
      final bucket = frames.floor();
      return spinning(
        _Noise.glyph(cell.text, cell.grapheme, bucket),
        frames - bucket,
        p,
      );
    });
  }
}

final class ScrambleTextMotion extends _NoiseTextMotion {
  const ScrambleTextMotion();

  @override
  String get type => 'scramble';

  @override
  Duration get defaultSpeed => const Duration(milliseconds: 40);

  @override
  int get defaultCycles => 8;

  @override
  CellLook spinning(String glyph, double flip, MotionParams p) =>
      CellLook(substitute: glyph);
}

final class SplitFlapTextMotion extends _NoiseTextMotion {
  const SplitFlapTextMotion();

  @override
  String get type => 'split_flap';

  @override
  Duration get defaultSpeed => const Duration(milliseconds: 60);

  @override
  int get defaultCycles => 10;

  @override
  CellLook spinning(String glyph, double flip, MotionParams p) => CellLook(
    substitute: glyph,
    tile: p.color('flap_color', const Color(0x1F000000)),
    squash: math.max(0.05, (math.cos(math.pi * flip)).abs()),
  );
}

/// A marker band sweeps behind the text, visual line by visual line; the
/// band stays in the end state.
final class HighlightTextMotion extends TextMotion {
  const HighlightTextMotion();

  @override
  String get type => 'highlight';

  @override
  TextUnit unit(MotionParams p) => TextUnit.line;

  @override
  bool get keepsDecoration => true;

  @override
  Duration length(MotionParams p) =>
      p.duration('duration', const Duration(milliseconds: 600)) *
      math.max(1, TextMotion.count(p, '_lines'));

  @override
  TextLooks looks(double t, MotionParams p, TextUnits units) {
    final curve = p.curve('curve', Curves.easeInOut);
    return TextLooks(
      (_) => CellLook.rest,
      band: (line, lines) =>
          curve.transform((t * lines - line).clamp(0.0, 1.0)),
      bandColor: p.color('color', const Color(0x66FFD54F)),
      bandHeight: p.number('height', 0.4).toDouble().clamp(0.0, 1.0),
    );
  }
}

/// The built-in effects by `effect.type`.
abstract final class TextEffects {
  static const Map<String, TextMotion> all = {
    'rise': RiseTextMotion(),
    'fade': FadeTextMotion(),
    'blur': BlurTextMotion(),
    'pop': PopTextMotion(),
    'typewriter': TypewriterTextMotion(),
    'scramble': ScrambleTextMotion(),
    'split_flap': SplitFlapTextMotion(),
    'wave': WaveTextMotion(),
    'highlight': HighlightTextMotion(),
    'mask': MaskTextMotion(),
  };
}
