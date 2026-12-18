import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/contract/asset_source.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/model_2d/model_2d_widget.dart';
import 'package:sdui_engine/src/runtime/widget/contract/action_sink.dart';

/// An [AssetSource] over in-memory files that records every request.
///
/// A path in [gates] waits for its completer; a path in [failures] throws.
final class RecordingAssetSource implements AssetSource {
  RecordingAssetSource(this.files);

  final Map<String, Uint8List> files;
  final requests = <String>[];
  final gates = <String, Completer<void>>{};
  final failures = <String>{};

  @override
  Future<Uint8List> load(String src) async {
    requests.add(src);
    final gate = gates[src];
    if (gate != null) await gate.future;
    if (failures.contains(src)) throw StateError('cannot read $src');
    final bytes = files[src];
    if (bytes == null) throw StateError('missing $src');
    return bytes;
  }
}

/// Records dispatched actions as `(action, event)`.
final class Model2dSink implements ActionSink {
  final calls = <(String, Object?)>[];

  List<String> get actions => [for (final c in calls) c.$1];

  @override
  void handle(String action, {Object? event, ActionInvocation? invocation}) =>
      calls.add((action, event));

  @override
  Future<void> handleAwaitable(
    String action, {
    Object? event,
    ActionInvocation? invocation,
  }) async => handle(action, event: event);
}

Uint8List jsonBytes(Object? json) =>
    Uint8List.fromList(utf8.encode(jsonEncode(json)));

/// Encodes a [width]×[height] PNG with each rect filled in its colour over a
/// transparent background. Call inside `tester.runAsync`.
Future<Uint8List> pngOf(
  int width,
  int height,
  List<(Rect, Color)> fills,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (final (rect, color) in fills) {
    canvas.drawRect(rect, Paint()..color = color);
  }
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

const red = Color(0xFFFF0000);
const blue = Color(0xFF0000FF);
const green = Color(0xFF00FF00);
const yellow = Color(0xFFFFFF00);

Future<void> pumpModel2d(
  WidgetTester tester,
  Map<String, Object?> props, {
  ActionSink? dispatch,
  bool shown = true,
  Key? key,
}) async {
  await tester.pumpWidget(
    TickerMode(
      enabled: shown,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: const Key('model-2d-boundary'),
            child: Builder(
              key: key,
              builder: (context) =>
                  Model2dWidget.build(context, props, const [], dispatch),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Lets real asynchronous work (asset reads, image decoding) run until
/// [done] holds, then pumps a frame. Each real wait is followed by a pump so
/// continuations queued in the test zone between decodes also run; the pumps
/// advance no fake time.
Future<void> settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(Duration.zero);
  }
  await tester.pump(Duration.zero);
}

/// Reads the RGBA colour at logical [x], [y] of the boundary in [pumpModel2d]
/// (or of [boundaryKey]).
Future<Color> pixelAt(
  WidgetTester tester,
  double x,
  double y, {
  Key boundaryKey = const Key('model-2d-boundary'),
}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(boundaryKey),
  );
  final color = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    final offset = (y.floor() * image.width + x.floor()) * 4;
    final bytes = data!.buffer.asUint8List();
    image.dispose();
    return Color.fromARGB(
      bytes[offset + 3],
      bytes[offset],
      bytes[offset + 1],
      bytes[offset + 2],
    );
  });
  return color!;
}

/// A rig-free sprite: a 4×2 atlas whose left half is red (frame `a`) and right
/// half blue (frame `b`), one 2×2 layer `body`, and clips that switch frames
/// at 100 ms.
Map<String, Object?> simpleSprite({String image = '/assets/atlas.png'}) => {
  'version': 1,
  'width': 2,
  'height': 2,
  'images': {'atlas': image},
  'frames': {
    'a': {
      'image': 'atlas',
      'rect': [0, 0, 2, 2],
    },
    'b': {
      'image': 'atlas',
      'rect': [2, 0, 2, 2],
    },
  },
  'layers': [
    {'name': 'body', 'frame': 'a', 'x': 0, 'y': 0},
  ],
  'animations': {
    'blink': {
      'duration': 200,
      'layers': {
        'body': {
          'frame': [
            [0, 'a'],
            [100, 'b'],
          ],
        },
      },
    },
    'spin': {
      'duration': 200,
      'loop': true,
      'layers': {
        'body': {
          'frame': [
            [0, 'a'],
            [100, 'b'],
          ],
        },
      },
    },
  },
};

/// The red/blue atlas of [simpleSprite]. Call inside `tester.runAsync`.
Future<Uint8List> simpleAtlas() => pngOf(4, 2, [
  (const Rect.fromLTWH(0, 0, 2, 2), red),
  (const Rect.fromLTWH(2, 0, 2, 2), blue),
]);

/// A source serving [simpleSprite] at `/assets/simple.json`.
Future<RecordingAssetSource> simpleSource(WidgetTester tester) async {
  final atlas = await tester.runAsync(simpleAtlas);
  return RecordingAssetSource({
    '/assets/simple.json': jsonBytes(simpleSprite()),
    '/assets/atlas.png': atlas!,
  });
}

/// A rigged sprite in an 8×4 model space: the [simpleSprite] `body` layer at
/// the back and, in front, a 4×4 mesh `arm` textured by a skin whose left half
/// is green and right half yellow. Every mesh vertex is weighted 1:1 to `root`
/// and `arm`, so after normalization it follows half of `arm`'s motion.
///
/// Clip `pull` (100 ms) translates `arm` by (4, 0) and switches `body` to
/// frame `b` at 50 ms.
Map<String, Object?> riggedSprite() => {
  'version': 1,
  'width': 8,
  'height': 4,
  'images': {'atlas': '/assets/atlas.png', 'skin': '/assets/skin.png'},
  'frames': {
    'a': {
      'image': 'atlas',
      'rect': [0, 0, 2, 2],
    },
    'b': {
      'image': 'atlas',
      'rect': [2, 0, 2, 2],
    },
  },
  'bones': [
    {'name': 'root', 'x': 0, 'y': 0},
    {'name': 'arm', 'parent': 'root', 'x': 0, 'y': 0},
  ],
  'layers': [
    {'name': 'body', 'frame': 'a', 'x': 0, 'y': 0},
    {
      'name': 'arm',
      'image': 'skin',
      'mesh': {
        'vertices': [
          [0, 0, 0, 0],
          [4, 0, 4, 0],
          [4, 4, 4, 4],
          [0, 4, 0, 4],
        ],
        'triangles': [0, 1, 2, 0, 2, 3],
        'weights': [
          for (var i = 0; i < 4; i++)
            [
              ['root', 1],
              ['arm', 1],
            ],
        ],
      },
    },
  ],
  'animations': {
    'pull': {
      'duration': 100,
      'layers': {
        'body': {
          'frame': [
            [0, 'a'],
            [50, 'b'],
          ],
        },
      },
      'bones': {
        'arm': {
          'translate': [
            [
              0,
              [0, 0],
            ],
            [
              100,
              [4, 0],
            ],
          ],
        },
      },
    },
  },
};

/// The green/yellow skin of [riggedSprite]. Call inside `tester.runAsync`.
Future<Uint8List> skinImage() => pngOf(4, 4, [
  (const Rect.fromLTWH(0, 0, 2, 4), green),
  (const Rect.fromLTWH(2, 0, 2, 4), yellow),
]);

/// A source serving [sprite] (default [riggedSprite]) at
/// `/assets/rigged.json` with both images.
Future<RecordingAssetSource> riggedSource(
  WidgetTester tester, {
  Object? sprite,
}) async {
  final images = await tester.runAsync(
    () async => (await simpleAtlas(), await skinImage()),
  );
  return RecordingAssetSource({
    '/assets/rigged.json': jsonBytes(sprite ?? riggedSprite()),
    '/assets/atlas.png': images!.$1,
    '/assets/skin.png': images.$2,
  });
}

const riggedProps = <String, Object?>{
  'format': 'sprite',
  'src': '/assets/rigged.json',
  'width': 80,
  'height': 40,
  'on_ready': 'ready',
  'on_error': 'error',
  'on_end': 'end',
};

/// A deep copy of [json] for mutation in tests.
Map<String, Object?> copyOf(Map<String, Object?> json) =>
    jsonDecode(jsonEncode(json)) as Map<String, Object?>;

const simpleProps = <String, Object?>{
  'format': 'sprite',
  'src': '/assets/simple.json',
  'width': 20,
  'height': 20,
  'on_ready': 'ready',
  'on_error': 'error',
  'on_end': 'end',
};
