import 'package:sdui_engine/src/contract/asset_source.dart';

/// Defines the process-wide policy for reading asset bytes.
final class AssetSourceRegistry {
  const AssetSourceRegistry._();

  static AssetSource? _current;

  /// Returns the installed asset policy, or null when the app installed none
  /// (the `model_2d` widget then stays empty and reports `on_error`).
  static AssetSource? get current => _current;

  static bool _frozen = false;

  /// Installs [source], or throws [StateError] after [freeze] has been called.
  static void install(AssetSource source) {
    if (_frozen) throw StateError('AssetSource is frozen');
    _current = source;
  }

  /// Prevents subsequent asset-policy installation.
  static void freeze() => _frozen = true;

  /// Removes the installed policy and permits installation again.
  static void reset() {
    _current = null;
    _frozen = false;
  }
}
