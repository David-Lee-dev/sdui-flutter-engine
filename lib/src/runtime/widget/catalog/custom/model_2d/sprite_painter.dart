import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'sprite_asset.dart';

/// Draws a [SpriteAsset]'s layers back to front at [time] milliseconds into
/// [clip] (the rest pose without one), with the model space fitted (contain,
/// centred) into the paint size. Repaints whenever [time] changes.
///
/// Every track samples the same playhead: frame and visibility keys step,
/// opacity and bone keys interpolate linearly. Bone world transforms compose
/// parent first; a mesh vertex moves by the normalized weighted sum of its
/// joints' transforms and keeps its UV.
final class SpritePainter extends CustomPainter {
  SpritePainter({required this.asset, required this.clip, required this.time})
    : super(repaint: time);

  final SpriteAsset asset;
  final SpriteClip? clip;
  final ValueListenable<double> time;

  @override
  void paint(Canvas canvas, Size size) {
    final data = asset.data;
    final model = data.size;
    if (size.isEmpty) return;
    final scale = math.min(
      size.width / model.width,
      size.height / model.height,
    );
    canvas.save();
    canvas.translate(
      (size.width - model.width * scale) / 2,
      (size.height - model.height * scale) / 2,
    );
    canvas.scale(scale);
    final t = time.value;
    final bones = _pose(data.bones, t);
    for (final (i, layer) in data.layers.indexed) {
      final tracks = clip?.layers[i];
      final visible = tracks?.visible == null
          ? layer.visible
          : _step(tracks!.visible!, t);
      final opacity = tracks?.opacity == null
          ? layer.opacity
          : _lerp(tracks!.opacity!, t, ui.lerpDouble);
      if (!visible || opacity <= 0) continue;
      switch (layer) {
        case SpriteFrameLayer():
          _drawFrame(canvas, layer, tracks, t, opacity, bones);
        case SpriteMeshLayer():
          _drawMesh(canvas, layer, opacity, bones);
      }
    }
    canvas.restore();
  }

  void _drawFrame(
    Canvas canvas,
    SpriteFrameLayer layer,
    SpriteLayerTracks? tracks,
    double t,
    double opacity,
    List<_Affine> bones,
  ) {
    final keys = tracks?.frame;
    final frame =
        asset.data.frames[keys == null ? layer.frame : _step(keys, t)]!;
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(0, 0, 0, opacity);
    final follow = layer.bone >= 0;
    if (follow) {
      canvas.save();
      canvas.transform(bones[layer.bone].matrix4);
    }
    canvas.drawImageRect(
      asset.images[frame.image]!,
      frame.rect,
      layer.position & frame.rect.size,
      paint,
    );
    if (follow) canvas.restore();
  }

  void _drawMesh(
    Canvas canvas,
    SpriteMeshLayer layer,
    double opacity,
    List<_Affine> bones,
  ) {
    final rest = layer.positions;
    final positions = Float32List(rest.length);
    for (var v = 0; v < layer.influences.length; v++) {
      final x = rest[v * 2];
      final y = rest[v * 2 + 1];
      final influences = layer.influences[v];
      if (influences.isEmpty) {
        positions[v * 2] = x;
        positions[v * 2 + 1] = y;
        continue;
      }
      var px = 0.0;
      var py = 0.0;
      for (final (bone, weight) in influences) {
        final m = bones[bone];
        px += weight * (m.a * x + m.c * y + m.e);
        py += weight * (m.b * x + m.d * y + m.f);
      }
      positions[v * 2] = px;
      positions[v * 2 + 1] = py;
    }
    final vertices = ui.Vertices.raw(
      VertexMode.triangles,
      positions,
      textureCoordinates: layer.uvs,
      indices: layer.indices,
    );
    canvas.drawVertices(
      vertices,
      BlendMode.srcOver,
      Paint()
        ..shader = asset.shaders[layer.image]
        ..color = Color.fromRGBO(0, 0, 0, opacity),
    );
    vertices.dispose();
  }

  /// Bone world transforms at [t]: each bone's local motion about its pivot,
  /// composed onto its parent's (parents come first).
  List<_Affine> _pose(List<SpriteBone> bones, double t) {
    final world = <_Affine>[];
    for (final (i, bone) in bones.indexed) {
      final tracks = clip?.bones[i];
      final move = tracks?.translate == null
          ? Offset.zero
          : _lerp(tracks!.translate!, t, Offset.lerp);
      final degrees = tracks?.rotate == null
          ? 0.0
          : _lerp(tracks!.rotate!, t, ui.lerpDouble);
      final scale = tracks?.scale == null
          ? const Offset(1, 1)
          : _lerp(tracks!.scale!, t, Offset.lerp);
      final local = _Affine.about(bone.pivot, move, degrees, scale);
      world.add(bone.parent < 0 ? local : world[bone.parent].then(local));
    }
    return world;
  }

  @override
  bool shouldRepaint(SpritePainter oldDelegate) =>
      oldDelegate.asset != asset ||
      oldDelegate.clip != clip ||
      oldDelegate.time != time;
}

/// A 2D affine transform: `x' = a·x + c·y + e`, `y' = b·x + d·y + f`.
final class _Affine {
  const _Affine(this.a, this.b, this.c, this.d, this.e, this.f);

  /// Scale, then rotate ([degrees]), about [pivot], then translate by [move].
  factory _Affine.about(
    Offset pivot,
    Offset move,
    double degrees,
    Offset scale,
  ) {
    final radians = degrees * math.pi / 180;
    final cos = math.cos(radians);
    final sin = math.sin(radians);
    final a = cos * scale.dx;
    final b = sin * scale.dx;
    final c = -sin * scale.dy;
    final d = cos * scale.dy;
    return _Affine(
      a,
      b,
      c,
      d,
      pivot.dx + move.dx - (a * pivot.dx + c * pivot.dy),
      pivot.dy + move.dy - (b * pivot.dx + d * pivot.dy),
    );
  }

  final double a, b, c, d, e, f;

  /// This transform applied after [inner].
  _Affine then(_Affine inner) => _Affine(
    a * inner.a + c * inner.b,
    b * inner.a + d * inner.b,
    a * inner.c + c * inner.d,
    b * inner.c + d * inner.d,
    a * inner.e + c * inner.f + e,
    b * inner.e + d * inner.f + f,
  );

  Float64List get matrix4 => Float64List.fromList([
    a, b, 0, 0, //
    c, d, 0, 0,
    0, 0, 1, 0,
    e, f, 0, 1,
  ]);
}

/// The value of the last key at or before [t]; the first key before it.
T _step<T>(List<SpriteKey<T>> keys, double t) {
  var value = keys.first.$2;
  for (final (time, v) in keys) {
    if (time > t) break;
    value = v;
  }
  return value;
}

/// [keys] interpolated linearly at [t], held at the first and last keys.
T _lerp<T>(List<SpriteKey<T>> keys, double t, T? Function(T, T, double) lerp) {
  if (t <= keys.first.$1) return keys.first.$2;
  for (var i = 1; i < keys.length; i++) {
    final (end, to) = keys[i];
    if (t > end) continue;
    final (start, from) = keys[i - 1];
    return lerp(from, to, (t - start) / (end - start)) as T;
  }
  return keys.last.$2;
}
