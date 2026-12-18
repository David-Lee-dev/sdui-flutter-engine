import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:sdui_engine/src/contract/asset_source.dart';

import '../../../../../compile/schema/builtin_language.dart';
import '../../../../log/engine_log.dart';
import '../../../../media/asset_source_registry.dart';
import '../../../../motion/frame_clock.dart';
import '../../../../util/props_resolver.dart';
import '../../../contract/action_sink.dart';
import 'sprite_asset.dart';
import 'sprite_painter.dart';

/// `model_2d` — Plays a data-driven 2D sprite from an external JSON asset.
///
/// ```yaml
/// _type: model_2d
/// format: sprite
/// src: /assets/radish.json
/// animation: pull
/// animation_trigger: '${touch_count}'
/// width: 211
/// height: 211
/// on_end: harvest
/// ```
///
/// Props:
/// - `format` (`text`, required) — the asset format; `sprite` is the only one.
/// - `src` (`text`, required) — absolute asset path of the sprite JSON, read
///   through the installed `AssetSource`. The definition is never inline.
/// - `animation` (`text`, default `null`) — the clip to play; without one, or
///   with an unknown name, the rest pose shows.
/// - `animation_trigger` (`any`, default `null`) — restarts `animation` from
///   its start whenever this value changes.
/// - `playing` (`flag`, default `true`) — `false` holds the playhead.
/// - `width`, `height` (`size`), `aspect_ratio` (`number`, default `1`) — the
///   box; the model space is fitted inside it (contain, centred).
/// - `on_ready` (`text`) — dispatched once the sprite for `src` is loaded.
/// - `on_error` (`text`) — dispatched when the props are invalid, no source
///   is installed, or reading or validating the sprite fails. The box keeps
///   its size and stays empty.
/// - `on_end` (`text`) — dispatched with `{animation}` when a non-looping
///   clip reaches its end; never on failure.
///
/// Child: none.
///
/// Each widget loads, plays and disposes its own asset on its own ticker;
/// two widgets on the same `src` never affect each other.
final class Model2dWidget {
  const Model2dWidget._();

  static Widget build(
    BuildContext context,
    Map<String, Object?> props,
    List<Widget> children,
    ActionSink? dispatch,
  ) {
    return _Model2dView(
      src: PropsResolver.text(props['src']),
      invalid: _invalid(props),
      width: PropsResolver.size(context, props['width']),
      height: PropsResolver.size(context, props['height']),
      aspectRatio: PropsResolver.number(props['aspect_ratio']) ?? 1,
      animation: PropsResolver.text(props['animation']),
      trigger: props['animation_trigger'],
      playing: PropsResolver.flag(props['playing']) ?? true,
      onEnd: PropsResolver.text(props['on_end']),
      onReady: PropsResolver.text(props['on_ready']),
      onError: PropsResolver.text(props['on_error']),
      dispatch: dispatch,
    );
  }

  /// Why [props] cannot load, or null: the format must be `sprite`, the
  /// definition must not be inline, and `src` must be an absolute asset path.
  static String? _invalid(Map<String, Object?> props) {
    final format = PropsResolver.text(props['format']);
    if (format != 'sprite') return 'unsupported format "$format"';
    for (final key in BuiltinLanguage.model2dInlineKeys) {
      if (props.containsKey(key)) return 'inline "$key" is not allowed';
    }
    final src = PropsResolver.text(props['src']);
    if (src == null || !isSpriteAssetPath(src)) {
      return 'src "$src" is not an absolute asset path';
    }
    return null;
  }
}

class _Model2dView extends StatefulWidget {
  const _Model2dView({
    required this.src,
    required this.invalid,
    required this.width,
    required this.height,
    required this.aspectRatio,
    required this.animation,
    required this.trigger,
    required this.playing,
    required this.onEnd,
    required this.onReady,
    required this.onError,
    required this.dispatch,
  });

  final String? src;

  /// Why the props cannot load, or null.
  final String? invalid;
  final double? width;
  final double? height;
  final double aspectRatio;
  final String? animation;
  final Object? trigger;
  final bool playing;
  final String? onEnd;
  final String? onReady;
  final String? onError;
  final ActionSink? dispatch;

  @override
  State<_Model2dView> createState() => _Model2dViewState();
}

class _Model2dViewState extends State<_Model2dView>
    with ClockedTickerProviderStateMixin {
  SpriteAsset? _asset;
  int _generation = 0;
  late final Ticker _ticker;

  /// The playhead in milliseconds into the clip; the painter listens to it.
  final _time = ValueNotifier<double>(0);

  /// The playhead when the ticker last started.
  double _origin = 0;

  /// Whether the non-looping clip reached its end since it last started.
  bool _ended = false;

  SpriteClip? get _clip => _asset?.data.animations[widget.animation];

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    pauseOffscreen = true;
    _load();
  }

  void _load() {
    final generation = ++_generation;
    final source = AssetSourceRegistry.current;
    final src = widget.src;
    final invalid = widget.invalid;
    if (invalid != null) {
      _failSoon(generation, invalid);
      return;
    }
    if (source == null || src == null) {
      _failSoon(generation, 'no AssetSource installed');
      return;
    }
    unawaited(_read(source, src, generation));
  }

  Future<void> _read(AssetSource source, String src, int generation) async {
    try {
      final asset = await SpriteAsset.load(source, src);
      if (!mounted || generation != _generation) {
        asset.dispose();
        return;
      }
      setState(() => _asset = asset);
      _dispatch(widget.onReady);
      _restart();
    } catch (error) {
      if (!mounted || generation != _generation) return;
      EngineLog.warn('sprite "$src" failed to load: $error', tag: 'model_2d');
      _dispatch(widget.onError);
    }
  }

  void _failSoon(int generation, String reason) {
    EngineLog.warn('model_2d unavailable: $reason', tag: 'model_2d');
    scheduleMicrotask(() {
      if (mounted && generation == _generation) _dispatch(widget.onError);
    });
  }

  /// Plays the current clip from its start.
  void _restart() {
    final animation = widget.animation;
    if (animation != null && _asset != null && _clip == null) {
      EngineLog.warn('sprite has no animation "$animation"', tag: 'model_2d');
    }
    if (_ticker.isActive) _ticker.stop();
    _ended = false;
    _time.value = 0;
    _sync();
  }

  /// Runs the ticker while a clip plays, from the current playhead.
  void _sync() {
    final run = _clip != null && widget.playing && !_ended;
    if (run && !_ticker.isActive) {
      _origin = _time.value;
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration elapsed) {
    final clip = _clip;
    if (clip == null) return;
    var t = _origin + elapsed.inMicroseconds / 1000;
    if (clip.loop) {
      t %= clip.duration;
    } else if (t >= clip.duration) {
      t = clip.duration;
      _ended = true;
      _ticker.stop();
      _endSoon(widget.animation!);
    }
    _time.value = t;
  }

  /// Dispatches `on_end` outside the frame callback, unless a reload or a
  /// restart superseded the clip that ended.
  void _endSoon(String animation) {
    final generation = _generation;
    scheduleMicrotask(() {
      if (mounted && generation == _generation && _ended) {
        _dispatch(widget.onEnd, event: {'animation': animation});
      }
    });
  }

  @override
  void didUpdateWidget(_Model2dView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.src != widget.src || oldWidget.invalid != widget.invalid) {
      _unload();
      _load();
      return;
    }
    if (oldWidget.animation != widget.animation ||
        oldWidget.trigger != widget.trigger) {
      _restart();
    } else if (oldWidget.playing != widget.playing) {
      _sync();
    }
  }

  /// Releases the current asset and stops playback; a load still in flight
  /// is superseded by the generation bump in [_load] or [dispose].
  void _unload() {
    if (_ticker.isActive) _ticker.stop();
    _asset?.dispose();
    _asset = null;
    _ended = false;
    _time.value = 0;
  }

  void _dispatch(String? action, {Object? event}) {
    if (action != null) widget.dispatch?.handle(action, event: event);
  }

  @override
  void dispose() {
    _generation++;
    _unload();
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final asset = _asset;
    final content = asset == null
        ? const SizedBox.expand()
        : CustomPaint(
            painter: SpritePainter(asset: asset, clip: _clip, time: _time),
            size: Size.infinite,
          );
    final width = widget.width;
    final height = widget.height;
    if (width != null && height != null) {
      return SizedBox(width: width, height: height, child: content);
    }
    return SizedBox(
      width: width,
      height: height,
      child: AspectRatio(aspectRatio: widget.aspectRatio, child: content),
    );
  }
}
