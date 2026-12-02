import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../../log/engine_log.dart';
import '../../../../motion/_base.dart';
import 'animated_text_effects.dart';
import 'animated_text_units.dart';

/// The paragraph leaf of `animated_text`: a [Text] look-alike whose render
/// object paints [effect] at [progress].
///
/// Style resolution mirrors Flutter's [Text.build] (default text style merge,
/// bold text, text scaler, selection registrar, semantics label) in the API
/// subset shared by every supported Flutter version, so with [effect] at rest
/// it lays out and paints exactly like [Text] with the same arguments. Newer
/// Flutter's [Text] also applies the platform line-height / letter / word
/// spacing overrides and passes hyphenation and device pixel ratio to its
/// paragraph; this leaf does not.
class AnimatedParagraph extends StatelessWidget implements TextProgressLeaf {
  const AnimatedParagraph({
    super.key,
    this.data,
    this.span,
    required this.units,
    this.effect,
    this.params = const MotionParams({}),
    this.progress = 1,
    this.style,
    this.textAlign,
    this.textDirection,
    this.softWrap,
    this.overflow,
    this.maxLines,
    this.semanticsLabel,
  }) : assert(data != null || span != null);

  /// Plain content, like [Text.data].
  final String? data;

  /// Span content, like [Text.textSpan].
  final InlineSpan? span;

  /// The analysis of the content's plain text.
  final TextUnits units;

  /// The effect to paint; `null` paints the plain text.
  final TextMotion? effect;
  final MotionParams params;

  /// Effect progress, 0..1; 1 is the end state.
  final double progress;

  final TextStyle? style;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final bool? softWrap;
  final TextOverflow? overflow;
  final int? maxLines;
  final String? semanticsLabel;

  @override
  AnimatedParagraph at(double t) => AnimatedParagraph(
    key: key,
    data: data,
    span: span,
    units: units,
    effect: effect,
    params: params,
    progress: t,
    style: style,
    textAlign: textAlign,
    textDirection: textDirection,
    softWrap: softWrap,
    overflow: overflow,
    maxLines: maxLines,
    semanticsLabel: semanticsLabel,
  );

  @override
  Widget build(BuildContext context) {
    final defaultTextStyle = DefaultTextStyle.of(context);
    var effectiveTextStyle = style;
    if (style == null || style!.inherit) {
      effectiveTextStyle = defaultTextStyle.style.merge(style);
    }
    if (MediaQuery.boldTextOf(context)) {
      effectiveTextStyle = effectiveTextStyle!.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    final effectiveTextSpan = TextSpan(
      style: effectiveTextStyle,
      text: data,
      children: span != null ? <InlineSpan>[span!] : null,
    );
    final registrar = SelectionContainer.maybeOf(context);
    Widget result = _AnimatedRichText(
      key: ValueKey(effect?.repeats ?? false),
      textAlign: textAlign ?? defaultTextStyle.textAlign ?? TextAlign.start,
      textDirection: textDirection,
      softWrap: softWrap ?? defaultTextStyle.softWrap,
      overflow:
          overflow ?? effectiveTextStyle?.overflow ?? defaultTextStyle.overflow,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: maxLines ?? defaultTextStyle.maxLines,
      textWidthBasis: defaultTextStyle.textWidthBasis,
      textHeightBehavior:
          defaultTextStyle.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
      selectionRegistrar: registrar,
      selectionColor:
          DefaultSelectionStyle.of(context).selectionColor ??
          DefaultSelectionStyle.defaultColor,
      text: effectiveTextSpan,
      units: units,
      effect: effect,
      params: params,
      progress: progress,
      reduce: MediaQuery.maybeDisableAnimationsOf(context) ?? false,
    );
    if (registrar != null) {
      result = MouseRegion(
        cursor:
            DefaultSelectionStyle.of(context).mouseCursor ??
            SystemMouseCursors.text,
        child: result,
      );
    }
    if (semanticsLabel != null) {
      result = Semantics(
        textDirection: textDirection,
        label: semanticsLabel,
        child: ExcludeSemantics(child: result),
      );
    }
    return result;
  }
}

/// [RichText] whose render object is a [RenderAnimatedParagraph].
class _AnimatedRichText extends RichText {
  _AnimatedRichText({
    super.key,
    required super.text,
    super.textAlign,
    super.textDirection,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionRegistrar,
    super.selectionColor,
    required this.units,
    required this.effect,
    required this.params,
    required this.progress,
    required this.reduce,
  });

  final TextUnits units;
  final TextMotion? effect;
  final MotionParams params;
  final double progress;
  final bool reduce;

  @override
  RenderParagraph createRenderObject(BuildContext context) =>
      RenderAnimatedParagraph(
        text,
        textAlign: textAlign,
        textDirection: textDirection ?? Directionality.of(context),
        softWrap: softWrap,
        overflow: overflow,
        textScaler: textScaler,
        maxLines: maxLines,
        strutStyle: strutStyle,
        textWidthBasis: textWidthBasis,
        textHeightBehavior: textHeightBehavior,
        locale: locale ?? Localizations.maybeLocaleOf(context),
        registrar: selectionRegistrar,
        selectionColor: selectionColor,
        units: units,
        effect: effect,
        params: params,
        progress: progress,
        reduce: reduce,
        repaintBoundary: effect?.repeats ?? false,
      );

  @override
  void updateRenderObject(BuildContext context, RenderParagraph renderObject) {
    super.updateRenderObject(context, renderObject);
    // Units before progress: a content change is judged against the
    // progress it interrupts.
    (renderObject as RenderAnimatedParagraph)
      ..units = units
      ..effect = effect
      ..params = params
      ..reduce = reduce
      ..progress = progress;
  }
}

/// One cell's geometry: [clip] is the region it owns (edges extended to and
/// beyond the paint bounds), [core] its glyph box on its line.
final class _Cell {
  _Cell(this.info, this.clip, this.core);

  final TextCell info;
  final Rect clip;
  final Rect core;
}

/// One visual line's text extent.
final class _Line {
  _Line(this.left, this.right, this.top, this.bottom);

  final double left;
  final double right;
  final double top;
  final double bottom;
}

final class _Geometry {
  _Geometry(this.cells, this.lines);

  final List<_Cell> cells;
  final List<_Line> lines;
}

/// A [RenderParagraph] that paints an `animated_text` effect.
///
/// Only [paint] differs: layout, intrinsics, baselines, hit testing,
/// selection and semantics are the paragraph's own. Progress changes only
/// repaint. The plain text is painted once (no effect) when the effect is at
/// its end, under reduced motion, after a content change interrupted a run,
/// and — permanently until the content changes — when the content is
/// right-to-left, lines were ellipsized, the paragraph sits in a selection
/// area, or computing the effect's geometry failed.
class RenderAnimatedParagraph extends RenderParagraph {
  RenderAnimatedParagraph(
    super.text, {
    super.textAlign,
    required super.textDirection,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.locale,
    super.strutStyle,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    super.registrar,
    required TextUnits units,
    TextMotion? effect,
    MotionParams params = const MotionParams({}),
    double progress = 1,
    bool reduce = false,
    bool repaintBoundary = false,
  }) : _units = units,
       _effect = effect,
       _params = params,
       _progress = progress,
       _reduce = reduce,
       _boundary = repaintBoundary;

  /// Content above this many graphemes is drawn without an effect.
  static const maxGraphemes = 200;

  /// How far edge cells extend beyond the paint bounds, so shadows and
  /// italic overhang are not cut.
  static const _bleed = 1000.0;

  final bool _boundary;

  @override
  bool get isRepaintBoundary => _boundary;

  TextUnits get units => _units;
  TextUnits _units;
  set units(TextUnits value) {
    if (identical(value, _units)) return;
    final changed = value.text != _units.text;
    final remapped = changed || !listEquals(value.unitOf, _units.unitOf);
    _units = value;
    if (!remapped) return;
    // New content interrupts a running effect; before the start it is
    // simply adopted. A unit change alone only re-measures the cells.
    if (changed && _progress > 0 && _progress < 1) _interrupted = true;
    _failed = false;
    _invalidate();
    markNeedsPaint();
  }

  TextMotion? get effect => _effect;
  TextMotion? _effect;
  set effect(TextMotion? value) {
    if (identical(value, _effect)) return;
    _effect = value;
    markNeedsPaint();
  }

  MotionParams get params => _params;
  MotionParams _params;
  set params(MotionParams value) {
    _params = value;
    markNeedsPaint();
  }

  double get progress => _progress;
  double _progress;
  set progress(double value) {
    if (value == _progress) return;
    // A replay starts from zero; an interrupted run stays plain until then.
    if (value <= 0) _interrupted = false;
    _progress = value;
    markNeedsPaint();
  }

  bool get reduce => _reduce;
  bool _reduce;
  set reduce(bool value) {
    if (value == _reduce) return;
    _reduce = value;
    markNeedsPaint();
  }

  /// Whether a content change interrupted the run.
  bool _interrupted = false;

  /// Whether computing the effect failed for the current content.
  bool _failed = false;

  /// Whether the effect paints plain text for good (until content changes).
  bool get fallback =>
      _failed ||
      _units.rtl ||
      textDirection == TextDirection.rtl ||
      _units.graphemes.length > maxGraphemes ||
      alwaysNeedsCompositing ||
      (hasSize && didExceedMaxLines);

  _Geometry? _geometry;
  BoxConstraints? _geometryConstraints;
  Size? _geometrySize;

  final Map<TextStyle?, Map<String, TextPainter>> _glyphs = {};
  int _glyphCount = 0;

  void _invalidate() {
    _geometry = null;
    _clearGlyphs();
  }

  void _clearGlyphs() {
    for (final byText in _glyphs.values) {
      for (final painter in byText.values) {
        painter.dispose();
      }
    }
    _glyphs.clear();
    _glyphCount = 0;
  }

  @override
  void markNeedsLayout() {
    _invalidate();
    super.markNeedsLayout();
  }

  @override
  set text(InlineSpan value) {
    if (value != text) _invalidate();
    super.text = value;
  }

  @override
  set textAlign(TextAlign value) {
    if (value != textAlign) _invalidate();
    super.textAlign = value;
  }

  @override
  void dispose() {
    _clearGlyphs();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final effect = _effect;
    if (effect == null || _units.count == 0 || fallback) {
      super.paint(context, offset);
      return;
    }
    final atEnd = _reduce || _progress >= 1 || _interrupted;
    if (!effect.keepsDecoration &&
        (atEnd || (effect.restsAtStart && _progress <= 0))) {
      super.paint(context, offset);
      return;
    }

    final _Geometry geometry;
    final TextLooks looks;
    try {
      geometry = _geometryFor();
      looks = effect.looks(atEnd ? 1 : _progress, _params, _units);
    } catch (error) {
      _fail('geometry failed: ${error.runtimeType}');
      super.paint(context, offset);
      return;
    }

    final canvas = context.canvas;
    final depth = canvas.getSaveCount();
    try {
      _paintBands(canvas, offset, geometry, looks);
      if (looks.band != null) {
        super.paint(context, offset);
      } else {
        _paintCells(context, offset, geometry, looks);
      }
    } catch (error) {
      canvas.restoreToCount(depth);
      _fail('paint failed: ${error.runtimeType}');
      super.paint(context, offset);
    }
  }

  void _fail(String reason) {
    _failed = true;
    EngineLog.widget.stilled(this, 'animated_text', reason);
  }

  _Geometry _geometryFor() {
    if (_geometry != null &&
        _geometryConstraints == constraints &&
        _geometrySize == size) {
      return _geometry!;
    }
    _clearGlyphs();
    final geometry = _measure();
    _geometry = geometry;
    _geometryConstraints = constraints;
    _geometrySize = size;
    return geometry;
  }

  /// Partitions each visual line into contiguous cells, one per grapheme
  /// with its own selection box; graphemes without one join the previous
  /// cell (or the next, at the start).
  _Geometry _measure() {
    final units = _units;
    if (text.toPlainText(includeSemanticsLabels: false) != units.text) {
      throw StateError('content and units disagree');
    }

    // Pass 1: one box per grapheme that has one, grouped by visual line.
    final rows = <List<(int, Rect)>>[];
    var pendingFirst = -1;
    for (var i = 0; i < units.graphemes.length; i++) {
      final g = units.graphemes[i];
      if (g == '\n' || g == '\r\n') continue;
      final boxes = getBoxesForSelection(
        TextSelection(
          baseOffset: units.starts[i],
          extentOffset: units.starts[i + 1],
        ),
        boxHeightStyle: ui.BoxHeightStyle.max,
      );
      if (boxes.isEmpty) {
        if (rows.isEmpty && pendingFirst < 0) pendingFirst = i;
        continue;
      }
      var rect = boxes.first.toRect();
      for (final box in boxes.skip(1)) {
        rect = rect.expandToInclude(box.toRect());
      }
      final first = pendingFirst >= 0 ? pendingFirst : i;
      pendingFirst = -1;
      final row = rows.isEmpty ? null : rows.last;
      final sameLine =
          row != null &&
          (rect.top - row.last.$2.top).abs() < 0.5 &&
          rect.left >= row.last.$2.left - 0.5;
      if (sameLine) {
        row.add((first, rect));
      } else {
        rows.add([(first, rect)]);
      }
    }

    // Pass 2: cells tile each line; edge cells extend beyond the bounds.
    final cells = <_Cell>[];
    final lines = <_Line>[];
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      final top = row.first.$2.top;
      final bottom = row.first.$2.bottom;
      final clipTop = r == 0 ? -_bleed : top;
      final clipBottom = r == rows.length - 1
          ? size.height + _bleed
          : rows[r + 1].first.$2.top;
      lines.add(_Line(row.first.$2.left, row.last.$2.right, top, bottom));
      for (var c = 0; c < row.length; c++) {
        final (grapheme, rect) = row[c];
        final last = c == row.length - 1;
        final right = last ? rect.right : row[c + 1].$2.left;
        cells.add(
          _Cell(
            TextCell(
              grapheme: grapheme,
              text: units.graphemes[grapheme],
              unit: units.unitOf[grapheme],
              height: bottom - top,
            ),
            Rect.fromLTRB(
              c == 0 ? -_bleed : rect.left,
              clipTop,
              last ? size.width + _bleed : right,
              clipBottom,
            ),
            Rect.fromLTRB(rect.left, top, right, bottom),
          ),
        );
      }
    }
    return _Geometry(cells, lines);
  }

  void _paintBands(
    Canvas canvas,
    Offset offset,
    _Geometry geometry,
    TextLooks looks,
  ) {
    final band = looks.band;
    if (band == null) return;
    final paint = Paint()..color = looks.bandColor;
    final n = geometry.lines.length;
    for (var k = 0; k < n; k++) {
      final line = geometry.lines[k];
      final fraction = band(k, n);
      if (fraction <= 0) continue;
      final height = (line.bottom - line.top) * looks.bandHeight;
      canvas.drawRect(
        Rect.fromLTRB(
          line.left,
          line.bottom - height,
          line.left + (line.right - line.left) * fraction,
          line.bottom,
        ).shift(offset),
        paint,
      );
    }
  }

  void _paintCells(
    PaintingContext context,
    Offset offset,
    _Geometry geometry,
    TextLooks looks,
  ) {
    final canvas = context.canvas;
    for (final cell in geometry.cells) {
      final look = looks.look(cell.info);
      if (look.opacity <= 0 && look.substitute == null) continue;
      final clip = cell.clip.shift(offset);
      final core = cell.core.shift(offset);
      canvas.save();
      if (look.clipBeforeMove) {
        canvas.clipRect(
          Rect.fromLTRB(clip.left, core.top, clip.right, core.bottom),
        );
      }
      final center = core.center;
      if (look.dy != 0 || look.scale != 1 || look.squash != 1) {
        canvas
          ..translate(center.dx, center.dy + look.dy)
          ..scale(look.scale, look.scale * look.squash)
          ..translate(-center.dx, -center.dy);
      }
      // In the moved space: only the cell's own source region shows, so a
      // mask window never reveals a neighbouring line.
      canvas.clipRect(clip);
      final layered = look.opacity < 1 || look.blur > 0;
      if (layered) {
        final paint = Paint()
          ..color = Color.fromRGBO(0, 0, 0, look.opacity.clamp(0.0, 1.0));
        if (look.blur > 0) {
          paint.imageFilter = ui.ImageFilter.blur(
            sigmaX: look.blur,
            sigmaY: look.blur,
          );
        }
        canvas.saveLayer(null, paint);
      }
      final tile = look.tile;
      if (tile != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(core.deflate(0.5), const Radius.circular(3)),
          Paint()..color = tile,
        );
      }
      final substitute = look.substitute;
      if (substitute != null) {
        canvas.clipRect(core);
        final painter = _glyph(substitute, cell.info.grapheme);
        painter.paint(
          canvas,
          center - Offset(painter.width / 2, painter.height / 2),
        );
      } else {
        super.paint(context, offset);
      }
      if (layered) canvas.restore();
      canvas.restore();
    }
    _paintCaret(canvas, offset, geometry, looks);
  }

  void _paintCaret(
    Canvas canvas,
    Offset offset,
    _Geometry geometry,
    TextLooks looks,
  ) {
    final after = looks.caretAfter;
    if (after == null || geometry.cells.isEmpty) return;
    _Cell? host;
    for (final cell in geometry.cells) {
      if (cell.info.grapheme > after) break;
      host = cell;
    }
    final style = _styleAt(_units.starts[host?.info.grapheme ?? 0]);
    final core = (host ?? geometry.cells.first).core;
    final x = host == null ? core.left : core.right;
    final fontSize = textScaler.scale(style?.fontSize ?? 14);
    final width = (fontSize * 0.08).clamp(1.5, 4.0);
    canvas.drawRect(
      Rect.fromLTWH(x, core.top, width, core.height).shift(offset),
      Paint()
        ..color = looks.caretColor ?? style?.color ?? const Color(0xFF000000),
    );
  }

  /// A cached painter for [glyph] in the style at grapheme [index].
  TextPainter _glyph(String glyph, int index) {
    final style = _styleAt(_units.starts[index]);
    final byText = _glyphs.putIfAbsent(style, () => {});
    final cached = byText[glyph];
    if (cached != null) return cached;
    if (_glyphCount >= 512) _clearGlyphs();
    final painter = TextPainter(
      text: TextSpan(text: glyph, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      maxLines: 1,
    )..layout();
    _glyphs.putIfAbsent(style, () => {})[glyph] = painter;
    _glyphCount++;
    return painter;
  }

  /// The effective style of the text at UTF-16 [offset].
  TextStyle? _styleAt(int offset) {
    var position = 0;
    TextStyle? found;
    bool visit(InlineSpan span, TextStyle? inherited) {
      final style = inherited == null
          ? span.style
          : (span.style == null ? inherited : inherited.merge(span.style));
      if (span is! TextSpan) {
        position += 1;
        return position > offset;
      }
      final own = span.text;
      if (own != null) {
        if (offset < position + own.length) {
          found = style;
          return true;
        }
        position += own.length;
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        if (visit(child, style)) return true;
      }
      return false;
    }

    visit(text, null);
    return found;
  }
}
