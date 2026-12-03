import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/media/shader_registry.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';
import 'package:sdui_engine/src/runtime/util/shape_geometry.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/shape_widget.dart';

/// `shaders/sdf_shapes.frag`가 `ShapeGeometry.combineDistance`와 같은 식을
/// 쓰는지, 실제 셰이더 출력 픽셀을 Dart 거리값과 표본 지점에서 대조한다.
const _key = ValueKey('shape');
const _box = Size(120, 80);

Widget _host(Map<String, Object?> props) => Directionality(
  textDirection: TextDirection.ltr,
  child: EngineMetrics(
    scale: 1.0,
    child: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        key: _key,
        width: _box.width,
        height: _box.height,
        child: Builder(
          builder: (context) => ShapeWidget.build(context, props, const []),
        ),
      ),
    ),
  ),
);

/// Straight RGBA bytes of the shape's own repaint boundary.
Future<(ByteData, int)> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.descendant(
      of: find.byKey(_key),
      matching: find.byType(RepaintBoundary),
    ),
  );
  final (data, width) = (await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = image.width;
    image.dispose();
    return (bytes!, w);
  }))!;
  return (data, width);
}

double _alpha(ByteData data, int width, int x, int y) =>
    data.getUint8((y * width + x) * 4 + 3) / 255;

void main() {
  setUp(ShaderRegistry.reset);
  tearDown(ShaderRegistry.reset);

  const bar = {
    'kind': 'capsule',
    'inset': [4, 24],
  };

  for (final op in ['union', 'subtract', 'intersect']) {
    for (final own in <double?>[null, 0, 16]) {
      testWidgets('op $op, 도형별 smooth $own (공통 8): 셰이더 = Dart', (tester) async {
        await tester.runAsync(ShaderRegistry.warmUp);
        expect(ShaderRegistry.available, isTrue);
        final circle = {
          'kind': 'circle',
          'op': op,
          'at': [0.5, 0.35],
          'radius': 22,
          'smooth': ?own,
        };
        await tester.pumpWidget(
          _host({
            'shapes': [bar, circle],
            'smooth': 8,
            'fill': '#FFFFFFFF',
          }),
        );
        final boxes = [
          ShapeGeometry.resolve(
            const ShapePrimitive(
              kind: ShapeKind.capsule,
              alignment: Alignment.center,
              inset: Size(4, 24),
            ),
            _box,
          ),
          ShapeGeometry.resolve(
            ShapePrimitive(
              kind: ShapeKind.circle,
              alignment: Alignment.center,
              at: const Offset(0.5, 0.35),
              radius: 22,
              op: ShapeOp.values.byName(op),
              smooth: own,
            ),
            _box,
          ),
        ];
        final (data, width) = await _pixels(tester);
        var compared = 0;
        var inside = 0;
        for (var y = 1; y < _box.height; y += 3) {
          for (var x = 1; x < _box.width; x += 3) {
            final d = ShapeGeometry.combineDistance(
              Offset(x + 0.5, y + 0.5),
              boxes,
              8,
            );
            final expected = (0.5 - d).clamp(0.0, 1.0);
            expect(
              _alpha(data, width, x, y),
              closeTo(expected, 0.06),
              reason: '($x, $y) d=$d',
            );
            compared++;
            if (expected == 1) inside++;
          }
        }
        expect(compared, greaterThan(900));
        expect(inside, greaterThan(0));
      });
    }
  }

  // G4: 셰이더 안 gradient(빠른 경로)와 같은 gradient를 9색으로 늘려 layer +
  // srcIn으로 칠한 것(fallback)을 픽셀로 대조한다. 늘린 색은 마지막 색을 stop
  // 1.0에 겹쳐 둔 것이라 gradient 값은 같다.
  const palette = [
    '#80FF0000',
    '#C000FF00',
    '#400000FF',
    '#FFFFFF00',
    '#20FF00FF',
    '#A000FFFF',
    '#FF804020',
    '#60102030',
  ];
  const colorSets = {
    'clamp': (count: 2, stops: null),
    'repeated': (count: 3, stops: <double>[0, 0.4, 1]),
    'mirror': (count: 5, stops: <double>[0, 0.2, 0.5, 0.5, 0.9]),
    'decal': (count: 8, stops: null),
  };
  // 픽셀 중심이 repeat·decal·hard stop의 불연속선(t가 정확히 0, 0.5, 1)에
  // 놓이면 두 렌더러가 반올림에 따라 다른 쪽을 고를 수 있다(측정 0인 집합).
  // linear 끝점은 그런 픽셀 중심이 없도록 고른다: 49x + 18y = k + 0.5.
  const geometries = <String, Map<String, Object?>>{
    'linear': {
      'begin': [-0.61, -0.23],
      'end': [0.37, 0.31],
    },
    'radial': {
      'type': 'radial',
      'center': [0.2, -0.1],
      'radius': 0.3,
    },
    'sweep': {
      'type': 'sweep',
      'center': [-0.1, 0.1],
      'start_angle': 0.4,
      'end_angle': 2.9,
    },
  };

  Map<String, Object?> gradient(
    Map<String, Object?> geometry,
    String tile,
    List<String> colors,
    List<double>? stops, {
    required bool padded,
  }) {
    final n = colors.length;
    final explicit = stops ?? [for (var i = 0; i < n; i++) i * (1.0 / (n - 1))];
    return {
      ...geometry,
      'tile_mode': tile,
      if (!padded) ...{'colors': colors, 'stops': ?stops},
      if (padded) ...{
        'colors': [...colors, for (var i = n; i < 9; i++) colors.last],
        'stops': [...explicit, for (var i = n; i < 9; i++) 1.0],
      },
    };
  }

  for (final MapEntry(key: type, value: geometry) in geometries.entries) {
    for (final MapEntry(key: tile, value: set) in colorSets.entries) {
      testWidgets(
        'G4 $type × $tile × ${set.count}색: 셰이더 gradient = layer gradient (≤2 LSB)',
        (tester) async {
          await tester.runAsync(ShaderRegistry.warmUp);
          final fillColors = palette.take(set.count).toList();
          final rimColors = fillColors.reversed.toList();
          Map<String, Object?> props({required bool padded}) => {
            'shapes': [
              bar,
              {
                'kind': 'circle',
                'op': 'subtract',
                'at': [0.5, 0.3],
                'radius': 18,
              },
            ],
            'smooth': 8,
            'fill': gradient(
              geometry,
              tile,
              fillColors,
              set.stops,
              padded: padded,
            ),
            'rim': {
              'width': 6,
              'gradient': gradient(
                geometry,
                tile,
                rimColors,
                set.stops,
                padded: padded,
              ),
            },
          };

          await tester.pumpWidget(_host(props(padded: false)));
          final (fast, width) = await _pixels(tester);
          await tester.pumpWidget(_host(props(padded: true)));
          final (fallback, _) = await _pixels(tester);

          var worst = 0;
          var painted = 0;
          for (var i = 0; i < fast.lengthInBytes; i++) {
            final diff = (fast.getUint8(i) - fallback.getUint8(i)).abs();
            if (diff > worst) worst = diff;
            if (i % 4 == 3 && fast.getUint8(i) > 0) painted++;
          }
          expect(worst, lessThanOrEqualTo(2), reason: 'width $width');
          expect(painted, greaterThan(500));
        },
      );
    }
  }

  testWidgets('C5 정착한 그림자 이미지 = live blur 그림자 (≤3 LSB)', (tester) async {
    await tester.runAsync(ShaderRegistry.warmUp);
    await tester.pumpWidget(
      _host({
        'shapes': [
          bar,
          {
            'kind': 'circle',
            'op': 'subtract',
            'at': [0.5, 0.3],
            'radius': 18,
          },
        ],
        'smooth': 8,
        'fill': '#00000000',
        'shadow': {
          'color': '#99000000',
          'blur': 8,
          'offset': [3, 6],
        },
      }),
    );
    final layer =
        tester
                .renderObject<RenderRepaintBoundary>(
                  find.descendant(
                    of: find.byKey(_key),
                    matching: find.byType(RepaintBoundary),
                  ),
                )
                .debugLayer!
            as OffsetLayer;
    final dpr = tester.view.devicePixelRatio;
    // 그림자는 상자 밖으로 번지므로 둘레까지 잡는다.
    final bounds = (Offset.zero & _box).inflate(40);
    Future<ByteData> capture() async => (await tester.runAsync(() async {
      final image = await layer.toImage(bounds, pixelRatio: dpr);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bytes!;
    }))!;

    final live = await capture(); // 첫 프레임: live blur
    await tester.pump();
    final cached = await capture(); // 정착: 이미지
    var worst = 0;
    var shaded = 0;
    for (var i = 0; i < live.lengthInBytes; i++) {
      final diff = (live.getUint8(i) - cached.getUint8(i)).abs();
      if (diff > worst) worst = diff;
      if (i % 4 == 3 && live.getUint8(i) > 8) shaded++;
    }
    expect(worst, lessThanOrEqualTo(3));
    expect(shaded, greaterThan(1000));
  });

  testWidgets('투명 fill + 불투명 rim: 안쪽은 비고 가장자리만 칠한다', (tester) async {
    await tester.runAsync(ShaderRegistry.warmUp);
    await tester.pumpWidget(
      _host({
        'shapes': [bar],
        'fill': '#00000000',
        'rim': {
          'width': 4,
          'gradient': {
            'colors': ['#FFFF0000', '#FFFF0000'],
          },
        },
      }),
    );
    final (data, width) = await _pixels(tester);
    expect(_alpha(data, width, 60, 40), 0); // 캡슐 한가운데
    expect(_alpha(data, width, 60, 24), greaterThan(0.9)); // 위 가장자리
    expect(data.getUint8((24 * width + 60) * 4), greaterThan(230)); // 빨강
  });

  testWidgets('gradient fill + 투명 rim: 안쪽만 칠하고 바깥 rim 자리는 빈다', (tester) async {
    await tester.runAsync(ShaderRegistry.warmUp);
    await tester.pumpWidget(
      _host({
        'shapes': [bar],
        'fill': {
          'colors': ['#FF00FF00', '#FF00FF00'],
        },
        'rim': {'color': '#00000000', 'width': 8},
      }),
    );
    final (data, width) = await _pixels(tester);
    expect(_alpha(data, width, 60, 40), greaterThan(0.99));
    expect(data.getUint8((40 * width + 60) * 4 + 1), greaterThan(250)); // 초록
    expect(_alpha(data, width, 60, 21), 0); // rim이 덮을 바깥 3px
  });
}
