import 'package:sdui_engine/src/contract/ticker_mode_source.dart';

/// Holds the host's [TickerModeSource] for the engine's paced tickers.
final class TickerModeSourceRegistry {
  const TickerModeSourceRegistry._();

  static TickerModeSource? _current;

  /// Returns the installed source, or null on a bare mount without
  /// `Engine.initialize` (tickers then ignore `TickerMode`).
  static TickerModeSource? get current => _current;

  static bool _frozen = false;

  /// Installs [source], or throws [StateError] after [freeze] has been called.
  static void install(TickerModeSource source) {
    if (_frozen) throw StateError('TickerModeSource is frozen');
    _current = source;
  }

  /// Prevents subsequent installation.
  static void freeze() => _frozen = true;

  /// Removes the installed source and permits installation again.
  static void reset() {
    _current = null;
    _frozen = false;
  }
}
