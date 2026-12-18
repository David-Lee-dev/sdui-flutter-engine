import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/schema/widget_schema_registry.dart';
import 'package:sdui_engine/src/contract/image_source.dart';
import 'package:sdui_engine/src/contract/global_state.dart';
import 'package:sdui_engine/src/contract/app_storage.dart';
import 'package:sdui_engine/src/contract/asset_source.dart';
import 'package:sdui_engine/src/contract/secure_storage.dart';
import 'package:sdui_engine/src/contract/model_3d_source.dart';
import 'package:sdui_engine/src/contract/video_source.dart';
import 'package:sdui_engine/src/contract/external_command.dart';
import 'package:sdui_engine/src/runtime/motion/_base.dart';
import 'package:sdui_engine/src/contract/network_client.dart';
import 'package:sdui_engine/src/engine.dart';
import 'package:sdui_engine/src/runtime/driver/driver_registry.dart';
import 'package:sdui_engine/src/runtime/media/asset_source_registry.dart';
import 'package:sdui_engine/src/runtime/media/image_source_registry.dart';
import 'package:sdui_engine/src/runtime/media/model_3d_source_registry.dart';
import 'package:sdui_engine/src/runtime/media/video_source_registry.dart';
import 'package:sdui_engine/src/runtime/motion/motion_factory.dart';
import 'package:sdui_engine/src/runtime/motion/ticker_mode_source_registry.dart';
import 'package:sdui_engine/src/runtime/transition/_base.dart';
import 'package:sdui_engine/src/runtime/transition/transition_factory.dart';
import 'package:sdui_engine/src/ir/model/page_transition.dart';
import 'package:sdui_engine/src/runtime/util/function_registry.dart';
import 'package:sdui_engine/src/runtime/widget/factory.dart';

import '../support/test_ticker_mode_source.dart';

class _ImageSource implements ImageSource {
  const _ImageSource();

  @override
  ImageResult resolve(ImageRequest request) => const NoImage();
}

class _VideoSource implements VideoSource {
  const _VideoSource();

  @override
  Future<SduiVideoController> controllerFor(VideoRequest request) =>
      throw UnimplementedError();
}

final class _Model3dSource extends Model3dSource {
  int warmUps = 0;

  @override
  Future<SduiModel3dController> controllerFor(Model3dRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> warmUp() async => warmUps++;
}

final class _AssetSource implements AssetSource {
  @override
  Future<Uint8List> load(String src) => throw UnimplementedError();
}

class _AppStorage implements AppStorage {
  final Map<String, Object?> _values = {};

  @override
  Object? get(String key) => _values[key];

  @override
  Future<void> set(String key, Object? value) async => _values[key] = value;
}

class _SecureStorage implements SecureStorage {
  @override
  Future<void> delete(String key) async {}

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}
}

class _InjectedCommand extends ExternalCommand {
  @override
  String get type => 'injected';

  @override
  Future<Object?> run(CommandInvocation invocation) async => null;
}

final class _AppMotion extends Motion {
  const _AppMotion();
  @override
  String get type => 'app_glow';
  @override
  MotionPlan plan(MotionParams params) =>
      const MotionPlan(duration: Duration(milliseconds: 1));
  @override
  Widget frame(
    BuildContext context,
    double t,
    Widget child,
    MotionParams params,
  ) => child;
}

final class _AppTransition extends PageTransitionEffect {
  const _AppTransition();
  @override
  String get type => 'app_transition';
  @override
  Widget build(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
    PageTransitionSpec spec,
  ) => child;
}

class _NetworkClient implements NetworkClient {
  const _NetworkClient();

  @override
  Future<NetworkResult> send(NetworkRequest request) async =>
      const NetworkResult();
}

final class _SingleSubscriptionState implements GlobalState {
  @override
  final changes = StreamController<Set<String>>().stream;

  @override
  Iterable<String> get keys => const [];

  @override
  Object? read(String key) => null;

  @override
  Future<void> write(Map<String, Object?> values) async {}

  @override
  Future<void> clear() async {}
}

void main() {
  group('Engine', () {
    tearDown(() {
      Engine.resetForTest();
      // Schema registry first — WidgetFactory.reset() re-seeds it.
      WidgetSchemaRegistry.reset();
      WidgetFactory.reset();
      DriverRegistry.reset();
      FunctionRegistry.reset();
      MotionFactory.reset();
      PageTransitionFactory.reset();
      ImageSourceRegistry.reset();
      VideoSourceRegistry.reset();
      Model3dSourceRegistry.reset();
      AssetSourceRegistry.reset();
      TickerModeSourceRegistry.reset();
    });

    group('initialize', () {
      test(
        'AC-G3a rejects invalid roots and non-broadcast sources before boot',
        () {
          void boot(String root, [GlobalState? state]) => Engine.initialize(
            networkClient: const _NetworkClient(),
            imageSource: const _ImageSource(),
            videoSource: const _VideoSource(),
            appStorage: _AppStorage(),
            secureStorage: _SecureStorage(),
            tickerMode: const TestTickerModeSource(),
            globalStateRoot: root,
            globalState: state,
          );
          for (final invalid in [
            '_bad',
            'bad.key',
            '1bad',
            'true',
            'else',
            'event',
            'data',
            'error',
          ]) {
            expect(() => boot(invalid), throwsArgumentError);
            expect(Engine.catalog, isNull);
          }
          expect(
            () => boot('shared', _SingleSubscriptionState()),
            throwsArgumentError,
          );
          expect(Engine.catalog, isNull);
          boot('shared');
          expect(Engine.catalog, isNotNull);
        },
      );

      test('model3dSource를 설치하고 부팅 뒤 백그라운드에서 warmUp을 한 번 부른다', () async {
        final source = _Model3dSource();
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          model3dSource: source,
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
        );
        await Future<void>.delayed(Duration.zero);

        expect(Model3dSourceRegistry.current, same(source));
        expect(source.warmUps, 1);
        expect(
          () => Model3dSourceRegistry.install(_Model3dSource()),
          throwsStateError,
        );
      });

      test('assetSource를 설치하고 부팅 뒤 바꾸지 못하게 얼린다', () {
        final source = _AssetSource();
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          assetSource: source,
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
        );

        expect(AssetSourceRegistry.current, same(source));
        expect(
          () => AssetSourceRegistry.install(_AssetSource()),
          throwsStateError,
        );
      });

      test('assetSource가 없으면 비워 두고 기존 부팅은 그대로 된다', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
        );

        expect(AssetSourceRegistry.current, isNull);
        expect(Engine.catalog!.widgets, contains('model_2d'));
      });

      test('tickerMode를 설치하고 부팅 뒤 바꾸지 못하게 얼린다 (R11)', () {
        const source = TestTickerModeSource();
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: source,
        );

        expect(TickerModeSourceRegistry.current, same(source));
        expect(
          () => TickerModeSourceRegistry.install(const TestTickerModeSource()),
          throwsStateError,
        );
      });

      test('model3dSource가 없으면 model 위젯은 poster만 쓰도록 비워 둔다', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
        );

        expect(Model3dSourceRegistry.current, isNull);
      });

      test('전달한 external command를 freeze 전에 등록해 resolve할 수 있다', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
          externalCommands: [_InjectedCommand()],
        );

        expect(DriverRegistry.resolve('injected').type, 'injected');
      });

      test('앱이 넘긴 위젯을 freeze 전에 등록해 템플릿이 그 _type을 쓸 수 있다', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
          widgets: {
            'app_owned': EagerSpec(
              (context, props, children) => const SizedBox.shrink(),
            ),
          },
        );

        expect(WidgetFactory.knows('app_owned'), isTrue);
        // 컴파일 검증도 같은 등록에서 스키마를 얻어야 한다 — 하나만 되면 기기에서 터진다.
        expect(WidgetSchemaRegistry.schemaFor('app_owned'), isNotNull);
      });

      test('앱이 넘긴 모션과 표현식 함수를 freeze 전에 등록한다', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
          motions: [const _AppMotion()],
          functions: {'appUpper': (args) => '${args.first}'.toUpperCase()},
        );

        expect(MotionFactory.resolve('app_glow'), isA<_AppMotion>());
        expect(FunctionRegistry.resolve('appUpper')!(['hi']), 'HI');
      });

      test('앱이 넘긴 page transition을 등록하고 부팅 카탈로그에 넣는다', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
          transitions: [const _AppTransition()],
        );
        expect(
          PageTransitionFactory.resolve('app_transition'),
          isA<_AppTransition>(),
        );
        expect(Engine.catalog!.transitions, contains('app_transition'));
      });

      test('부팅 카탈로그를 조립한다 — 위젯·커맨드·모션(프리셋 포함)·함수 전부 열거', () {
        Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
          motions: [const _AppMotion()],
          functions: {'appUpper': (args) => args.first},
        );

        final catalog = Engine.catalog!;
        expect(catalog.widgets.containsKey('column'), isTrue);
        expect(catalog.commands.contains('net'), isTrue);
        expect(catalog.motions, containsAll(['fade', 'fade_in', 'app_glow']));
        expect(catalog.functions, contains('appUpper'));
      });

      test('두 번째 initialize는 어떤 부수효과도 없이 즉시 거부된다', () {
        void boot() => Engine.initialize(
          networkClient: const _NetworkClient(),
          imageSource: const _ImageSource(),
          videoSource: const _VideoSource(),
          appStorage: _AppStorage(),
          secureStorage: _SecureStorage(),
          tickerMode: const TestTickerModeSource(),
        );
        boot();
        expect(boot, throwsStateError);
      });
    });
  });
}
