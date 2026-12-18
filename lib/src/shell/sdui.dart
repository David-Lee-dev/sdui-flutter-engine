import 'dart:async';

import 'package:flutter/widgets.dart'
    show BuildContext, Builder, Page, ValueKey, Widget;
import 'package:go_router/go_router.dart';

import '../contract/error_observer.dart';
import '../contract/network_client.dart';
import '../shell/sdui_service.dart';
import '../contract/image_source.dart';
import '../contract/global_state.dart';
import '../contract/asset_source.dart';
import '../contract/model_3d_source.dart';
import '../contract/app_storage.dart';
import '../contract/screen_loader.dart';
import '../contract/secure_storage.dart';
import '../contract/telemetry_sink.dart';
import '../contract/ticker_mode_source.dart';
import '../contract/video_source.dart';
import '../runtime/motion/_base.dart';
import '../runtime/transition/_base.dart';
import '../presentation/presentation.dart';
import 'exit_back_dispatcher.dart';
import 'screen_page.dart';
import '../impl/noop_telemetry_sink.dart';
import '../engine.dart';
import '../runtime/log/engine_log.dart';
import '../runtime/environment/global_environment.dart';
import '../runtime/telemetry/telemetry.dart';
import '../runtime/widget/factory.dart';
import 'sdui_screen_page_builder.dart';
import 'sdui_state.dart';

/// Batteries-included entry point for an SDUI app.
///
/// [initialize] requires an implementation for every dependency — the rule
/// is: the app implements and injects all of them; the package ships no
/// default implementations (the one exception is telemetry, which falls back
/// to a no-op sink so not observing is a valid choice). [router] returns a ready `GoRouter` serving every
/// screen at `/screens/:id`.
///
/// Apps that need full control can skip this facade and call
/// `Engine.initialize` + build their own router directly.
final class Sdui {
  const Sdui._();

  /// Whether telemetry delivery is currently on.
  ///
  /// Toggle at runtime — e.g. a user privacy opt-out. While off, events are
  /// dropped; the installed sink stays wired, so turning it back on needs no
  /// re-initialization. Defaults to on.
  static bool get telemetryEnabled => Telemetry.enabled;

  static set telemetryEnabled(bool value) => Telemetry.setEnabled(value);

  /// The screen loader chosen at [initialize] time.
  static ScreenLoader get screenLoader {
    final loader = SduiState.screenLoader;
    if (loader == null) {
      throw StateError('Sdui.initialize must run before Sdui.screenLoader.');
    }
    return loader;
  }

  /// Initializes the engine with the app's contract implementations.
  ///
  /// Every required seam ([ScreenLoader], [NetworkClient], media sources,
  /// storage) must be injected — where templates, data, storage, and media
  /// come from is the app's to define, and the engine refuses to guess it.
  /// Without them the app does not start. Optional seams carry package
  /// defaults: [telemetry] falls back to the no-op sink,
  /// [presentation]'s tap feedback to the stock ink ripple.
  ///
  /// **Drivers are sealed.** They are the engine's internal execution tools
  /// — they move with the engine, and apps cannot register or replace them.
  /// Needing a new driver means proposing a new engine capability for every
  /// consumer of this package (a contribution), not an app-side extension.
  /// App-specific capability ships as [services] ([SduiService] bundling
  /// [ExternalCommand]s): each command `type` becomes a template-callable
  /// `{ _type: ... }` and the engine routes to it knowing nothing else.
  ///
  /// [tickerMode] is the host's [TickerModeSource]: how paced motion tickers
  /// read `TickerMode` with the host's Flutter SDK (see its doc for 3.38 and
  /// 3.50 implementations).
  ///
  /// [model3dSource] is optional: it renders the `model_3d` widget's 3D surface,
  /// and without it `model_3d` shows its poster only. Its warm-up runs in the
  /// background after boot.
  ///
  /// [assetSource] is optional: it reads the bytes of the `model_2d` widget's
  /// sprite JSON and images (bundled first, cache or network — the app's
  /// policy). Without it `model_2d` keeps its layout empty and reports
  /// `on_error`.
  ///
  /// [preloadScreens] are loaded through [screenLoader] into an SDK-owned
  /// cache once configuration succeeds: a cached screen renders on its first
  /// frame and applies its root `_transition`. The returned future completes
  /// when every listed load has settled; failures are reported through the
  /// error observer and leave that id uncached. Configuration errors still
  /// throw synchronously. Engine shaders start loading in the background and
  /// are not part of the returned future.
  static Future<void> initialize({
    required ScreenLoader screenLoader,
    List<String> preloadScreens = const [],
    required NetworkClient networkClient,
    Map<String, NetworkClient> networkProtocols = const {},
    required ImageSource imageSource,
    required VideoSource videoSource,
    Model3dSource? model3dSource,
    AssetSource? assetSource,
    required AppStorage appStorage,
    required SecureStorage secureStorage,
    required TickerModeSource tickerMode,
    List<SduiService> services = const [],
    TelemetrySink? telemetry,
    Map<String, WidgetSpec> widgets = const {},
    List<Motion> motions = const [],
    List<PageTransitionEffect> transitions = const [],
    Map<String, Object? Function(List<Object?>)> functions = const {},
    SduiPresentation presentation = const SduiPresentation(),
    SduiErrorObserver? errorObserver,
    GlobalState? globalState,
    String globalStateRoot = 'global',
    SduiToastPresenter? toastPresenter,
    LogLevel? debugLogLevel,
    void Function(String line)? logOutput,
  }) {
    // Reject re-initialization before any side effect (service hooks, loader
    // swap) — Engine.initialize would only fail after those mutations.
    if (Engine.catalog != null) {
      throw StateError(
        'Sdui.initialize was already called — engine configuration is '
        'process-wide and freezes at first boot.',
      );
    }
    GlobalStateSession.validate(globalState, globalStateRoot);
    for (final service in services) {
      service.onRegister();
    }
    SduiState.screenLoader = screenLoader;
    SduiState.toastPresenter = toastPresenter;
    Engine.initialize(
      imageSource: imageSource,
      videoSource: videoSource,
      model3dSource: model3dSource,
      assetSource: assetSource,
      appStorage: appStorage,
      secureStorage: secureStorage,
      tickerMode: tickerMode,
      networkClient: networkClient,
      networkProtocols: networkProtocols,
      globalState: globalState,
      globalStateRoot: globalStateRoot,
      externalCommands: [for (final service in services) ...service.commands],
      telemetry: telemetry ?? const NoopTelemetrySink(),
      widgets: widgets,
      motions: motions,
      transitions: transitions,
      functions: functions,
      presentation: presentation,
      errorObserver: errorObserver,
      debugLogLevel: debugLogLevel,
      logOutput: logOutput,
    );
    return SduiState.cache.warm(preloadScreens, screenLoader);
  }

  /// Builds the app router.
  ///
  /// Every server-driven screen is served by the generic `/screens/:id` route;
  /// query parameters land in the root scope's state. Register additional
  /// [routes] for screens that need more than the generic path gives them:
  ///
  /// - **fast first paint** (pre-warm or bundle the template),
  /// - **bottom navigation / tab shells** (explicit `StatefulShellRoute`
  ///   branches so tab state survives switches),
  /// - custom transitions, guards, or deep-link aliases.
  ///
  /// A system back that nothing in the app handles fires the `exit_back`
  /// hooks of the visible scopes instead of closing the app; without one the
  /// app closes as usual.
  ///
  /// @param initialLocation First screen, `/screens/home` by default.
  /// @param routes App routes matched before the generic screen route.
  /// @param loader Screen loader override; defaults to [screenLoader].
  /// @param loadingBuilder Loading surface for [SduiScreenPage].
  /// @param errorBuilder Error surface for [SduiScreenPage].
  static GoRouter router({
    String initialLocation = '/screens/home',
    List<RouteBase> routes = const [],
    ScreenLoader? loader,
    SduiLoadingBuilder? loadingBuilder,
    SduiErrorBuilder? errorBuilder,
  }) {
    final route = GoRoute(
      path: '/screens/:id',
      pageBuilder: (context, state) {
        final child = Builder(
          builder: (context) => SduiScreenPage(
            key: ValueKey(state.uri.toString()),
            screenId: state.pathParameters['id']!,
            loader: loader ?? screenLoader,
            params: state.uri.queryParameters,
            loadingBuilder: loadingBuilder,
            errorBuilder: errorBuilder,
          ),
        );
        return page(
          context,
          state,
          screenId: state.pathParameters['id']!,
          loader: loader ?? screenLoader,
          child: child,
        );
      },
    );
    return ExitBackRouter(
      initialLocation: initialLocation,
      routes: [...routes, route],
    );
  }

  /// Builds the [Page] for an engine screen, for app routes that serve
  /// engine screens outside the generic `/screens/:id` route:
  ///
  /// ```dart
  /// GoRoute(
  ///   path: '/:screenId',
  ///   pageBuilder: (context, state) => Sdui.page(
  ///     context,
  ///     state,
  ///     screenId: state.pathParameters['screenId']!,
  ///     child: SduiScreenPage(...),
  ///   ),
  /// )
  /// ```
  ///
  /// Pass [loader] when the child loads with an override, so the transition
  /// and the content come from the same source. Defaults to [screenLoader].
  static Page<void> page(
    BuildContext context,
    GoRouterState state, {
    required String screenId,
    required Widget child,
    ScreenLoader? loader,
  }) => buildScreenPage(
    context,
    state,
    screenId: screenId,
    loader: loader,
    child: child,
  );
}
