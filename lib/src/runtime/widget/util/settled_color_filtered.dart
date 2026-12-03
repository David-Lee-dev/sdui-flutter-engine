import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [ColorFiltered] that pushes its `ColorFilterLayer` only while [enabled].
///
/// Callers disable it when the filter is an exact no-op, so a settled effect
/// costs no layer; the render object never changes type, so toggling never
/// remounts the child.
class SettledColorFiltered extends ColorFiltered {
  const SettledColorFiltered({
    super.key,
    required super.colorFilter,
    required this.enabled,
    super.child,
  });

  final bool enabled;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSettledColorFilter(colorFilter, enabled);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderSettledColorFilter)
      ..colorFilter = colorFilter
      ..enabled = enabled;
  }
}

/// Flutter's private `_ColorFilterRenderObject` with an off switch.
class _RenderSettledColorFilter extends RenderProxyBox {
  _RenderSettledColorFilter(this._colorFilter, this._enabled);

  ColorFilter _colorFilter;
  set colorFilter(ColorFilter value) {
    if (value == _colorFilter) return;
    _colorFilter = value;
    markNeedsPaint();
  }

  bool _enabled;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _enabled;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_enabled) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushColorFilter(
      offset,
      _colorFilter,
      super.paint,
      oldLayer: layer as ColorFilterLayer?,
    );
  }
}
