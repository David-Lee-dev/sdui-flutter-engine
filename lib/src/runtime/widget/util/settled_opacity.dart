import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [Opacity] that composites only while the alpha is partial.
///
/// At alpha 255 the child paints straight into the parent's picture (no
/// `OpacityLayer`, not a repaint boundary); at 0 it paints nothing, as
/// [Opacity] does. An alpha-255 `OpacityLayer` is a no-op, so the pixels are
/// the same; the render object never changes type, so the child is never
/// remounted by a value change. Semantics and hit testing are [Opacity]'s.
class SettledOpacity extends Opacity {
  const SettledOpacity({
    super.key,
    required super.opacity,
    super.alwaysIncludeSemantics,
    super.child,
  });

  @override
  RenderOpacity createRenderObject(BuildContext context) =>
      _RenderSettledOpacity(
        opacity: opacity,
        alwaysIncludeSemantics: alwaysIncludeSemantics,
      );
}

class _RenderSettledOpacity extends RenderOpacity {
  _RenderSettledOpacity({super.opacity, super.alwaysIncludeSemantics});

  // RenderOpacity derives `isRepaintBoundary` from this and compares it
  // before and after each opacity change to update the compositing bits.
  @override
  bool get alwaysNeedsCompositing =>
      super.alwaysNeedsCompositing && Color.getAlphaFromOpacity(opacity) < 255;
}

/// [FadeTransition] that composites only while the animated alpha is partial.
///
/// While the fade runs it is [FadeTransition] (an `OpacityLayer` and a repaint
/// boundary); once the alpha reaches 255 the child paints directly.
class SettledFadeTransition extends FadeTransition {
  const SettledFadeTransition({
    super.key,
    required super.opacity,
    super.alwaysIncludeSemantics,
    super.child,
  });

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) =>
      _RenderSettledFade(
        opacity: opacity,
        alwaysIncludeSemantics: alwaysIncludeSemantics,
      );
}

class _RenderSettledFade extends RenderAnimatedOpacity {
  _RenderSettledFade({required super.opacity, super.alwaysIncludeSemantics});

  // The framework mixin flips the boundary only at alpha 0; this listener
  // adds the flip at 255, the same way.
  Animation<double>? _source;
  bool _opaque = false;

  @override
  bool get isRepaintBoundary => super.isRepaintBoundary && !_opaque;

  @override
  set opacity(Animation<double> value) {
    if (identical(value, _source)) return;
    if (attached) _source?.removeListener(_track);
    _source = value;
    super.opacity = value;
    if (attached) value.addListener(_track);
    _track();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _source!.addListener(_track);
    _track();
  }

  @override
  void detach() {
    _source!.removeListener(_track);
    super.detach();
  }

  void _track() {
    final opaque = Color.getAlphaFromOpacity(_source!.value) == 255;
    if (opaque == _opaque) return;
    _opaque = opaque;
    if (child != null) markNeedsCompositingBitsUpdate();
  }
}

/// [AnimatedOpacity] (same tween, curve and duration) drawn through
/// [SettledFadeTransition], so a finished fade-in keeps no layer.
class SettledAnimatedOpacity extends AnimatedOpacity {
  const SettledAnimatedOpacity({
    super.key,
    super.child,
    required super.opacity,
    super.curve,
    required super.duration,
    super.onEnd,
    super.alwaysIncludeSemantics,
  });

  @override
  ImplicitlyAnimatedWidgetState<AnimatedOpacity> createState() =>
      _SettledAnimatedOpacityState();
}

/// Flutter's `_AnimatedOpacityState` with [SettledFadeTransition].
class _SettledAnimatedOpacityState
    extends ImplicitlyAnimatedWidgetState<AnimatedOpacity> {
  Tween<double>? _opacity;
  late Animation<double> _opacityAnimation;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _opacity =
        visitor(
              _opacity,
              widget.opacity,
              (value) => Tween<double>(begin: value as double),
            )
            as Tween<double>?;
  }

  @override
  void didUpdateTweens() {
    _opacityAnimation = animation.drive(_opacity!);
  }

  @override
  Widget build(BuildContext context) => SettledFadeTransition(
    opacity: _opacityAnimation,
    alwaysIncludeSemantics: widget.alwaysIncludeSemantics,
    child: widget.child,
  );
}
