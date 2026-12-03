import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The scrollables above [context], nearest first.
///
/// Walks `Scrollable.maybeOf` upward from each found scrollable's own
/// context, which sits just outside the `_ScrollableScope` it establishes
/// for its descendants, so each step lands on the next ancestor scrollable.
List<ScrollableState> findAncestorScrollables(BuildContext context) {
  final result = <ScrollableState>[];
  BuildContext? current = context;
  for (var i = 0; i < 20; i++) {
    final scrollable = Scrollable.maybeOf(current!);
    if (scrollable == null) break;
    result.add(scrollable);
    current = scrollable.context;
  }
  return result;
}

/// The [scrollables] that [own] is drawn inside, all of them while [own] is
/// not laid out yet.
///
/// Content an [OverlayPortal] shows in an [Overlay] has the page's scrollable
/// above it as a widget, but is drawn outside its viewport, so that
/// scrollable can neither hide it nor move it.
List<ScrollableState> scrollablesDrawnAround(
  RenderObject? own,
  List<ScrollableState> scrollables,
) {
  if (own == null) return scrollables;
  bool drawsInside(ScrollableState s) {
    final scrollable = s.context.findRenderObject();
    if (scrollable == null) return true;
    for (RenderObject? r = own.parent; r != null; r = r.parent) {
      if (identical(r, scrollable)) return true;
    }
    return false;
  }

  return [
    for (final s in scrollables)
      if (drawsInside(s)) s,
  ];
}

/// True when some area of [slot] survives clipping by every viewport of
/// [scrollables], nearest first: each viewport tests only what the inner
/// ones left visible.
///
/// When a motion's first frame collapses the slot's box (a reveal starts at
/// width or height 0, possibly inside other motions), the slot keeps its
/// position and takes the size of the first sized box beneath it, so the
/// frame's own clipping and offsets never decide visibility. A sliver slot
/// must be laid out as visible by its own viewport, and its painted area must
/// overlap every viewport, since an inner viewport can be kept outside an
/// outer one.
bool isVisibleInViewports(
  RenderObject? slot,
  List<ScrollableState> scrollables,
) {
  final own = _visibleRect(slot);
  if (own == null) return false;
  var rect = own;
  RenderObject from = slot!;
  for (final s in scrollables) {
    final viewport = s.context.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) return false;
    final transformed = MatrixUtils.transformRect(
      from.getTransformTo(viewport),
      rect,
    );
    final viewportRect = Offset.zero & viewport.size;
    if (!transformed.overlaps(viewportRect)) return false;
    rect = transformed.intersect(viewportRect);
    from = viewport;
  }
  return true;
}

/// The area of [slot] that counts for visibility in its own coordinates, or
/// `null` when it shows nothing.
Rect? _visibleRect(RenderObject? slot) {
  if (slot == null || !slot.attached) return null;
  if (slot is RenderSliver) {
    return (slot.geometry?.visible ?? false) ? slot.paintBounds : null;
  }
  final box = slot as RenderBox;
  if (!box.hasSize) return null;
  final size = box.size.isEmpty ? _contentSize(box) : box.size;
  return size == null ? null : Offset.zero & size;
}

/// Size of the first laid-out, non-empty box below [root], depth first.
Size? _contentSize(RenderObject root) {
  Size? found;
  void visit(RenderObject child) {
    if (found != null) return;
    if (child is RenderBox && child.hasSize && !child.size.isEmpty) {
      found = child.size;
      return;
    }
    child.visitChildren(visit);
  }

  root.visitChildren(visit);
  return found;
}
