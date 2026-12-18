import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/media/asset_source_registry.dart';
import 'package:sdui_engine/src/runtime/motion/ticker_mode_source_registry.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/model_2d/model_2d_widget.dart';

import '../../../../support/test_ticker_mode_source.dart';
import 'model_2d/fixtures.dart';

void main() {
  setUp(() {
    AssetSourceRegistry.reset();
    TickerModeSourceRegistry.reset();
    TickerModeSourceRegistry.install(const TestTickerModeSource());
  });
  tearDown(() {
    AssetSourceRegistry.reset();
    TickerModeSourceRegistry.reset();
  });

  group('Model2dWidget', () {
    group('assets', () {
      testWidgets('source가 없으면 크기를 지킨 채 on_error만 보낸다', (tester) async {
        final sink = Model2dSink();

        await pumpModel2d(tester, {
          ...simpleProps,
          'width': 40,
          'height': 30,
        }, dispatch: sink);
        await tester.pump();

        expect(sink.actions, ['error']);
        expect(
          tester.getSize(find.byKey(const Key('model-2d-boundary'))),
          const Size(40, 30),
        );
      });

      testWidgets('설치된 source로 JSON과 이미지를 읽고 on_ready를 보낸다', (tester) async {
        final source = await simpleSource(tester);
        AssetSourceRegistry.install(source);
        final sink = Model2dSink();

        await pumpModel2d(tester, simpleProps, dispatch: sink);
        await settle(tester, () => sink.calls.isNotEmpty);

        expect(source.requests, ['/assets/simple.json', '/assets/atlas.png']);
        expect(sink.actions, ['ready']);
        expect(await pixelAt(tester, 5, 5), red);
      });
    });

    group('validation', () {
      /// Mounts [props] over a source serving the simple and rigged sprites
      /// and returns the paths it was asked for once the widget settled.
      Future<List<String>> mountRejected(
        WidgetTester tester,
        Map<String, Object?> props, {
        RecordingAssetSource? source,
      }) async {
        final files = source ?? await riggedSource(tester);
        AssetSourceRegistry.install(files);
        final sink = Model2dSink();

        await pumpModel2d(
          tester,
          {
            'animation': 'pull',
            ...props,
            'width': 30,
            'height': 20,
            'on_ready': 'ready',
            'on_error': 'error',
            'on_end': 'end',
          },
          dispatch: sink,
          key: UniqueKey(),
        );
        await settle(tester, () => sink.calls.isNotEmpty);
        await tester.pump(const Duration(milliseconds: 300));

        expect(sink.actions, ['error'], reason: '$props');
        expect(
          tester.getSize(find.byKey(const Key('model-2d-boundary'))),
          const Size(30, 20),
        );
        final requests = List.of(files.requests);
        AssetSourceRegistry.reset();
        return requests;
      }

      testWidgets('src가 없거나 format이 sprite가 아니면 아무것도 읽지 않는다', (tester) async {
        for (final props in <Map<String, Object?>>[
          {'format': 'sprite'},
          {'src': '/assets/rigged.json'},
          {'format': 'spine', 'src': '/assets/rigged.json'},
        ]) {
          expect(await mountRejected(tester, props), isEmpty);
        }
      });

      testWidgets('인라인 정의는 단독이든 src와 함께든 읽지 않고 거부한다', (tester) async {
        final inline = riggedSprite();
        for (final key in [
          'images',
          'frames',
          'bones',
          'joints',
          'layers',
          'mesh',
          'animations',
        ]) {
          final value = inline[key] ?? const <Object?>[];
          expect(
            await mountRejected(tester, {'format': 'sprite', key: value}),
            isEmpty,
          );
          expect(
            await mountRejected(tester, {
              'format': 'sprite',
              'src': '/assets/rigged.json',
              key: value,
            }),
            isEmpty,
          );
        }
      });

      testWidgets('src가 순수한 절대 에셋 경로가 아니면 읽지 않는다', (tester) async {
        for (final src in [
          'rigged.json',
          './rigged.json',
          '../rigged.json',
          '/assets/../rigged.json',
          '/assets/./rigged.json',
          '/assets//rigged.json',
          '//cdn.example.com/rigged.json',
          'https://cdn.example.com/assets/rigged.json',
          'file:///assets/rigged.json',
          '/assets/%2e%2e/rigged.json',
          r'/assets\rigged.json',
          '/assets/rigged.json?v=1',
          '/assets/rigged.json#x',
        ]) {
          expect(
            await mountRejected(tester, {'format': 'sprite', 'src': src}),
            isEmpty,
            reason: src,
          );
        }
      });

      testWidgets('JSON의 이미지 참조가 절대 에셋 경로가 아니면 이미지를 읽지 않는다', (tester) async {
        for (final image in [
          'atlas.png',
          './atlas.png',
          '../atlas.png',
          '/assets/../atlas.png',
          'https://cdn.example.com/atlas.png',
          '/assets/%2e%2e/atlas.png',
        ]) {
          final sprite = riggedSprite();
          (sprite['images']! as Map)['atlas'] = image;
          final source = await riggedSource(tester, sprite: sprite);
          expect(await mountRejected(tester, riggedProps, source: source), [
            '/assets/rigged.json',
          ], reason: image);
        }
      });

      testWidgets('깨진 JSON과 잘못된 정의는 이미지를 읽기 전에 거부한다', (tester) async {
        final corrupt = await riggedSource(tester);
        corrupt.files['/assets/rigged.json'] = Uint8List.fromList(
          utf8.encode('{"version": 1, "width": '),
        );
        expect(await mountRejected(tester, riggedProps, source: corrupt), [
          '/assets/rigged.json',
        ]);
        final binary = await riggedSource(tester);
        binary.files['/assets/rigged.json'] = Uint8List.fromList([0xff, 0xfe]);
        expect(await mountRejected(tester, riggedProps, source: binary), [
          '/assets/rigged.json',
        ]);

        final cases = <String, void Function(Map<String, Object?> s)>{
          'version': (s) => s['version'] = 2,
          'zero width': (s) => s['width'] = 0,
          'huge height': (s) => s['height'] = 5000,
          'no images': (s) => s['images'] = <String, Object?>{},
          'too many images': (s) => s['images'] = {
            for (var i = 0; i < 9; i++) 'i$i': '/assets/i$i.png',
          },
          'frame of unknown image': (s) =>
              _at(s, ['frames', 'a'])['image'] = 'missing',
          'short rect': (s) => _at(s, ['frames', 'a'])['rect'] = [0, 0, 2],
          'empty rect': (s) => _at(s, ['frames', 'a'])['rect'] = [0, 0, 0, 2],
          'unknown layer frame': (s) => _layers(s)[0]['frame'] = 'missing',
          'frame and mesh layer': (s) => _layers(s)[1]['frame'] = 'a',
          'neither frame nor mesh': (s) => _layers(s)[0].remove('frame'),
          'duplicate layer': (s) => _layers(s)[1]['name'] = 'body',
          'unknown parent': (s) => _bones(s)[1]['parent'] = 'missing',
          'parent cycle': (s) => _bones(s)[0]['parent'] = 'arm',
          'self parent': (s) => _bones(s)[1]['parent'] = 'arm',
          'duplicate bone': (s) => _bones(s)[1]['name'] = 'root',
          'too many bones': (s) => s['bones'] = [
            for (var i = 0; i < 65; i++) {'name': 'b$i', 'x': 0, 'y': 0},
          ],
          'negative weight': (s) => _weights(s)[0] = [
            ['root', -1],
            ['arm', 2],
          ],
          'zero weights': (s) => _weights(s)[0] = [
            ['root', 0],
          ],
          'unknown weight bone': (s) => _weights(s)[0] = [
            ['missing', 1],
          ],
          'too many influences': (s) => _weights(s)[0] = [
            for (var i = 0; i < 5; i++) ['root', 1],
          ],
          'weights per vertex mismatch': (s) => _weights(s).removeLast(),
          'triangle out of range': (s) =>
              _mesh(s)['triangles'] = [0, 1, 4, 0, 2, 3],
          'partial triangle': (s) => _mesh(s)['triangles'] = [0, 1, 2, 0],
          'short vertex': (s) => (_mesh(s)['vertices']! as List)[0] = [0, 0, 0],
          'zero duration': (s) => _clip(s)['duration'] = 0,
          'key after duration': (s) =>
              _at(_clip(s), ['layers', 'body'])['frame'] = [
                [0, 'a'],
                [150, 'b'],
              ],
          'keys out of order': (s) =>
              _at(_clip(s), ['layers', 'body'])['frame'] = [
                [50, 'a'],
                [10, 'b'],
              ],
          'unknown key frame': (s) =>
              _at(_clip(s), ['layers', 'body'])['frame'] = [
                [0, 'missing'],
              ],
          'track of unknown layer': (s) =>
              _at(_clip(s), ['layers'])['missing'] = {
                'opacity': [
                  [0, 1],
                ],
              },
          'track of unknown bone': (s) =>
              _at(_clip(s), ['bones'])['missing'] = {
                'rotate': [
                  [0, 1],
                ],
              },
          'frame track on mesh layer': (s) =>
              _at(_clip(s), ['layers'])['arm'] = {
                'frame': [
                  [0, 'a'],
                ],
              },
          'opacity out of range': (s) => _at(_clip(s), ['layers'])['arm'] = {
            'opacity': [
              [0, 2],
            ],
          },
          'animations list': (s) => s['animations'] = <Object?>[],
        };
        for (final MapEntry(:key, :value) in cases.entries) {
          final sprite = riggedSprite();
          value(sprite);
          final source = await riggedSource(tester, sprite: sprite);
          expect(await mountRejected(tester, riggedProps, source: source), [
            '/assets/rigged.json',
          ], reason: key);
        }
      });

      testWidgets('이미지 밖을 가리키는 atlas 영역과 UV는 읽은 뒤 거부한다', (tester) async {
        final outside = riggedSprite();
        _at(outside, ['frames', 'b'])['rect'] = [3, 0, 2, 2];
        final uv = riggedSprite();
        (_mesh(uv)['vertices']! as List)[1] = [4, 0, 5, 0];
        for (final sprite in [outside, uv]) {
          final source = await riggedSource(tester, sprite: sprite);
          expect(await mountRejected(tester, riggedProps, source: source), [
            '/assets/rigged.json',
            '/assets/atlas.png',
            '/assets/skin.png',
          ]);
        }
      });

      testWidgets('이미지를 읽지 못하면 on_error만 보내고 크기를 지킨다', (tester) async {
        final source = await riggedSource(tester);
        source.failures.add('/assets/skin.png');
        expect(await mountRejected(tester, riggedProps, source: source), [
          '/assets/rigged.json',
          '/assets/atlas.png',
          '/assets/skin.png',
        ]);
      });
    });

    group('sprite', () {
      /// Mounts the simple sprite with [props] and waits until it is ready.
      Future<(RecordingAssetSource, Model2dSink)> mountReady(
        WidgetTester tester,
        Map<String, Object?> props,
      ) async {
        final source = await simpleSource(tester);
        AssetSourceRegistry.install(source);
        final sink = Model2dSink();
        await pumpModel2d(tester, {...simpleProps, ...props}, dispatch: sink);
        await settle(tester, () => sink.calls.isNotEmpty);
        expect(sink.actions, ['ready']);
        return (source, sink);
      }

      testWidgets('프레임은 키 시각에 정확히 바뀌고 반복 없는 클립은 끝에 머문다', (tester) async {
        final (_, sink) = await mountReady(tester, {'animation': 'blink'});

        expect(await pixelAt(tester, 5, 5), red);
        await tester.pump(const Duration(milliseconds: 99));
        expect(await pixelAt(tester, 5, 5), red);
        await tester.pump(const Duration(milliseconds: 2));
        expect(await pixelAt(tester, 5, 5), blue);
        expect(sink.actions, ['ready']);

        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(await pixelAt(tester, 5, 5), blue);
        expect(sink.calls.last.$1, 'end');
        expect(sink.calls.last.$2, {'animation': 'blink'});
        await tester.pump(const Duration(seconds: 1));
        expect(sink.actions, ['ready', 'end']);
        expect(await pixelAt(tester, 5, 5), blue);
      });

      testWidgets('loop 클립은 duration마다 처음으로 돌아가고 on_end를 보내지 않는다', (
        tester,
      ) async {
        final (_, sink) = await mountReady(tester, {'animation': 'spin'});

        await tester.pump(const Duration(milliseconds: 150));
        expect(await pixelAt(tester, 5, 5), blue);
        await tester.pump(const Duration(milliseconds: 100));
        expect(await pixelAt(tester, 5, 5), red);
        await tester.pump(const Duration(milliseconds: 100));
        expect(await pixelAt(tester, 5, 5), blue);
        await tester.pump(const Duration(seconds: 2));
        expect(sink.actions, ['ready']);
      });

      testWidgets('animation_trigger가 바뀌면 같은 클립을 다시 읽지 않고 처음부터 튼다', (
        tester,
      ) async {
        final (source, sink) = await mountReady(tester, {
          'animation': 'blink',
          'animation_trigger': 1,
        });
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        expect(sink.actions, ['ready', 'end']);

        await pumpModel2d(tester, {
          ...simpleProps,
          'animation': 'blink',
          'animation_trigger': 2,
        }, dispatch: sink);
        await tester.pump();
        expect(await pixelAt(tester, 5, 5), red);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        expect(await pixelAt(tester, 5, 5), blue);
        expect(sink.actions, ['ready', 'end', 'end']);
        expect(source.requests, ['/assets/simple.json', '/assets/atlas.png']);
      });

      testWidgets('무관한 재빌드는 재생을 처음으로 돌리지 않는다', (tester) async {
        final (source, sink) = await mountReady(tester, {'animation': 'blink'});
        await tester.pump(const Duration(milliseconds: 60));

        await pumpModel2d(tester, {
          ...simpleProps,
          'animation': 'blink',
        }, dispatch: sink);
        await tester.pump(const Duration(milliseconds: 50));

        expect(await pixelAt(tester, 5, 5), blue);
        expect(source.requests, ['/assets/simple.json', '/assets/atlas.png']);
      });

      testWidgets('playing false는 현재 시각에 멈추고 true면 이어서 튼다', (tester) async {
        final (_, sink) = await mountReady(tester, {'animation': 'blink'});
        await tester.pump(const Duration(milliseconds: 50));

        await pumpModel2d(tester, {
          ...simpleProps,
          'animation': 'blink',
          'playing': false,
        }, dispatch: sink);
        await tester.pump(const Duration(seconds: 1));
        expect(await pixelAt(tester, 5, 5), red);
        expect(sink.actions, ['ready']);

        await pumpModel2d(tester, {
          ...simpleProps,
          'animation': 'blink',
          'playing': true,
        }, dispatch: sink);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(await pixelAt(tester, 5, 5), red);
        await tester.pump(const Duration(milliseconds: 20));
        expect(await pixelAt(tester, 5, 5), blue);
      });

      testWidgets('animation이 바뀌면 다시 읽지 않고 새 클립을 처음부터 튼다', (tester) async {
        final (source, sink) = await mountReady(tester, {'animation': 'spin'});
        await tester.pump(const Duration(milliseconds: 150));
        expect(await pixelAt(tester, 5, 5), blue);

        await pumpModel2d(tester, {
          ...simpleProps,
          'animation': 'blink',
        }, dispatch: sink);
        await tester.pump();
        expect(await pixelAt(tester, 5, 5), red);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        expect(sink.actions, ['ready', 'end']);
        expect(source.requests, ['/assets/simple.json', '/assets/atlas.png']);
      });

      testWidgets('없는 클립 이름은 기본 프레임에 머물고 on_end를 보내지 않는다', (tester) async {
        final (_, sink) = await mountReady(tester, {'animation': 'missing'});

        await tester.pump(const Duration(seconds: 1));
        expect(await pixelAt(tester, 5, 5), red);
        expect(sink.actions, ['ready']);
      });

      testWidgets('서로 다른 자산의 두 위젯은 각자 독립적으로 재생한다', (tester) async {
        final atlas = await tester.runAsync(simpleAtlas);
        final other = simpleSprite();
        (other['layers']! as List)[0] = {
          'name': 'body',
          'frame': 'b',
          'x': 0,
          'y': 0,
        };
        final source = RecordingAssetSource({
          '/assets/simple.json': jsonBytes(simpleSprite()),
          '/assets/other.json': jsonBytes(other),
          '/assets/atlas.png': atlas!,
        });
        AssetSourceRegistry.install(source);
        final first = Model2dSink();
        final second = Model2dSink();

        Widget view(String key, Map<String, Object?> props, Model2dSink sink) =>
            RepaintBoundary(
              key: Key(key),
              child: Builder(
                builder: (context) => Model2dWidget.build(
                  context,
                  {...simpleProps, ...props},
                  const [],
                  sink,
                ),
              ),
            );
        Future<void> pumpBoth({required bool secondPlaying}) =>
            tester.pumpWidget(
              Directionality(
                textDirection: TextDirection.ltr,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      view('first', {'animation': 'spin'}, first),
                      view('second', {
                        'src': '/assets/other.json',
                        'playing': secondPlaying,
                      }, second),
                    ],
                  ),
                ),
              ),
            );

        await pumpBoth(secondPlaying: true);
        await settle(
          tester,
          () => first.calls.isNotEmpty && second.calls.isNotEmpty,
        );
        expect(first.actions, ['ready']);
        expect(second.actions, ['ready']);
        expect(
          await pixelAt(tester, 5, 5, boundaryKey: const Key('first')),
          red,
        );
        expect(
          await pixelAt(tester, 5, 5, boundaryKey: const Key('second')),
          blue,
        );

        await tester.pump(const Duration(milliseconds: 150));
        await pumpBoth(secondPlaying: false);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          await pixelAt(tester, 5, 5, boundaryKey: const Key('first')),
          red,
        );
        expect(
          await pixelAt(tester, 5, 5, boundaryKey: const Key('second')),
          blue,
        );
        expect(source.requests.where((r) => r.endsWith('.json')), [
          '/assets/simple.json',
          '/assets/other.json',
        ]);
      });
    });

    group('mesh', () {
      /// Mounts [sprite] (default [riggedSprite]) playing [animation] and
      /// waits until it is ready. Pixels are model units × 10.
      Future<Model2dSink> mountRigged(
        WidgetTester tester, {
        Object? sprite,
        String animation = 'pull',
      }) async {
        AssetSourceRegistry.install(await riggedSource(tester, sprite: sprite));
        final sink = Model2dSink();
        await pumpModel2d(
          tester,
          {...riggedProps, 'animation': animation},
          dispatch: sink,
          key: UniqueKey(),
        );
        await settle(tester, () => sink.calls.isNotEmpty);
        expect(sink.actions, ['ready']);
        return sink;
      }

      Future<Color> model(WidgetTester tester, double x, double y) =>
          pixelAt(tester, x * 10, y * 10);

      testWidgets('정규화된 가중치로 중간 시각의 정점을 옮기고 UV와 프레임 전환은 같은 시간축을 따른다', (
        tester,
      ) async {
        await mountRigged(tester);

        expect(await model(tester, 0.5, 0.5), green);
        expect(await model(tester, 4.5, 1.5), const Color(0x00000000));

        await tester.pump(const Duration(milliseconds: 50));
        expect(await model(tester, 0.5, 0.5), blue);
        expect(await model(tester, 1.5, 1.5), green);
        expect(await model(tester, 4.5, 1.5), yellow);
        expect(await model(tester, 5.5, 1.5), const Color(0x00000000));

        await tester.pump(const Duration(milliseconds: 60));
        expect(await model(tester, 1.5, 1.5), blue);
        expect(await model(tester, 2.5, 1.5), green);
        expect(await model(tester, 5.5, 3.5), yellow);
        expect(await model(tester, 6.5, 1.5), const Color(0x00000000));
      });

      testWidgets('레이어는 뒤에서 앞으로 그리고 opacity·visible 트랙을 따른다', (tester) async {
        final sprite = riggedSprite();
        _clip(sprite)
          ..remove('bones')
          ..['layers'] = {
            'body': {
              'visible': [
                [0, true],
                [60, false],
              ],
            },
            'arm': {
              'opacity': [
                [0, 0],
                [100, 1],
              ],
            },
          };
        await mountRigged(tester, sprite: sprite);

        expect(await model(tester, 0.5, 0.5), red);
        await tester.pump(const Duration(milliseconds: 50));
        final blend = await model(tester, 0.5, 0.5);
        expect(blend.r, closeTo(0.5, 0.06));
        expect(blend.g, closeTo(0.5, 0.06));
        expect(blend.b, closeTo(0, 0.01));
        await tester.pump(const Duration(milliseconds: 20));
        final alone = await model(tester, 0.5, 0.5);
        expect(alone.r, closeTo(0, 0.01));
        expect(alone.g, closeTo(1, 0.01));
        expect(alone.a, closeTo(0.7, 0.06));
        await tester.pump(const Duration(milliseconds: 40));
        expect(await model(tester, 0.5, 0.5), green);

        final reversed = riggedSprite();
        final layers = reversed['layers']! as List;
        reversed['layers'] = [layers[1], layers[0]];
        _clip(reversed).remove('bones');
        AssetSourceRegistry.reset();
        await mountRigged(tester, sprite: reversed);
        expect(await model(tester, 0.5, 0.5), red);
        expect(await model(tester, 3.5, 1.5), yellow);
      });

      testWidgets('자식 관절은 부모 변환 위에 자기 피벗 기준 회전을 얹는다', (tester) async {
        final sprite = riggedSprite();
        sprite['bones'] = [
          {'name': 'root', 'x': 0, 'y': 0},
          {'name': 'arm', 'parent': 'root', 'x': 2, 'y': 2},
          {'name': 'hand', 'parent': 'arm', 'x': 2, 'y': 2},
        ];
        _mesh(sprite)['weights'] = [
          for (var i = 0; i < 4; i++)
            [
              ['hand', 1],
            ],
        ];
        _clip(sprite)['bones'] = {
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
          'hand': {
            'rotate': [
              [0, 0],
              [100, 180],
            ],
          },
        };
        await mountRigged(tester, sprite: sprite);
        expect(await model(tester, 0.5, 1.5), green);

        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump();
        expect(await model(tester, 4.5, 1.5), yellow);
        expect(await model(tester, 6.5, 1.5), green);
        expect(await model(tester, 2.5, 1.5), const Color(0x00000000));
      });

      testWidgets('bone을 가진 프레임 레이어는 그 관절을 강체로 따른다', (tester) async {
        final sprite = simpleSprite();
        sprite['width'] = 4;
        sprite['bones'] = [
          {'name': 'root', 'x': 0, 'y': 0},
        ];
        (sprite['layers']! as List)[0] = {
          'name': 'body',
          'frame': 'a',
          'bone': 'root',
        };
        (sprite['animations']! as Map)['move'] = {
          'duration': 100,
          'bones': {
            'root': {
              'translate': [
                [
                  0,
                  [0, 0],
                ],
                [
                  100,
                  [2, 0],
                ],
              ],
            },
          },
        };
        final atlas = await tester.runAsync(simpleAtlas);
        AssetSourceRegistry.install(
          RecordingAssetSource({
            '/assets/simple.json': jsonBytes(sprite),
            '/assets/atlas.png': atlas!,
          }),
        );
        final sink = Model2dSink();
        await pumpModel2d(tester, {
          ...simpleProps,
          'width': 40,
          'animation': 'move',
        }, dispatch: sink);
        await settle(tester, () => sink.calls.isNotEmpty);
        expect(await model(tester, 0.5, 0.5), red);

        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump();
        expect(await model(tester, 0.5, 0.5), const Color(0x00000000));
        expect(await model(tester, 2.5, 0.5), red);
      });
    });

    group('lifecycle', () {
      /// A source serving the simple sprite and a variant whose `body` shows
      /// frame `b` at rest, at `/assets/simple.json` and `/assets/other.json`.
      Future<RecordingAssetSource> twoSprites(WidgetTester tester) async {
        final source = await simpleSource(tester);
        final other = simpleSprite();
        (other['layers']! as List)[0] = {'name': 'body', 'frame': 'b'};
        source.files['/assets/other.json'] = jsonBytes(other);
        AssetSourceRegistry.install(source);
        return source;
      }

      testWidgets('같은 자산의 두 위젯 중 하나를 해제해도 다른 하나는 계속 재생한다', (tester) async {
        final source = await twoSprites(tester);
        final first = Model2dSink();
        final second = Model2dSink();
        Widget view(String key, Model2dSink sink) => RepaintBoundary(
          key: Key(key),
          child: Builder(
            builder: (context) => Model2dWidget.build(
              context,
              {...simpleProps, 'animation': 'spin'},
              const [],
              sink,
            ),
          ),
        );
        Future<void> pumpViews(List<Widget> views) => tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Row(mainAxisSize: MainAxisSize.min, children: views),
            ),
          ),
        );

        await pumpViews([view('first', first), view('second', second)]);
        await settle(
          tester,
          () => first.calls.isNotEmpty && second.calls.isNotEmpty,
        );
        expect(source.requests.where((r) => r == '/assets/simple.json'), [
          '/assets/simple.json',
          '/assets/simple.json',
        ]);

        await pumpViews([const SizedBox(width: 20), view('second', second)]);
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          await pixelAt(tester, 5, 5, boundaryKey: const Key('second')),
          blue,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          await pixelAt(tester, 5, 5, boundaryKey: const Key('second')),
          red,
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('느린 로드 중 src가 바뀌면 늦은 결과를 버리고 새 src만 보인다', (tester) async {
        final source = await twoSprites(tester);
        final gate = Completer<void>();
        source.gates['/assets/simple.json'] = gate;
        final sink = Model2dSink();

        await pumpModel2d(tester, simpleProps, dispatch: sink);
        await tester.pump();
        await pumpModel2d(tester, {
          ...simpleProps,
          'src': '/assets/other.json',
        }, dispatch: sink);
        await settle(tester, () => sink.calls.isNotEmpty);
        expect(sink.actions, ['ready']);
        expect(await pixelAt(tester, 5, 5), blue);

        gate.complete();
        await settle(tester, () => source.requests.length >= 5);
        await tester.pump(const Duration(milliseconds: 50));
        expect(await pixelAt(tester, 5, 5), blue);
        expect(sink.actions, ['ready']);
      });

      testWidgets('로드 중 해제하거나 실패할 이미지를 남긴 채 바꾸면 아무것도 보내지 않는다', (tester) async {
        final source = await twoSprites(tester);
        final gate = Completer<void>();
        source.gates['/assets/atlas.png'] = gate;
        source.failures.add('/assets/atlas.png');
        final sink = Model2dSink();

        await pumpModel2d(tester, {
          ...simpleProps,
          'animation': 'blink',
        }, dispatch: sink);
        await settle(tester, () => source.requests.length == 2);
        await tester.pumpWidget(const SizedBox());
        gate.complete();
        await settle(tester, () => false);
        expect(sink.actions, isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('실패할 이미지 로드 중 src를 바꾸면 이전 실패는 보내지 않는다', (tester) async {
        final source = await twoSprites(tester);
        final gate = Completer<void>();
        source.gates['/assets/atlas.png'] = gate;
        final sink = Model2dSink();

        await pumpModel2d(tester, simpleProps, dispatch: sink);
        await settle(tester, () => source.requests.length == 2);
        source.failures.add('/assets/atlas.png');
        source.gates.remove('/assets/atlas.png');
        await pumpModel2d(tester, {
          ...simpleProps,
          'src': '/assets/other.json',
        }, dispatch: sink);
        gate.complete();
        await settle(tester, () => sink.calls.isNotEmpty);
        await settle(tester, () => false);
        expect(sink.actions, ['error']);
        expect(sink.calls.length, 1);
      });

      testWidgets('잘못된 props에서 올바른 props로 바뀌면 새로 읽는다', (tester) async {
        final source = await twoSprites(tester);
        final sink = Model2dSink();

        await pumpModel2d(tester, {
          ...simpleProps,
          'format': 'other',
        }, dispatch: sink);
        await tester.pump();
        expect(sink.actions, ['error']);
        await pumpModel2d(tester, simpleProps, dispatch: sink);
        await settle(tester, () => sink.calls.length > 1);
        expect(sink.actions, ['error', 'ready']);
        expect(source.requests, ['/assets/simple.json', '/assets/atlas.png']);
        expect(await pixelAt(tester, 5, 5), red);
      });

      testWidgets('숨긴 동안은 그리지 않고 다시 보이면 이어서 재생하며 끝도 한 번만 보낸다', (tester) async {
        await twoSprites(tester);
        final sink = Model2dSink();
        const props = {...simpleProps, 'animation': 'blink'};

        await pumpModel2d(tester, props, dispatch: sink);
        await settle(tester, () => sink.calls.isNotEmpty);
        await tester.pump(const Duration(milliseconds: 50));
        await pumpModel2d(tester, props, dispatch: sink, shown: false);
        await tester.pump(const Duration(milliseconds: 500));
        expect(await pixelAt(tester, 5, 5), red);
        expect(sink.actions, ['ready']);

        await pumpModel2d(tester, props, dispatch: sink);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump();
        expect(await pixelAt(tester, 5, 5), blue);
        await tester.pump(const Duration(seconds: 1));
        expect(sink.actions, ['ready', 'end']);
      });
    });
  });
}

Map<String, Object?> _at(Map<String, Object?> json, List<String> path) {
  var node = json;
  for (final key in path) {
    node = node[key]! as Map<String, Object?>;
  }
  return node;
}

List<Map<String, Object?>> _layers(Map<String, Object?> s) =>
    (s['layers']! as List).cast<Map<String, Object?>>();

List<Map<String, Object?>> _bones(Map<String, Object?> s) =>
    (s['bones']! as List).cast<Map<String, Object?>>();

Map<String, Object?> _mesh(Map<String, Object?> s) =>
    _layers(s)[1]['mesh']! as Map<String, Object?>;

List<Object?> _weights(Map<String, Object?> s) =>
    _mesh(s)['weights']! as List<Object?>;

Map<String, Object?> _clip(Map<String, Object?> s) =>
    _at(s, ['animations', 'pull']);
