import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:sdui_engine/src/contract/ticker_mode_source.dart';

/// The host [TickerModeSource] for engine tests, written against the
/// development SDK (Flutter 3.50 `TickerModeData`), as a 3.50 host would.
final class TestTickerModeSource implements TickerModeSource {
  const TestTickerModeSource();

  @override
  ValueListenable<Object> notifierOf(BuildContext context) =>
      TickerMode.getValuesNotifier(context);

  @override
  bool apply(Object mode, Ticker ticker) {
    final values = mode as TickerModeData;
    ticker.forceFrames = values.forceFrames;
    return values.enabled;
  }
}
