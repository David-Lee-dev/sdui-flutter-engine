import 'dart:async';

import 'contract/error_observer.dart';
import 'contract/external_command.dart';
import 'contract/image_source.dart';
import 'contract/global_state.dart';
import 'contract/app_storage.dart';
import 'contract/asset_source.dart';
import 'contract/secure_storage.dart';
import 'contract/telemetry_sink.dart';
import 'contract/model_3d_source.dart';
import 'contract/ticker_mode_source.dart';
import 'contract/video_source.dart';
import 'runtime/driver/app_storage_driver.dart';
import 'runtime/driver/secure_storage_driver.dart';
import 'contract/network_client.dart';
import 'runtime/driver/net_driver.dart';
import 'runtime/motion/_base.dart';
import 'presentation/presentation.dart';
import 'runtime/engine_presentation.dart';
import 'runtime/environment/global_environment.dart';
import 'package:sdui_engine/src/compile/schema/command_schema.dart';
import 'package:sdui_engine/src/compile/schema/language_catalog.dart';
import 'package:sdui_engine/src/compile/schema/widget_schema_registry.dart';
import 'runtime/motion/composite/presets.dart';
import 'runtime/motion/motion_factory.dart';
import 'runtime/motion/ticker_mode_source_registry.dart';
import 'runtime/transition/_base.dart';
import 'runtime/transition/transition_factory.dart';
import 'runtime/util/function_registry.dart';
import 'runtime/driver/driver_registry.dart';
import 'runtime/driver/external_driver.dart';
import 'runtime/engine_catalog.dart';
import 'runtime/engine_errors.dart';
import 'runtime/log/engine_log.dart';
import 'runtime/media/asset_source_registry.dart';
import 'runtime/media/image_source_registry.dart';
import 'runtime/media/shader_registry.dart';
import 'runtime/media/model_3d_source_registry.dart';
import 'runtime/media/video_source_registry.dart';
import 'runtime/telemetry/telemetry.dart';
import 'runtime/widget/factory.dart';

/// The engine's one-time startup entry point.
///
/// Wires the app's concrete services into the engine's static catalog and
/// freezes it. Call exactly once when the app builds, before any screen mounts.
/// There is no engine instance — this configures process-wide engine state and
/// locks it (see [EngineCatalog.freeze]).
final class Engine {
  const Engine._();

  /// Installs application services and freezes the process-wide engine state.
  ///
  /// Drivers are sealed engine internals — apps extend the template language
  /// through [externalCommands]/services, custom [widgets], [motions], and
  /// [functions], never by registering drivers.
  ///
  /// @param tickerMode The host's [TickerModeSource]: how the engine's paced
  ///   motion tickers read `TickerMode` with the host's Flutter SDK.
  /// @param telemetry Optional app-owned telemetry delivery boundary.
  /// @param model3dSource Optional 3D renderer for the `model_3d` widget; without
  ///   one, `model_3d` renders its poster only. Its [Model3dSource.warmUp] runs in
  ///   the background once boot completes.
  /// @param assetSource Optional asset byte reader for the `model_2d` widget;
  ///   without one, `model_2d` keeps its layout empty and reports `on_error`.
  /// @param widgets App-owned widget specs keyed by their template `_type`.
  ///   Use this for widgets that need an SDK the engine must not depend on —
  ///   the engine only routes the type, exactly as it does for
  ///   [ExternalCommand].
  static void initialize({
    required NetworkClient networkClient,
    Map<String, NetworkClient> networkProtocols = const {},
    required ImageSource imageSource,
    required VideoSource videoSource,
    Model3dSource? model3dSource,
    AssetSource? assetSource,
    required AppStorage appStorage,
    required SecureStorage secureStorage,
    required TickerModeSource tickerMode,
    List<ExternalCommand> externalCommands = const [],
    TelemetrySink? telemetry,
    Map<String, WidgetSpec> widgets = const {},
    List<Motion> motions = const [],
    List<PageTransitionEffect> transitions = const [],
    Map<String, Object? Function(List<Object?>)> functions = const {},
    SduiPresentation presentation = const SduiPresentation(),
    SduiErrorObserver? errorObserver,
    GlobalState? globalState,
    String globalStateRoot = 'global',
    LogLevel? debugLogLevel,
    void Function(String line)? logOutput,
  }) {
    // Single-shot: a second initialize would partially mutate frozen global
    // state (services registered, loader swapped) before failing — reject it
    // atomically, before any side effect.
    if (_catalog != null) {
      throw StateError(
        'Engine.initialize was already called — engine configuration is '
        'process-wide and freezes at first boot.',
      );
    }
    GlobalStateSession.validate(globalState, globalStateRoot);
    if (globalState != null) GlobalStateSession.install(globalState);
    if (debugLogLevel != null) {
      EngineLog.configure(minLevel: debugLogLevel, colors: true);
    }
    if (logOutput != null) EngineLog.configure(output: logOutput);
    EnginePresentation.value = presentation;
    if (errorObserver != null) EngineErrors.observer = errorObserver;
    ImageSourceRegistry.install(imageSource);
    VideoSourceRegistry.install(videoSource);
    if (model3dSource != null) Model3dSourceRegistry.install(model3dSource);
    if (assetSource != null) AssetSourceRegistry.install(assetSource);
    TickerModeSourceRegistry.install(tickerMode);
    DriverRegistry.installEngineOwned(
      NetDriver(client: networkClient, protocols: networkProtocols),
    );
    DriverRegistry.installEngineOwned(AppStorageDriver(store: appStorage));
    DriverRegistry.installEngineOwned(
      SecureStorageDriver(store: secureStorage),
    );
    for (final command in externalCommands) {
      DriverRegistry.register(ExternalDriver(command));
    }
    if (telemetry != null) Telemetry.install(telemetry);
    WidgetFactory.registerAll(widgets);
    MotionFactory.registerAll(motions);
    PageTransitionFactory.registerAll(transitions);
    FunctionRegistry.registerAll(functions);
    // Built-in catalogs are lazily seeded — force them before the freeze and
    // the snapshot, or a boot with no custom widgets would assemble an empty
    // catalog (or throw on post-freeze seeding).
    WidgetFactory.ensureRegistered();
    DriverRegistry.ensureRegistered();
    EngineCatalog.freeze(globalStateRoot: globalStateRoot);
    _catalog = snapshotCatalog();
    // Shaders load in the background: shapes paint with the Path fallback
    // until their program is ready, so boot never waits on it.
    unawaited(ShaderRegistry.warmUp());
    if (model3dSource != null) unawaited(_warmUpModel3d(model3dSource));
  }

  static Future<void> _warmUpModel3d(Model3dSource source) async {
    try {
      await source.warmUp();
    } catch (error) {
      EngineLog.warn('Model3dSource.warmUp failed: $error', tag: 'model_3d');
    }
  }

  /// The language as the runtime currently stands: registry snapshots for
  /// widgets/commands plus the live motion/function enumerations. Used to
  /// assemble the boot catalog, and by bare mounts (no [initialize]) so
  /// runtime-registered customs still validate.
  static LanguageCatalog snapshotCatalog() => LanguageCatalog(
    widgets: WidgetSchemaRegistry.all(),
    globalStateRoot: WidgetSchemaRegistry.globalStateRoot,
    commands: CommandSchemaRegistry.all(),
    motions: {...MotionFactory.types(), ...MotionPresets.names()},
    transitions: PageTransitionFactory.types(),
    functions: FunctionRegistry.names(),
  );

  /// The frozen language catalog assembled at [initialize], or `null` before
  /// boot (bare test mounts compile against a registry snapshot instead).
  static LanguageCatalog? get catalog => _catalog;

  static LanguageCatalog? _catalog;

  /// Clears the boot-time catalog so tests can initialize again.
  static void resetForTest() {
    _catalog = null;
    GlobalStateSession.reset();
  }

  /// The active coordinated handle for reading and writing shared state.
  static GlobalState get globalState => GlobalStateSession.current;
}
