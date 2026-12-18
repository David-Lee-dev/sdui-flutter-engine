import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:sdui_engine/src/contract/asset_source.dart';

/// Limits of the sprite JSON (version 1). Content beyond them is rejected.
abstract final class SpriteLimits {
  static const jsonBytes = 1 << 20;
  static const modelSide = 4096.0;
  static const imageSide = 4096;
  static const images = 8;
  static const frames = 1024;
  static const bones = 64;
  static const layers = 64;
  static const vertices = 1024;
  static const triangleIndices = 6144;
  static const influences = 4;
  static const animations = 64;
  static const durationMs = 60000.0;
  static const keys = 1024;
}

/// Whether [path] is a pure absolute asset path: it starts with a single `/`
/// and its segments are non-empty names other than `.` and `..`, with no
/// scheme, query, fragment, percent escape, backslash or control character.
bool isSpriteAssetPath(String path) {
  if (path.length > 512 || !path.startsWith('/')) return false;
  for (final unit in path.codeUnits) {
    if (unit < 0x21 || unit == 0x7f) return false;
  }
  if (path.contains(RegExp(r'[\\?#%:]'))) return false;
  return path
      .substring(1)
      .split('/')
      .every((s) => s.isNotEmpty && s != '.' && s != '..');
}

/// A loaded sprite: the validated definition and the images it draws from.
///
/// Each `model_2d` widget owns its own asset and disposes it; nothing here is
/// shared or mutated during playback.
final class SpriteAsset {
  SpriteAsset._(this.data, this.images)
    : shaders = {
        for (final MapEntry(:key, :value) in images.entries)
          key: ui.ImageShader(
            value,
            TileMode.clamp,
            TileMode.clamp,
            Float64List.fromList([
              1,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              1,
            ]),
            filterQuality: FilterQuality.medium,
          ),
      };

  final SpriteData data;

  /// Decoded images by their name in [SpriteData.images].
  final Map<String, ui.Image> images;

  /// A shader per image that mesh layers texture with, in image pixels.
  final Map<String, ui.ImageShader> shaders;

  /// Reads and validates the sprite JSON at [src], then reads each image it
  /// names once and checks every source rectangle and UV against it. Throws
  /// on any invalid input or read failure, releasing the images already
  /// decoded.
  static Future<SpriteAsset> load(AssetSource source, String src) async {
    if (!isSpriteAssetPath(src)) {
      throw FormatException('sprite src "$src" is not an absolute asset path');
    }
    final bytes = await source.load(src);
    if (bytes.length > SpriteLimits.jsonBytes) {
      throw const FormatException('sprite JSON is too large');
    }
    final data = SpriteData.parse(jsonDecode(utf8.decode(bytes)));
    final images = <String, ui.Image>{};
    try {
      for (final MapEntry(:key, :value) in data.images.entries) {
        images[key] = await _image(await source.load(value));
      }
      data.checkImages({
        for (final MapEntry(:key, :value) in images.entries)
          key: Size(value.width.toDouble(), value.height.toDouble()),
      });
      return SpriteAsset._(data, images);
    } catch (_) {
      for (final image in images.values) {
        image.dispose();
      }
      rethrow;
    }
  }

  void dispose() {
    for (final shader in shaders.values) {
      shader.dispose();
    }
    for (final image in images.values) {
      image.dispose();
    }
  }

  static Future<ui.Image> _image(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final image = (await codec.getNextFrame()).image;
      if (image.width > SpriteLimits.imageSide ||
          image.height > SpriteLimits.imageSide) {
        image.dispose();
        throw const FormatException('sprite image is too large');
      }
      return image;
    } finally {
      codec.dispose();
    }
  }
}

/// The sprite JSON definition (version 1).
///
/// Bones are listed parents first, so a bone's world transform is complete
/// once its parent's is; layers are listed back to front.
final class SpriteData {
  const SpriteData._({
    required this.size,
    required this.images,
    required this.frames,
    required this.bones,
    required this.layers,
    required this.animations,
  });

  /// The model space every position is given in.
  final Size size;

  /// Image name → absolute asset path.
  final Map<String, String> images;
  final Map<String, SpriteFrame> frames;
  final List<SpriteBone> bones;
  final List<SpriteLayer> layers;
  final Map<String, SpriteClip> animations;

  /// Parses [json], throwing [FormatException] on invalid content.
  static SpriteData parse(Object? json) {
    final root = _map(json, 'sprite');
    if (root['version'] != 1) {
      throw const FormatException('sprite "version" must be 1');
    }
    final size = Size(
      _side(root['width'], 'width'),
      _side(root['height'], 'height'),
    );

    final rawImages = _map(root['images'], 'images');
    _count(rawImages.length, 1, SpriteLimits.images, 'images');
    final images = <String, String>{};
    for (final MapEntry(:key, :value) in rawImages.entries) {
      final path = _string(value, 'images.$key');
      if (!isSpriteAssetPath(path)) {
        throw FormatException(
          'sprite "images.$key" must be an absolute asset path, not "$path"',
        );
      }
      images[key] = path;
    }

    final rawFrames = _map(
      root['frames'] ?? const <String, Object?>{},
      'frames',
    );
    _count(rawFrames.length, 0, SpriteLimits.frames, 'frames');
    final frames = <String, SpriteFrame>{
      for (final MapEntry(:key, :value) in rawFrames.entries)
        key: _frame(value, 'frames.$key', images),
    };

    final bones = _bones(root['bones'] ?? const <Object?>[]);
    final boneIndex = {for (final (i, b) in bones.indexed) b.name: i};

    final rawLayers = _list(root['layers'], 'layers');
    _count(rawLayers.length, 1, SpriteLimits.layers, 'layers');
    final layers = <SpriteLayer>[];
    for (final (i, raw) in rawLayers.indexed) {
      final layer = _layer(raw, 'layers[$i]', images, frames, boneIndex);
      if (layers.any((l) => l.name == layer.name)) {
        throw FormatException('sprite layer "${layer.name}" is not unique');
      }
      layers.add(layer);
    }
    final layerIndex = {for (final (i, l) in layers.indexed) l.name: i};

    final rawClips = _map(
      root['animations'] ?? const <String, Object?>{},
      'animations',
    );
    _count(rawClips.length, 0, SpriteLimits.animations, 'animations');
    final animations = <String, SpriteClip>{
      for (final MapEntry(:key, :value) in rawClips.entries)
        key: _clip(
          value,
          'animations.$key',
          frames,
          layers,
          layerIndex,
          boneIndex,
        ),
    };

    return SpriteData._(
      size: size,
      images: images,
      frames: frames,
      bones: bones,
      layers: layers,
      animations: animations,
    );
  }

  /// Throws [FormatException] when a frame rectangle or mesh UV lies outside
  /// its image of the given [sizes].
  void checkImages(Map<String, Size> sizes) {
    final bounds = {
      for (final MapEntry(:key, :value) in sizes.entries)
        key: Offset.zero & value,
    };
    for (final MapEntry(:key, :value) in frames.entries) {
      final image = bounds[value.image]!;
      if (image.intersect(value.rect) != value.rect) {
        throw FormatException('sprite frame "$key" lies outside its image');
      }
    }
    for (final layer in layers) {
      if (layer is! SpriteMeshLayer) continue;
      final image = bounds[layer.image]!;
      final uvs = layer.uvs;
      for (var i = 0; i < uvs.length; i += 2) {
        final u = uvs[i];
        final v = uvs[i + 1];
        if (u < 0 || v < 0 || u > image.width || v > image.height) {
          throw FormatException(
            'sprite layer "${layer.name}" has a UV outside its image',
          );
        }
      }
    }
  }

  static SpriteFrame _frame(
    Object? raw,
    String path,
    Map<String, String> images,
  ) {
    final map = _map(raw, path);
    final image = _string(map['image'], '$path.image');
    if (!images.containsKey(image)) {
      throw FormatException('sprite "$path" names unknown image "$image"');
    }
    final rect = _numbers(map['rect'], 4, '$path.rect');
    if (rect[0] < 0 || rect[1] < 0 || rect[2] <= 0 || rect[3] <= 0) {
      throw FormatException('sprite "$path.rect" must be [x, y, w, h] > 0');
    }
    return SpriteFrame(
      image: image,
      rect: Rect.fromLTWH(rect[0], rect[1], rect[2], rect[3]),
    );
  }

  static List<SpriteBone> _bones(Object? raw) {
    final list = _list(raw, 'bones');
    _count(list.length, 0, SpriteLimits.bones, 'bones');
    final bones = <SpriteBone>[];
    final index = <String, int>{};
    for (final (i, item) in list.indexed) {
      final path = 'bones[$i]';
      final map = _map(item, path);
      final name = _string(map['name'], '$path.name');
      if (index.containsKey(name)) {
        throw FormatException('sprite bone "$name" is not unique');
      }
      final parentName = map['parent'];
      var parent = -1;
      if (parentName != null) {
        final found = index[_string(parentName, '$path.parent')];
        if (found == null) {
          throw FormatException(
            'sprite bone "$name" must come after its parent "$parentName"',
          );
        }
        parent = found;
      }
      index[name] = i;
      bones.add(
        SpriteBone(
          name: name,
          parent: parent,
          pivot: Offset(
            _number(map['x'] ?? 0, '$path.x'),
            _number(map['y'] ?? 0, '$path.y'),
          ),
        ),
      );
    }
    return bones;
  }

  static SpriteLayer _layer(
    Object? raw,
    String path,
    Map<String, String> images,
    Map<String, SpriteFrame> frames,
    Map<String, int> bones,
  ) {
    final map = _map(raw, path);
    final name = _string(map['name'], '$path.name');
    final opacity = _opacity(map['opacity'] ?? 1, '$path.opacity');
    final visible = _flag(map['visible'] ?? true, '$path.visible');
    final bone = map['bone'] == null
        ? -1
        : _bone(map['bone'], '$path.bone', bones);
    final hasFrame = map.containsKey('frame');
    final hasMesh = map.containsKey('mesh');
    if (hasFrame == hasMesh) {
      throw FormatException('sprite "$path" needs exactly one of frame, mesh');
    }
    if (hasFrame) {
      final frame = _string(map['frame'], '$path.frame');
      if (!frames.containsKey(frame)) {
        throw FormatException('sprite "$path" names unknown frame "$frame"');
      }
      return SpriteFrameLayer(
        name: name,
        opacity: opacity,
        visible: visible,
        bone: bone,
        frame: frame,
        position: Offset(
          _number(map['x'] ?? 0, '$path.x'),
          _number(map['y'] ?? 0, '$path.y'),
        ),
      );
    }
    final image = _string(map['image'], '$path.image');
    if (!images.containsKey(image)) {
      throw FormatException('sprite "$path" names unknown image "$image"');
    }
    final mesh = _map(map['mesh'], '$path.mesh');
    final vertices = _list(mesh['vertices'], '$path.mesh.vertices');
    _count(vertices.length, 3, SpriteLimits.vertices, '$path.mesh.vertices');
    final positions = Float32List(vertices.length * 2);
    final uvs = Float32List(vertices.length * 2);
    for (final (i, vertex) in vertices.indexed) {
      final v = _numbers(vertex, 4, '$path.mesh.vertices[$i]');
      positions[i * 2] = v[0];
      positions[i * 2 + 1] = v[1];
      uvs[i * 2] = v[2];
      uvs[i * 2 + 1] = v[3];
    }
    final triangles = _list(mesh['triangles'], '$path.mesh.triangles');
    if (triangles.isEmpty ||
        triangles.length % 3 != 0 ||
        triangles.length > SpriteLimits.triangleIndices) {
      throw FormatException(
        'sprite "$path.mesh.triangles" must hold whole triangles',
      );
    }
    final indices = Uint16List(triangles.length);
    for (final (i, index) in triangles.indexed) {
      if (index is! int || index < 0 || index >= vertices.length) {
        throw FormatException(
          'sprite "$path.mesh.triangles[$i]" is not a vertex index',
        );
      }
      indices[i] = index;
    }
    return SpriteMeshLayer(
      name: name,
      opacity: opacity,
      visible: visible,
      bone: bone,
      image: image,
      positions: positions,
      uvs: uvs,
      indices: indices,
      influences: _influences(
        mesh['weights'],
        '$path.mesh.weights',
        vertices.length,
        bone,
        bones,
      ),
    );
  }

  /// Normalized joint weights per vertex; without `weights` each vertex
  /// follows the layer's `bone` rigidly, or stays put without one.
  static List<List<(int, double)>> _influences(
    Object? raw,
    String path,
    int count,
    int bone,
    Map<String, int> bones,
  ) {
    if (raw == null) {
      return List.filled(count, bone < 0 ? const [] : [(bone, 1.0)]);
    }
    final list = _list(raw, path);
    if (list.length != count) {
      throw FormatException('sprite "$path" needs one entry per vertex');
    }
    return [
      for (final (i, entry) in list.indexed)
        _weights(entry, '$path[$i]', bones),
    ];
  }

  static List<(int, double)> _weights(
    Object? raw,
    String path,
    Map<String, int> bones,
  ) {
    final list = _list(raw, path);
    _count(list.length, 1, SpriteLimits.influences, path);
    final weights = <(int, double)>[];
    var total = 0.0;
    for (final (i, pair) in list.indexed) {
      final entry = _list(pair, '$path[$i]');
      if (entry.length != 2) {
        throw FormatException('sprite "$path[$i]" must be [bone, weight]');
      }
      final weight = _number(entry[1], '$path[$i]');
      if (weight < 0) {
        throw FormatException('sprite "$path[$i]" weight must not be negative');
      }
      weights.add((_bone(entry[0], '$path[$i]', bones), weight));
      total += weight;
    }
    if (total <= 0) {
      throw FormatException('sprite "$path" weights must add up above 0');
    }
    return [for (final (bone, weight) in weights) (bone, weight / total)];
  }

  static SpriteClip _clip(
    Object? raw,
    String path,
    Map<String, SpriteFrame> frames,
    List<SpriteLayer> layers,
    Map<String, int> layerIndex,
    Map<String, int> boneIndex,
  ) {
    final map = _map(raw, path);
    final duration = _number(map['duration'], '$path.duration');
    if (duration <= 0 || duration > SpriteLimits.durationMs) {
      throw FormatException(
        'sprite "$path.duration" must be 1..${SpriteLimits.durationMs} ms',
      );
    }
    final loop = _flag(map['loop'] ?? false, '$path.loop');

    final layerTracks = <int, SpriteLayerTracks>{};
    for (final MapEntry(:key, :value) in _map(
      map['layers'] ?? const <String, Object?>{},
      '$path.layers',
    ).entries) {
      final at = '$path.layers.$key';
      final index = layerIndex[key];
      if (index == null) {
        throw FormatException('sprite "$at" names an unknown layer');
      }
      final tracks = _map(value, at);
      final frameKeys = tracks['frame'] == null
          ? null
          : _keys(tracks['frame'], '$at.frame', duration, (v, p) {
              final frame = _string(v, p);
              if (!frames.containsKey(frame)) {
                throw FormatException('sprite "$p" names unknown frame');
              }
              return frame;
            });
      if (frameKeys != null && layers[index] is! SpriteFrameLayer) {
        throw FormatException('sprite "$at.frame" needs a frame layer');
      }
      layerTracks[index] = SpriteLayerTracks(
        frame: frameKeys,
        opacity: tracks['opacity'] == null
            ? null
            : _keys(tracks['opacity'], '$at.opacity', duration, _opacity),
        visible: tracks['visible'] == null
            ? null
            : _keys(tracks['visible'], '$at.visible', duration, _flag),
      );
    }

    final boneTracks = <int, SpriteBoneTracks>{};
    for (final MapEntry(:key, :value) in _map(
      map['bones'] ?? const <String, Object?>{},
      '$path.bones',
    ).entries) {
      final at = '$path.bones.$key';
      final index = boneIndex[key];
      if (index == null) {
        throw FormatException('sprite "$at" names an unknown bone');
      }
      final tracks = _map(value, at);
      Offset pair(Object? v, String p) {
        final n = _numbers(v, 2, p);
        return Offset(n[0], n[1]);
      }

      boneTracks[index] = SpriteBoneTracks(
        rotate: tracks['rotate'] == null
            ? null
            : _keys(tracks['rotate'], '$at.rotate', duration, _number),
        translate: tracks['translate'] == null
            ? null
            : _keys(tracks['translate'], '$at.translate', duration, pair),
        scale: tracks['scale'] == null
            ? null
            : _keys(tracks['scale'], '$at.scale', duration, pair),
      );
    }

    return SpriteClip(
      duration: duration,
      loop: loop,
      layers: layerTracks,
      bones: boneTracks,
    );
  }

  /// Reads `[[time, value], ...]` with times strictly increasing within
  /// 0..[duration] milliseconds.
  static List<SpriteKey<T>> _keys<T>(
    Object? raw,
    String path,
    double duration,
    T Function(Object? value, String path) value,
  ) {
    final list = _list(raw, path);
    _count(list.length, 1, SpriteLimits.keys, path);
    final keys = <SpriteKey<T>>[];
    for (final (i, item) in list.indexed) {
      final entry = _list(item, '$path[$i]');
      if (entry.length != 2) {
        throw FormatException('sprite "$path[$i]" must be [time, value]');
      }
      final time = _number(entry[0], '$path[$i]');
      if (time < 0 ||
          time > duration ||
          (keys.isNotEmpty && time <= keys.last.$1)) {
        throw FormatException(
          'sprite "$path[$i]" time must increase within the duration',
        );
      }
      keys.add((time, value(entry[1], '$path[$i]')));
    }
    return keys;
  }

  static int _bone(Object? raw, String path, Map<String, int> bones) {
    final name = _string(raw, path);
    final index = bones[name];
    if (index == null) {
      throw FormatException('sprite "$path" names unknown bone "$name"');
    }
    return index;
  }
}

/// A source rectangle in one image.
final class SpriteFrame {
  const SpriteFrame({required this.image, required this.rect});

  final String image;
  final Rect rect;
}

/// A joint: its rest [pivot] in model space and its [parent] index (-1 for a
/// root). Its rest pose is the identity transform.
final class SpriteBone {
  const SpriteBone({
    required this.name,
    required this.parent,
    required this.pivot,
  });

  final String name;
  final int parent;
  final Offset pivot;
}

/// One drawn layer.
sealed class SpriteLayer {
  const SpriteLayer({
    required this.name,
    required this.opacity,
    required this.visible,
    required this.bone,
  });

  final String name;
  final double opacity;
  final bool visible;

  /// The bone the layer follows rigidly, or -1.
  final int bone;
}

/// A frame drawn at [position] in model space, at the frame's own size.
final class SpriteFrameLayer extends SpriteLayer {
  const SpriteFrameLayer({
    required super.name,
    required super.opacity,
    required super.visible,
    required super.bone,
    required this.frame,
    required this.position,
  });

  /// The frame shown when no clip sets one.
  final String frame;
  final Offset position;
}

/// A textured triangle mesh deformed by weighted joints.
final class SpriteMeshLayer extends SpriteLayer {
  const SpriteMeshLayer({
    required super.name,
    required super.opacity,
    required super.visible,
    required super.bone,
    required this.image,
    required this.positions,
    required this.uvs,
    required this.indices,
    required this.influences,
  });

  final String image;

  /// Rest positions in model space, `x, y` per vertex.
  final Float32List positions;

  /// Texture coordinates in image pixels, `u, v` per vertex.
  final Float32List uvs;
  final Uint16List indices;

  /// Normalized `(bone, weight)` pairs per vertex.
  final List<List<(int, double)>> influences;
}

/// A `(milliseconds, value)` key.
typedef SpriteKey<T> = (double, T);

/// A named clip: tracks sampled on one timeline of [duration] milliseconds.
final class SpriteClip {
  const SpriteClip({
    required this.duration,
    required this.loop,
    required this.layers,
    required this.bones,
  });

  final double duration;
  final bool loop;

  /// Tracks by layer index.
  final Map<int, SpriteLayerTracks> layers;

  /// Tracks by bone index.
  final Map<int, SpriteBoneTracks> bones;
}

/// Frame and visibility step at their keys; opacity interpolates linearly.
final class SpriteLayerTracks {
  const SpriteLayerTracks({this.frame, this.opacity, this.visible});

  final List<SpriteKey<String>>? frame;
  final List<SpriteKey<double>>? opacity;
  final List<SpriteKey<bool>>? visible;
}

/// Rotation (degrees), translation and scale about the bone's pivot, each
/// interpolated linearly between keys.
final class SpriteBoneTracks {
  const SpriteBoneTracks({this.rotate, this.translate, this.scale});

  final List<SpriteKey<double>>? rotate;
  final List<SpriteKey<Offset>>? translate;
  final List<SpriteKey<Offset>>? scale;
}

void _count(int count, int min, int max, String path) {
  if (count < min || count > max) {
    throw FormatException('sprite "$path" must hold $min..$max entries');
  }
}

Map<String, Object?> _map(Object? raw, String path) {
  if (raw is Map<String, Object?>) return raw;
  throw FormatException('sprite "$path" must be an object');
}

List<Object?> _list(Object? raw, String path) {
  if (raw is List<Object?>) return raw;
  throw FormatException('sprite "$path" must be a list');
}

String _string(Object? raw, String path) {
  if (raw is String && raw.isNotEmpty) return raw;
  throw FormatException('sprite "$path" must be a non-empty string');
}

double _number(Object? raw, String path) {
  if (raw is num && raw.isFinite) return raw.toDouble();
  throw FormatException('sprite "$path" must be a finite number');
}

bool _flag(Object? raw, String path) {
  if (raw is bool) return raw;
  throw FormatException('sprite "$path" must be true or false');
}

double _opacity(Object? raw, String path) {
  final value = _number(raw, path);
  if (value < 0 || value > 1) {
    throw FormatException('sprite "$path" must be within 0..1');
  }
  return value;
}

double _side(Object? raw, String path) {
  final value = _number(raw, path);
  if (value <= 0 || value > SpriteLimits.modelSide) {
    throw FormatException(
      'sprite "$path" must be above 0 and at most ${SpriteLimits.modelSide}',
    );
  }
  return value;
}

List<double> _numbers(Object? raw, int length, String path) {
  final list = _list(raw, path);
  if (list.length != length) {
    throw FormatException('sprite "$path" must hold $length numbers');
  }
  return [for (final (i, n) in list.indexed) _number(n, '$path[$i]')];
}
