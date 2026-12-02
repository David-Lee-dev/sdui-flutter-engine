import 'package:flutter/widgets.dart';

import '../../util/props_resolver.dart';

/// Turns `text` / `rich_text` content props into Flutter text content.
///
/// Shared by `text`, `rich_text` and `animated_text` so the same template
/// value always becomes the same string or spans.
abstract final class TextContent {
  /// A `value` prop as displayed: non-null values are stringified leniently,
  /// `null` is the empty string.
  static String plain(Object? value) => value == null ? '' : value.toString();

  /// A `spans` prop as inline spans; malformed entries are ignored so one
  /// invalid fragment does not prevent the rest from rendering.
  static List<InlineSpan> spans(BuildContext context, Object? raw) =>
      raw is List
      ? <InlineSpan>[
          for (final span in raw)
            if (span is Map)
              TextSpan(
                text: (span['value'] ?? '').toString(),
                style: PropsResolver.textStyle(context, span['style']),
              ),
        ]
      : const <InlineSpan>[];
}
