import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Reads the [TickerMode] that governs a widget, for the engine's paced
/// animation tickers.
///
/// The engine is compiled with the host app's Flutter SDK, and reading
/// [TickerMode] differs between SDKs: 3.38 exposes a `ValueListenable<bool>`
/// (`TickerMode.getNotifier`), while 3.50 adds `TickerModeData` (`enabled` and
/// `forceFrames`), `TickerMode.getValuesNotifier` and `Ticker.forceFrames`, and
/// deprecates the old API. Code that names a symbol one SDK lacks does not
/// compile there, so the engine ships no implementation: every host implements
/// this contract against its own SDK and passes it to `Sdui.initialize` /
/// `Engine.initialize` (`tickerMode:`).
///
/// Flutter 3.38-era hosts:
///
/// ```dart
/// final class AppTickerModeSource implements TickerModeSource {
///   const AppTickerModeSource();
///
///   @override
///   ValueListenable<Object> notifierOf(BuildContext context) =>
///       TickerMode.getNotifier(context);
///
///   @override
///   bool apply(Object mode, Ticker ticker) => mode as bool;
/// }
/// ```
///
/// Flutter 3.50+ hosts:
///
/// ```dart
/// final class AppTickerModeSource implements TickerModeSource {
///   const AppTickerModeSource();
///
///   @override
///   ValueListenable<Object> notifierOf(BuildContext context) =>
///       TickerMode.getValuesNotifier(context);
///
///   @override
///   bool apply(Object mode, Ticker ticker) {
///     final values = mode as TickerModeData;
///     ticker.forceFrames = values.forceFrames;
///     return values.enabled;
///   }
/// }
/// ```
abstract interface class TickerModeSource {
  /// The listenable of the [TickerMode] that governs [context], registering
  /// [context] as its dependent; the engine asks again when the dependency
  /// changes and listens to it for value changes.
  ValueListenable<Object> notifierOf(BuildContext context);

  /// Applies [mode], a value of a [notifierOf] listenable, to [ticker] and
  /// returns whether ticking is enabled. The engine sets [Ticker.muted]
  /// itself, combining this with its own offscreen pause.
  bool apply(Object mode, Ticker ticker);
}
