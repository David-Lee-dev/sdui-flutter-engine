import 'package:flutter/widgets.dart';

import '../../../../log/engine_log.dart';
import '../../../../motion/_base.dart';
import '../../../../util/props_resolver.dart';
import '../../../../wrapper/motion.dart';
import '../../../../wrapper/presence.dart';
import '../../../util/text_content.dart';
import 'animated_text_paragraph.dart';
import 'animated_text_effects.dart';
import 'animated_text_units.dart';

/// `animated_text` — Draws `text` / `rich_text` content with a per-unit effect (grapheme, word, line or Hangul jamo).
///
/// The text is laid out once, exactly like `text` (or `rich_text` when
/// `spans` is a list; `spans` wins over `value`), and only painting differs,
/// so line breaks, size, baseline and semantics are the plain text's. The
/// accessibility label is the full text (or `semantics_label`) throughout.
///
/// `effect.type` is one of rise, fade, blur, pop, typewriter, scramble,
/// split_flap, wave, highlight, mask. `effect` also takes the `_motion`
/// schedule keys `delay`, `curve`, `trigger`, `on` (enter | exit | both),
/// `start`, `repeat`, `repeat_delay`, `exit_delay`; the run length comes from
/// the content (unit count, keystrokes or lines), and `curve` shapes each
/// unit's own movement. The text is drawn plainly, without an effect, when
/// `effect` is missing or its type is unknown, when the content is empty or
/// longer than 200 graphemes, when the run would exceed 10 seconds, under
/// reduced motion (end state), for right-to-left content, when lines are
/// ellipsized, and inside a selection area. Every effect ends on the plain
/// text, except `highlight`, whose band stays.
///
/// ```yaml
/// _type: animated_text
/// value: "툭머니와 툭포인트,\n어떻게 다를까요?"
/// style: { font_size: 22, font_weight: w700 }
/// effect: { type: typewriter, unit: jamo, speed: 40, delay: 200 }
/// ```
///
/// Props:
/// - `value` (`dynamic`, default `null`) — displayed text value, stringified leniently.
/// - `spans` (`list`, default `null`) — inline span maps containing `value` and optional `style`; wins over `value`.
/// - `style` (`textStyle`, default `null`) — text style applied to the content.
/// - `text_align` (`textAlign`, default `null`) — horizontal alignment of text within each line. Values: left | right | center | justify | start | end.
/// - `max_lines` (`integer`, default `null`) — maximum number of displayed lines.
/// - `overflow` (`textOverflow`, default `null`) — handling used when text exceeds its bounds. Values: clip | fade | ellipsis | visible.
/// - `soft_wrap` (`flag`, default `null`) — allows text to wrap at soft line breaks.
/// - `text_direction` (`textDirection`, default `null`) — resolves start/end ordering and alignment. Values: ltr | rtl.
/// - `semantics_label` (`text`, default `null`) — accessibility label.
/// - `effect` (`map`, default `null`) — the effect: `type` plus its own keys and the schedule keys.
///
/// Child: none.
final class AnimatedTextWidget {
  const AnimatedTextWidget._();

  /// Longest run an effect may take; a longer one is drawn plainly.
  static const maxLength = Duration(seconds: 10);

  static Widget build(
    BuildContext context,
    Map<String, Object?> props,
    List<Widget> children,
  ) {
    final spansRaw = props['spans'];
    final String? data;
    final InlineSpan? span;
    if (spansRaw is List) {
      data = null;
      span = TextSpan(children: TextContent.spans(context, spansRaw));
    } else {
      data = TextContent.plain(props['value']);
      span = null;
    }
    final plain = data ?? span!.toPlainText(includeSemanticsLabels: false);

    final raw = props['effect'];
    final options = raw is Map
        ? <String, Object?>{
            for (final entry in raw.entries) '${entry.key}': entry.value,
          }
        : null;
    final type = options?['type'];
    final effect = type is String ? TextEffects.all[type] : null;
    if (options != null && effect == null) {
      EngineLog.widget.stilled(
        context,
        'animated_text',
        'unknown effect "$type"',
      );
    }
    final unitParams = MotionParams(options ?? const {});
    final units = TextUnits.of(
      plain,
      unit: effect?.unit(unitParams) ?? TextUnit.grapheme,
      jamo: effect?.jamo(unitParams) ?? false,
    );
    final params = MotionParams({
      ...?options,
      '_count': units.count,
      '_steps': units.steps.length,
      '_lines': units.lines,
    });

    final animates =
        effect != null &&
        units.count > 0 &&
        units.graphemes.length <= RenderAnimatedParagraph.maxGraphemes &&
        effect.length(params) <= maxLength;
    if (effect != null && !animates && units.count > 0) {
      EngineLog.widget.stilled(
        context,
        'animated_text',
        'effect "$type" disabled: over 200 graphemes or 10 s',
      );
    }

    final leaf = AnimatedParagraph(
      data: data,
      span: span,
      units: units,
      effect: animates ? effect : null,
      params: params,
      style: PropsResolver.textStyle(context, props['style']),
      textAlign: PropsResolver.textAlign(props['text_align']),
      maxLines: PropsResolver.integer(props['max_lines']),
      overflow: PropsResolver.textOverflow(props['overflow']),
      softWrap: PropsResolver.flag(props['soft_wrap']),
      textDirection: PropsResolver.textDirection(props['text_direction']),
      semanticsLabel: PropsResolver.text(props['semantics_label']),
    );
    if (!animates) return leaf;

    return MotionWrapper(
      motion: effect,
      params: params,
      phase: switch (options?['on']) {
        'exit' => MotionPhase.exit,
        'both' => MotionPhase.both,
        _ => MotionPhase.enter,
      },
      repaintBoundary: false,
      child: leaf,
    );
  }
}
