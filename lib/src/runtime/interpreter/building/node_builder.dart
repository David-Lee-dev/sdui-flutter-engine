import 'dart:collection';

import 'package:flutter/widgets.dart';

import 'package:sdui_engine/src/ir/model/directive/_base.dart';
import 'package:sdui_engine/src/ir/model/layout_protocol.dart';
import 'package:sdui_engine/src/ir/model/presence_config.dart';
import '../../log/engine_log.dart';
import '../../environment/_base.dart';
import '../expression_evaluator.dart';
import '../../motion/_base.dart';
import '../../motion/composite/presets.dart';
import '../../motion/motion_factory.dart';
import '../../widget/factory.dart';
import '../../widget/contract/action_sink.dart';
import '../../util/props_resolver.dart';
import '../../wrapper/interaction.dart';
import '../../wrapper/scroll_event_wrapper.dart';
import '../../wrapper/motion.dart';
import '../../wrapper/presence.dart';
import '../../wrapper/scope/bound_builder.dart';
import '../../wrapper/scope/morph_scope.dart';
import '../../wrapper/scope/press_scope.dart';
import '../../wrapper/scope/scope.dart';
import '../../wrapper/scope/skeleton_scope.dart';
import 'observer/loop_observer.dart';
import 'observer/condition_observer.dart';
import 'observer/plain_observer.dart';
import 'observer/switch_observer.dart';

/// Converts compiled directives into reactive widget boundaries.
///
/// Directive dispatch remains separate from plain-node assembly so loops and
/// branches can rebuild only their own observer boundary.
final class NodeBuilder {
  const NodeBuilder._();

  /// Indexes of `_motion` layers turned off per node element after their
  /// parameters failed to evaluate; a layer stays off for the node's lifetime.
  static final _offMotions = Expando<Set<int>>('NodeBuilder.offMotions');

  /// Builds the observer or scope boundary represented by [directive].
  static Widget build(Directive directive) {
    return switch (directive) {
      PlainDirective node => _plain(node),
      ConditionDirective cond => ConditionObserver(directive: cond),
      LoopDirective loop => LoopObserver(directive: loop),
      MorphDirective morph when morph.spring != null => SpringMorphScope(
        directive: morph,
        child: _isolated(morph.child),
      ),
      MorphDirective morph => MorphScope(
        directive: morph,
        child: morph.repeat ? _isolated(morph.child) : build(morph.child),
      ),
      SwitchDirective sw => SwitchObserver(directive: sw),
      // A scope with lifecycle hooks (a section that loads or ticks) repaints
      // only its own section, not the sections around it. Other scopes change
      // only with an interaction, so they stay unisolated (no layer per row).
      ScopeDirective scope => Scope(
        config: scope.config,
        actions: scope.actions,
        lifecycle: scope.lifecycle,
        skeleton: _scopeBones(scope),
        tracksLoading: scope.tracksLoading,
        presence: scope.presence,
        skeletonStyle: scope.skeletonStyle,
        child: scope.lifecycle.isEmpty
            ? build(scope.child)
            : _isolated(scope.child),
      ),
      SkeletonDirective skeleton => SkeletonSlot(
        bones: build(skeleton.bones),
        boxed: _holdsInBox(skeleton.child),
        path: skeleton.path,
        presence: skeleton.presence,
        child: build(skeleton.child),
      ),
      MergedBonesDirective merged => MergedBones(
        merge: merged.merge,
        child: build(merged.bones),
      ),
    };
  }

  /// The bones of [scope]'s `_skeleton`, which a slot holds in a box: none,
  /// with a warning, when the scope's child is not a box there.
  static Widget? _scopeBones(ScopeDirective scope) {
    final bones = scope.skeleton;
    if (bones == null) return null;
    if (_holdsInBox(scope.child)) return build(bones);
    EngineLog.warn(
      '"_skeleton" at ${scope.path} is skipped: the node is not a box '
      '(parent data or sliver), which a skeleton box would move out of its '
      'parent; showing the content',
      tag: 'scope',
    );
    return null;
  }

  /// Whether a skeleton slot can hold what [directive] builds: a box that
  /// is not parent data, by the registered declarations.
  static bool _holdsInBox(Directive directive) =>
      _parentDataOf(directive) == ParentDataOutput.none &&
      produces(directive) == LayoutProtocol.box;

  /// How a presence slot can hold what [directive] builds: in a box, in
  /// place (a parent-data widget), or not at all (`null`: a sliver, or a
  /// `dismissible`, which plays its own removal and must leave the tree as
  /// soon as it is dismissed). An app-registered widget may return parent
  /// data, so it is placed in place too, and so is a `container` around a
  /// parent-data output: it is only valid as a bare `container`, which
  /// builds no render object and hands its child to its parent.
  static PresenceMode? presenceMode(Directive directive) => switch (directive) {
    PlainDirective node
        when _parentDataOf(node) != ParentDataOutput.none ||
            !WidgetFactory.isBuiltin(node.type) =>
      _sliver(node.type) ? null : PresenceMode.inPlace,
    PlainDirective node when _handsOnInPlace(node) => PresenceMode.inPlace,
    PlainDirective node =>
      node.type == 'dismissible' || _sliver(node.type)
          ? null
          : PresenceMode.box,
    ConditionDirective cond => _presenceModeOf([
      for (final branch in cond.branches) branch.body,
      ?cond.fallback,
    ]),
    SwitchDirective sw => _presenceModeOf([
      for (final branch in sw.cases) branch.branch,
      ?sw.fallback,
    ]),
    LoopDirective loop =>
      loopWrapProduces(loop.wrap) == LayoutProtocol.sliver
          ? null
          : PresenceMode.box,
    MorphDirective morph => presenceMode(morph.child),
    ScopeDirective scope => presenceMode(scope.child),
    SkeletonDirective skeleton => presenceMode(skeleton.child),
    MergedBonesDirective() => PresenceMode.box,
  };

  /// The layout protocol [directive] builds, which its empty or failed
  /// output keeps; `null` for bodies of both kinds, which validation
  /// rejects.
  static LayoutProtocol? produces(Directive directive) => producesOf(
    directive,
    (type) => WidgetFactory.specFor(type)?.produces ?? LayoutProtocol.box,
  );

  /// Whether the widget type is a sliver.
  static bool _sliver(String type) =>
      WidgetFactory.specFor(type)?.produces == LayoutProtocol.sliver;

  /// The parent data [directive] builds, by the registered declarations.
  static ParentDataOutput _parentDataOf(Directive directive) => parentDataOf(
    directive,
    (type) =>
        WidgetFactory.schemaOf(type)?.parentDataOutput ?? ParentDataOutput.none,
    _passesChild,
  );

  /// Whether the widget type passes its single child through, by the
  /// registered declaration.
  static PassesChild? _passesChild(String type) =>
      WidgetFactory.schemaOf(type)?.passesChild;

  /// Whether [node] passes an in-place output through to its parent.
  static bool _handsOnInPlace(PlainDirective node) {
    final child = passThrough(node, _passesChild);
    return child != null && presenceMode(child) == PresenceMode.inPlace;
  }

  static PresenceMode? _presenceModeOf(List<Directive> bodies) {
    var mode = PresenceMode.box;
    for (final body in bodies) {
      final each = presenceMode(body);
      if (each == null) return null;
      if (each == PresenceMode.inPlace) mode = each;
    }
    return mode;
  }

  /// Builds the output of [directive] (a cond or switch) showing [body]
  /// under [key], or nothing when [body] is `null`: in a presence slot when
  /// [presence] is on and the bodies fit one, plainly otherwise. Nothing in
  /// a sliver position is an empty sliver.
  static Widget branch(
    Directive directive,
    PresenceConfig presence,
    Object key,
    Directive? body,
  ) {
    final mode = presence.enabled && _canSwitch(directive)
        ? presenceMode(directive)
        : null;
    if (mode == null) {
      if (body != null) return build(body);
      return produces(directive) == LayoutProtocol.sliver
          ? const SliverToBoxAdapter()
          : const SizedBox.shrink();
    }
    return PresenceGroup.single(
      config: presence,
      mode: mode,
      childKey: key,
      child: body == null ? null : Scope.retained(child: build(body)),
    );
  }

  /// Whether [directive]'s output can ever change. An `_else`-only cond, the
  /// transparent layer templates use to nest loops, always shows its one
  /// body; a presence box around it has nothing to animate and hides the
  /// body's render object from a parent that checks its direct children
  /// (`serpentine` needs each row to be a `serpentine_row`).
  static bool _canSwitch(Directive directive) => switch (directive) {
    ConditionDirective cond => cond.branches.isNotEmpty,
    SwitchDirective sw => sw.cases.isNotEmpty,
    _ => true,
  };

  /// Builds [directive] as the direct widget of a continuously animating
  /// morph or of a scope: a plain box node gets its own repaint boundary,
  /// unless it builds parent data the boundary cannot go inside.
  static Widget _isolated(Directive directive) =>
      directive is PlainDirective &&
          _parentDataOf(directive) != ParentDataOutput.opaque
      ? _plain(directive, isolate: true)
      : build(directive);

  /// A plain node's observer, under its press scope when it declares
  /// `pressed_as`.
  static Widget _plain(PlainDirective node, {bool isolate = false}) {
    final observer = PlainObserver(directive: node, isolate: isolate);
    final pressed = node.pressedAs;
    return pressed == null
        ? observer
        : PressScope(name: pressed, child: observer);
  }

  /// Resolves and assembles one [PlainDirective] against [env].
  ///
  /// Child delivery follows the widget specification, then motion, interaction,
  /// scroll events, the repaint boundary ([isolate]) and identity wrappers are
  /// applied in that order. For a parent-data widget (`positioned`,
  /// `expanded`, ...) all but the identity wrapper go around its child.
  static Widget assemble(
    BuildContext context,
    PlainDirective directive,
    Environment env, {
    bool isolate = false,
  }) {
    final deferredRoot = directive.deferredAnchorItems?.root;
    final compiledProps =
        deferredRoot != null &&
            (env.globalRoot == deferredRoot ||
                identical(
                  env.lookup(deferredRoot, includeGlobal: false),
                  Environment.absentBinding,
                ))
        ? directive.propsWithDeferredAnchorItems()
        : directive.props;
    final resolved = ExpressionEvaluator.resolveMap(compiledProps, env);
    Map<String, Object?> props = resolved;
    _PropAudit? audit;
    // Property reads become the debug-only schema, avoiding a second catalog
    // that could drift from widget builders. The assertion removes all release cost.
    assert(() {
      audit = _PropAudit(resolved);
      props = audit!;
      return true;
    }());
    final spec = WidgetFactory.specFor(directive.type);
    // A sliver must stay the direct render child of its viewport, so it never
    // gets a (box) repaint boundary.
    final box = spec?.produces != LayoutProtocol.sliver;
    Widget widget = switch (spec) {
      SlotSpec spec => spec.build(context, props, {
        for (final entry in directive.slots.entries)
          entry.key: build(entry.value),
      }),
      BuilderSpec spec => spec.build(
        context,
        props,
        directive.children.length,
        (index, {Map<String, Object?> vars = const {}}) {
          if (index < 0 || index >= directive.children.length) return null;
          final child = build(directive.children[index]);
          return vars.isEmpty ? child : Scope.ofState(vars, child: child);
        },
      ),
      EagerSpec spec => spec.build(context, props, [
        for (final child in directive.children) build(child),
      ]),
      BoundSpec spec => BoundBuilder(
        bind: PropsResolver.text(props['bind']),
        fieldId:
            PropsResolver.text(props['id']) ??
            PropsResolver.text(props['bind']) ??
            directive.path,
        validation: PropsResolver.text(props['error_text']) == null
            ? null
            : 'invalid',
        on: directive.on,
        builder: (context, value, onChanged, onSubmit) =>
            spec.build(context, props, value, onChanged, onSubmit),
      ),
      ActionSpec spec => spec.build(context, props, [
        for (final child in directive.children) build(child),
      ], Scope.actionHost(context)),
      null => throw StateError('Unknown widget type: "${directive.type}".'),
    };
    assert(() {
      audit?.warnUnread(directive.type, directive.path);
      return true;
    }());
    final interactive = directive.on.keys.any(
      InteractionWrapper.events.contains,
    );
    final scrolls = directive.on.keys.any(ScrollEventWrapper.events.contains);
    if (directive.motions.isNotEmpty || interactive || scrolls || isolate) {
      widget = _inside(
        widget,
        (child) => _decorate(
          context,
          directive,
          env,
          props,
          child,
          interactive: interactive,
          scrolls: scrolls,
          isolate: isolate && box,
          box: box,
        ),
      );
    }
    final key = directive.key;
    return key == null
        ? widget
        : KeyedSubtree(key: ValueKey(key), child: widget);
  }

  /// Applies [decorate] to the child of a parent-data widget, which must stay
  /// the direct widget of its parent, or to [widget] itself otherwise.
  static Widget _inside(Widget widget, Widget Function(Widget) decorate) =>
      switch (widget) {
        Positioned p => Positioned(
          key: p.key,
          left: p.left,
          top: p.top,
          right: p.right,
          bottom: p.bottom,
          width: p.width,
          height: p.height,
          child: decorate(p.child),
        ),
        Expanded e => Expanded(
          key: e.key,
          flex: e.flex,
          child: decorate(e.child),
        ),
        Flexible f => Flexible(
          key: f.key,
          flex: f.flex,
          fit: f.fit,
          child: decorate(f.child),
        ),
        Spacer s => Expanded(
          key: s.key,
          flex: s.flex,
          child: decorate(const SizedBox.shrink()),
        ),
        _ => decorate(widget),
      };

  /// Wraps a node's [widget] in its motion, interaction, scroll-event and
  /// repaint-boundary layers. Only a [box] node gets repaint boundaries.
  static Widget _decorate(
    BuildContext context,
    PlainDirective directive,
    Environment env,
    Map<String, Object?> props,
    Widget widget, {
    required bool interactive,
    required bool scrolls,
    required bool isolate,
    required bool box,
  }) {
    final off = _offMotions[context];
    for (final (index, motion) in directive.motions.indexed) {
      if (off != null && off.contains(index)) continue;
      final phase = switch (motion.params['on']) {
        'exit' => MotionPhase.exit,
        'both' => MotionPhase.both,
        _ => MotionPhase.enter,
      };
      final List<(Motion, MotionParams)> atoms;
      try {
        var resolved = ExpressionEvaluator.resolveMap(motion.params, env);
        if (resolved.containsKey('on')) resolved = {...resolved}..remove('on');
        atoms = [
          for (final atom in MotionPresets.expand(motion.type, resolved))
            (MotionFactory.resolve(atom.type), MotionParams(atom.params)),
        ];
      } catch (error) {
        (_offMotions[context] ??= {}).add(index);
        EngineLog.widget.stilled(
          context,
          directive.path,
          '_motion "${motion.type}" params failed: ${error.runtimeType}',
        );
        continue;
      }
      for (final (atom, params) in atoms) {
        widget = MotionWrapper(
          motion: atom,
          params: params,
          path: directive.path,
          repaintBoundary: box,
          phase: phase,
          child: widget,
        );
      }
    }
    if (interactive) {
      final node =
          LoopTelemetryScope.maybeOf(
            context,
          )?.node(type: directive.type, path: directive.path) ??
          ActionNode(type: directive.type, path: directive.path);
      widget = InteractionWrapper(
        on: directive.on,
        node: node,
        timing: directive.timing,
        // Resolved here, in the node's own frame — a loop item's `${item.x}`
        // means nothing in the scope that declares the action.
        payloads: ExpressionEvaluator.resolveMap(directive.onEvent, env),
        feedback: directive.tapFeedback,
        onPressed: directive.pressedAs == null ? null : PressScope.of(context),
        child: widget,
      );
    }
    if (scrolls) {
      widget = ScrollEventWrapper(
        on: directive.on,
        timing: directive.timing,
        endThreshold: PropsResolver.number(props['end_threshold']),
        startThreshold: PropsResolver.number(props['start_threshold']),
        child: widget,
      );
    }
    return isolate ? RepaintBoundary(child: widget) : widget;
  }
}

/// Records property reads so unsupported keys can be diagnosed in debug builds.
class _PropAudit extends MapView<String, Object?> {
  _PropAudit(super.map);

  final Set<String> _read = {};

  @override
  Object? operator [](Object? key) {
    if (key is String) _read.add(key);
    return super[key];
  }

  void warnUnread(String type, String path) {
    final unread = [
      for (final key in keys)
        if (!_read.contains(key)) key,
    ];
    if (unread.isEmpty) return;

    EngineLog.widget.unknownProps(type, unread, path);
  }
}
