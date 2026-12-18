import 'dart:typed_data';

/// Reads the bytes of an engine asset by its template path.
///
/// The `model_2d` widget reads its sprite JSON and the images that JSON names
/// through this source. The app owns where the bytes come from — a bundled
/// copy first, a cache, then the network — and the engine never guesses: the
/// paths it asks for are absolute asset paths such as `/assets/abc123.webp`.
///
/// Throw, or complete with an error, when the asset cannot be read; the
/// widget then reports `on_error` and keeps its layout.
abstract interface class AssetSource {
  Future<Uint8List> load(String src);
}
