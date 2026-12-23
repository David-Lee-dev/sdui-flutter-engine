import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../engine_host.dart';
import '../../engine_subtree.dart';
import '../../engine_presentation.dart';
import '../../util/props_resolver.dart';
import '../../motion/_base.dart';
import '../../motion/composite/presets.dart';
import '../../motion/motion_factory.dart';
import '../../telemetry/telemetry.dart';
import '../../wrapper/motion.dart';

/// Selects the modal layout and its default entrance behavior.
///
/// Dialogs fade in. Bottom sheets slide their full height from below the screen
/// without fading their content, while the backdrop still fades. A command's
/// `motion` preset replaces the native sheet slide with the preset plus fade.
/// Dialogs own overflow scrolling. Bottom-sheet templates own it within the 80%
/// cap so pinned footers can put a Flexible scroll area in a min-sized Column.
enum ModalVariant { dialog, bottomSheet }

/// Allows a modal stack entry to request an animated close.
///
/// A request that arrives before the frame attaches (the modal opened and
/// closed before its first build) is held and delivered on attach. The first
/// request wins, like a second close during the exit.
class ModalCloseController {
  void Function(Object? result)? _onClose;
  ({Object? result})? _pending;

  void requestClose([Object? result]) {
    final onClose = _onClose;
    if (onClose != null) return onClose(result);
    _pending ??= (result: result);
  }

  void _attach(void Function(Object? result) onClose) {
    _onClose = onClose;
    final pending = _pending;
    _pending = null;
    if (pending != null) onClose(pending.result);
  }
}

/// Renders modal content in an isolated engine root with backdrop and exit handling.
class ModalFrame extends StatefulWidget {
  const ModalFrame({
    super.key,
    required this.content,
    this.data,
    this.host,
    this.modalId,
    this.screenId,
    required this.variant,
    this.align,
    this.motion,
    this.dismissible = true,
    this.background,
    required this.controller,
    this.isTop,
    required this.onClosed,
  });

  final Object content;
  final Map<String, Object?>? data;

  final EngineHost? host;

  /// The template-facing id of the modal being shown (TELEMETRY.md §2).
  final String? modalId;

  /// The screen that opened this modal, which its events belong to.
  ///
  /// Together with [modalId] this is what makes the frame an observable
  /// surface; with either missing the frame records nothing, which is what a
  /// bare frame built directly in a test does.
  final String? screenId;

  final ModalVariant variant;

  final String? align;

  final String? motion;
  final bool dismissible;

  /// The body's surface color, from the command's `background` param.
  ///
  /// `null` (param absent) → the theme's surface color: a modal always has an
  /// opaque backing by default, so templates need not paint one. `'none'` →
  /// transparent, for fully custom bodies (image popups). Any other value is
  /// parsed as a color and used verbatim.
  final Object? background;
  final ModalCloseController controller;

  /// Whether this is the opening mount's top modal; `null` means it is.
  final bool Function()? isTop;

  final void Function(Object? result, bool dismissed) onClosed;

  @override
  State<ModalFrame> createState() => _ModalFrameState();
}

class _ModalFrameState extends State<ModalFrame>
    with SingleTickerProviderStateMixin {
  // Lets tests distinguish the sheet slide from framework page transitions.
  static const _sheetSlideKey = ValueKey<String>('modal-sheet-slide');

  late final AnimationController _presence = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  late final Animation<Offset> _sheetSlide =
      Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero).animate(
        CurvedAnimation(
          parent: _presence,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        ),
      );
  bool _closing = false;

  /// This showing's `surface_view_id` (TELEMETRY.md §2), or `null` when the
  /// frame has no identity to report under.
  ///
  /// A modal is a surface of its own, not a screen visit: it is an overlay, so
  /// the screen underneath keeps `ModalRoute.isCurrent` and its dwell clock
  /// keeps running. This frame owns the `screen_view` for the surface exactly
  /// as `ScreenPage` owns it for a screen; the body's [EngineRunner] owns the
  /// matching `screen_leave` because it is the one measuring dwell and scroll.
  String? _surfaceViewId;

  /// Why this modal closed, read back by the body's [EngineRunner] when it
  /// emits the surface's `screen_leave`. Set before the exit animation so it
  /// is in place by the time the body unmounts.
  String? _exitReason;

  bool get _observable => widget.modalId != null && widget.screenId != null;

  @override
  void initState() {
    super.initState();
    _presence.forward();
    if (_observable) _openSurface();
    widget.controller._attach((result) => _exit(result, false));
  }

  void _openSurface() {
    final surfaceViewId = Telemetry.newId();
    _surfaceViewId = surfaceViewId;
    Telemetry.record(
      'screen_view',
      screenId: widget.screenId,
      screenViewId: surfaceViewId,
      properties: {
        'surface_type': 'modal',
        'modal_id': widget.modalId,
        'from': widget.screenId,
      },
    );
  }

  void _exit(Object? result, bool dismissed) {
    if (_closing) return;
    _closing = true;
    _exitReason = dismissed ? 'dismissed' : 'closed';
    _presence.reverse().whenComplete(() => widget.onClosed(result, dismissed));
  }

  void _onBackdrop() {
    if (widget.dismissible) _exit(null, true);
  }

  /// The layers open inside the body; see [ModalBackScope].
  final List<VoidCallback> _layers = [];

  /// A system back closes the body's topmost layer, else acts as a backdrop
  /// tap. During the exit it does nothing.
  void _onBack() {
    if (_closing) return;
    if (_layers.isEmpty) return _onBackdrop();
    _layers.last();
  }

  @override
  void dispose() {
    widget.controller._onClose = null;
    _presence.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // The keyboard overlays the viewport rather than resizing it, so a sheet
    // pinned to the physical bottom sits underneath it — its own text field
    // ends up hidden behind the keys that are typing into it.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return _ModalBack(
      onBack: _onBack,
      isTop: widget.isTop ?? () => true,
      child: Stack(
        children: [
          Positioned.fill(
            child: FadeTransition(
              opacity: _presence,
              child: GestureDetector(
                onTap: _onBackdrop,
                behavior: HitTestBehavior.opaque,
                child: ColoredBox(
                  color: EnginePresentation.value.modal.barrierColor,
                ),
              ),
            ),
          ),
          Positioned.fill(child: _positioned(size, keyboard)),
        ],
      ),
    );
  }

  Widget _positioned(Size size, double keyboard) {
    // Height budget is measured against what the keyboard leaves visible.
    // For sheets this includes the bottom inset the surface paints behind.
    final style = EnginePresentation.value.modal;
    final available = size.height - keyboard;
    final maxHeight =
        available *
        (widget.variant == ModalVariant.dialog
            ? style.dialogMaxHeightFactor
            : style.sheetMaxHeightFactor);
    if (widget.variant == ModalVariant.dialog) {
      final box = SizedBox(
        width: size.width * style.dialogWidthFactor,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(child: _content()),
        ),
      );
      // Centre within what the keyboard leaves visible, not the whole viewport —
      // otherwise a centred dialog's lower half sits under the keys.
      return Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: SafeArea(
          child: Align(
            alignment: _dialogAlign(),
            child: FadeTransition(opacity: _presence, child: _entrance(box)),
          ),
        ),
      );
    }
    // Bottom sheets slide natively without a content fade unless a command
    // explicitly replaces that entrance with a motion preset plus fade.
    final box = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: _content(),
    );
    final content = Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      // Keep landscape side insets; the bottom one is handled inside the
      // surface (see [_content]) so the surface itself reaches the bottom edge.
      child: SafeArea(top: false, bottom: false, child: box),
    );
    if (widget.motion == null) {
      return Align(
        alignment: Alignment.bottomCenter,
        child: SlideTransition(
          key: _sheetSlideKey,
          position: _sheetSlide,
          child: content,
        ),
      );
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: FadeTransition(opacity: _presence, child: _entrance(content)),
    );
  }

  // Deliberately no `errorBuilder` override here: `TukErrorScreen` is a
  // full-viewport `Scaffold` (its own background fill, a fixed-size centered
  // image, SafeArea assumptions) meant to replace an entire screen, not to
  // sit inside this frame's constrained sheet/dialog box — squeezed in here
  // it would clip and look broken. Its retry button also re-fetches the
  // *screen* template via ScreenPage's loader, which has nothing to do with
  // a modal body sourced from `modalTemplates` already resolved on the
  // parent screen. A modal body that fails to compile leaves the opening
  // screen live underneath, so it stays on EngineRunner's bare-text default,
  // which never crashes and degrades gracefully inside any box size.
  /// Resolves the body's backing color; see [ModalFrame.background].
  Color? _backgroundColor(BuildContext context) {
    final raw = widget.background;
    if (raw == null) return Theme.of(context).colorScheme.surface;
    if (raw == 'none' || raw == false) return null;
    return PropsResolver.color(raw) ?? Theme.of(context).colorScheme.surface;
  }

  Widget _content() {
    final color = _backgroundColor(context);
    // Sheets round their top edge, dialogs every corner — applied here (not
    // in the template) so the default surface never bleeds past the box.
    final radius = Radius.circular(EnginePresentation.value.modal.borderRadius);
    final shape = widget.variant == ModalVariant.dialog
        ? BorderRadius.all(radius)
        : BorderRadius.vertical(top: radius);
    final body = EngineSubtree.mount(
      EngineSubtreeRequest(
        template: _template,
        rootData: widget.data ?? const {},
        host: widget.host,
        // All-or-nothing: a partially identified surface would have the body
        // reporting dwell against a visit id nobody issued.
        screenId: _observable ? widget.screenId : null,
        screenViewId: _surfaceViewId,
        surfaceType: _observable ? 'modal' : null,
        modalId: _observable ? widget.modalId : null,
        resolveExitReason: () => _exitReason,
      ),
    );
    // A sheet's surface runs behind the home indicator while its body stops
    // above it, so templates need no bottom `safe_area`. A transparent sheet
    // paints its own card, which then owns the inset like a scaffold body.
    final lifted = widget.variant == ModalVariant.bottomSheet && color != null
        ? SafeArea(top: false, left: false, right: false, child: body)
        : body;
    return Material(
      type: color == null ? MaterialType.transparency : MaterialType.canvas,
      color: color,
      borderRadius: shape,
      clipBehavior: color == null ? Clip.none : Clip.antiAlias,
      child: ModalBackScope(layers: _layers, child: lifted),
    );
  }

  Widget _entrance(Widget child) {
    final name = _motionName;
    if (name == null || name == 'none' || name == 'fade') return child;
    try {
      var wrapped = child;
      for (final atom in MotionPresets.expand(name, const {})) {
        wrapped = MotionWrapper(
          motion: MotionFactory.resolve(atom.type),
          params: MotionParams(atom.params),
          child: wrapped,
        );
      }
      return wrapped;
    } catch (_) {
      return child;
    }
  }

  String? get _motionName => widget.motion;

  Alignment _dialogAlign() => switch (widget.align) {
    'top' => Alignment.topCenter,
    'bottom' => Alignment.bottomCenter,
    _ => Alignment.center,
  };

  Map<String, Object?> get _template => widget.content is Map
      ? Map<String, Object?>.from(widget.content as Map)
      : const {};
}

/// Takes every system back while its modal is what the user sees, so nothing
/// beneath the modal reacts.
///
/// A modal is an overlay entry, which no router knows about, so it registers
/// with the router's back dispatcher itself. The latest listener is asked
/// first: a nested modal or an app's own `BackButtonListener` opened above
/// this one goes before it.
///
/// On Android it also blocks the route beneath, as a `PopScope` there would.
/// Flutter then keeps reporting to the OS that it handles backs, a predictive
/// back gesture does not pop that route, and a mount without a router still
/// closes the modal.
///
/// A widget of its own so the inherited values it reads never rebuild the
/// modal's body.
class _ModalBack extends StatefulWidget {
  const _ModalBack({
    required this.onBack,
    required this.isTop,
    required this.child,
  });

  /// Runs on a back this modal takes. The back is consumed either way.
  final VoidCallback onBack;

  /// Whether no other modal of the mount is above this one. A blocked pop
  /// tells every modal on the route at once.
  final bool Function() isTop;

  final Widget child;

  @override
  State<_ModalBack> createState() => _ModalBackState();
}

class _ModalBackState extends State<_ModalBack> {
  late final _RouteBlock _block = _RouteBlock(() {
    if (widget.isTop() && _isVisible()) widget.onBack();
  });
  ModalRoute<Object?>? _blocked;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_blocked != null || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _blocked = _routeBeneath()?..registerPopEntry(_block);
  }

  @override
  void dispose() {
    _blocked?.unregisterPopEntry(_block);
    _block.canPopNotifier.dispose();
    super.dispose();
  }

  /// The route this modal covers: the top one of the navigator whose overlay
  /// holds the modal, else the one around the modal's overlay.
  ModalRoute<Object?>? _routeBeneath() {
    final navigator = Navigator.maybeOf(context);
    if (navigator == null || navigator.overlay != Overlay.maybeOf(context)) {
      return ModalRoute.of(context);
    }
    Route<Object?>? top;
    // Pops nothing: the first route asked, the top one, ends the walk.
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return switch (top) {
      final ModalRoute<Object?> route => route,
      _ => null,
    };
  }

  Future<bool> _onSystemBack() async {
    if (!_isVisible()) return false;
    widget.onBack();
    return true;
  }

  /// Visible as for a scope's `remount`, read through every enclosing route: a
  /// dialog on an outer navigator covers the modal without muting its tickers.
  bool _isVisible() {
    if (!TickerMode.of(context)) return false;
    var route = ModalRoute.of(context);
    while (route != null) {
      if (!route.isCurrent) return false;
      final navigator = route.navigator;
      route = navigator == null ? null : ModalRoute.of(navigator.context);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    if (Router.maybeOf(context)?.backButtonDispatcher == null) {
      return widget.child;
    }
    return BackButtonListener(
      onBackButtonPressed: _onSystemBack,
      child: widget.child,
    );
  }
}

/// Blocks the pops of the route it is registered on and reports each one.
class _RouteBlock extends PopEntry<Object?> {
  _RouteBlock(this.onBlocked);

  final VoidCallback onBlocked;

  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier(false);

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (!didPop) onBlocked();
  }
}
