import 'package:meta/meta.dart';

import 'package:sdui_engine/src/ir/model/action/command.dart';
import 'package:sdui_engine/src/ir/model/directive/_base.dart';
import 'package:sdui_engine/src/ir/model/layout_protocol.dart';
import 'package:sdui_engine/src/ir/model/interaction_events.dart';
import 'schema/builtin_language.dart';
import 'schema/language_catalog.dart';
import 'schema/widget_schema.dart';
import 'package:sdui_engine/src/ir/compiled_value.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import 'invalid_template_exception.dart';

/// Validates template declarations and structural contracts before mounting.
///
/// Every referenced top-level binding root must exist in its lexical declaration
/// chain, including root data, enclosing scope state, and loop frames. Nested
/// properties remain nullable at runtime. Validation covers inactive branches so
/// template defects cannot remain hidden until a branch is selected.
final class TemplateValidator {
  /// The recognized `_loop._wrap` strategies: the names of [loopWraps], for
  /// cross-checking against [LoopObserver]'s dispatch in tests.
  @visibleForTesting
  static final Set<String> knownWraps = Set.unmodifiable(loopWraps.keys);

  /// Validates [root] using [declared] as the outermost binding declarations.
  ///
  /// Throws [InvalidTemplateException] for undeclared references, invalid action
  /// references, unknown catalog entries, or incompatible structural contracts.
  /// One validation run's catalog — an instance per [validate] call, so
  /// there is no mutable static and no reentrancy assumption.
  TemplateValidator._(
    this._catalog,
    this._features,
    this._root,
    this._rootData,
  );

  final LanguageCatalog _catalog;
  final Set<String> _features;
  final Directive _root;
  final Set<String> _rootData;

  String? get _globalRoot =>
      _features.contains(BuiltinLanguage.globalStateFeature)
      ? _catalog.globalStateRoot
      : null;

  bool get _statePaths => _features.contains(BuiltinLanguage.statePathFeature);

  /// Widgets that measure their subtree by intrinsic size, which a
  /// `layout_builder` below them cannot answer.
  static const _intrinsicTypes = {'intrinsic_width', 'intrinsic_height'};

  /// How many [_intrinsicTypes] nodes enclose the node being walked.
  int _intrinsicDepth = 0;

  /// How many legacy `_scope._skeleton` bone trees enclose the node being
  /// walked; inside one, binding and action references are not checked.
  int _unbound = 0;

  static void validate(
    Directive root,
    Set<String> declared, {
    LanguageCatalog? catalog,
    Set<String> features = const {},
  }) {
    // Root data is writable through the root scope. An engine root is mounted
    // under a box parent that takes no parent data, so a bare sliver or
    // parent-data root is structurally invalid.
    final validator = TemplateValidator._(
      catalog ?? LanguageCatalog.fromRegistries(),
      features,
      root,
      declared,
    );
    final globalRoot = validator._globalRoot;
    validator._walk(
      root,
      {...declared, ?globalRoot},
      declared,
      const {},
      LayoutProtocol.box,
      ParentDataKind.none,
    );
  }

  /// Validates one directive within its lexical environment.
  ///
  /// [declared] controls reads, [writable] controls direct bindings, [actions]
  /// contains visible named actions, [expected] is the parent's required
  /// layout protocol and [accepts] the parent data it takes on its children.
  /// Frame variables are readable but not writable.
  void _walk(
    Directive directive,
    Set<String> declared,
    Set<String> writable,
    Set<String> actions,
    LayoutProtocol? expected,
    ParentDataKind accepts,
  ) {
    switch (directive) {
      case PlainDirective node:
        // Resolve widget types before any branch can defer the failure to runtime.
        final schema = _catalog.widgets[node.type];
        if (schema == null) {
          throw InvalidTemplateException(
            node.path,
            'unknown widget type "${node.type}" — not a registered widget (typo?).',
          );
        }
        // The produced render protocol must satisfy the parent contract.
        _checkProtocol(node.path, '"${node.type}"', schema.produces, expected);
        _checkParentData(node.path, node.type, schema.parentData, accepts);
        _checkChildShape(schema, node);
        // Bound inputs write directly, so their keys must be validated before a
        // user interaction can throw outside node isolation.
        if (schema.kind == WidgetKind.bound) _checkBind(node, writable);
        if (node.type == 'shape') _checkShape(node);
        if (node.type == 'animated_text') _checkTextEffect(node);
        if (node.type == 'model_2d') _checkModel2d(node);
        if (node.type == 'layout_builder' && _intrinsicDepth > 0) {
          throw InvalidTemplateException(
            node.path,
            '"layout_builder" inside intrinsic_width/intrinsic_height — it '
            'cannot report an intrinsic size; move it out of the intrinsic '
            'widget.',
          );
        }
        if ((node.motions.isNotEmpty || node.on.isNotEmpty) &&
            _parentDataOf(node) == ParentDataOutput.opaque) {
          throw InvalidTemplateException(
            node.path,
            '"_motion"/"_on" here would wrap a parent-data widget the engine '
            'cannot see into, moving it out of its parent; put it on a node '
            'inside the parent data.',
          );
        }
        _checkMotions(node);
        // A press variable is readable by the node's own props and below.
        final pressed = node.pressedAs;
        _rejectGlobalAliases([pressed, ...node.provides], node.path);
        final ownDeclared = pressed == null ? declared : {...declared, pressed};
        final deferredRoot = node.deferredAnchorItems?.root;
        final props =
            deferredRoot != null &&
                (deferredRoot == _globalRoot ||
                    !ownDeclared.contains(deferredRoot))
            ? node.propsWithDeferredAnchorItems()
            : node.props;
        _checkGlobalExpressions([
          props,
          node.onEvent,
          for (final motion in node.motions) motion.params,
        ], node.path);
        _check(
          identical(props, node.props)
              ? node.roots
              : {
                  ...CompiledValue.rootsOf(props),
                  ...CompiledValue.rootsOf(node.onEvent),
                  for (final motion in node.motions)
                    ...CompiledValue.rootsOf(motion.params),
                },
          ownDeclared,
          node.path,
        );
        _checkCalls(CompiledValue.callsOf(props), node.path);
        _checkInteractions(node.on, actions, node.path, schema);
        // Builder-provided variables are declarations only for descendants.
        final childDeclared = node.provides.isEmpty
            ? ownDeclared
            : {...ownDeclared, ...node.provides};
        // Children follow the child protocol, the last positional one the
        // optional last-child protocol; a null protocol skips that check
        // (app widgets whose child roles the schema cannot describe).
        final childExpected = schema.childProtocol;
        // A node passing its child through hands it its own parent's place.
        final childAccepts = passThrough(node, _passesChild) == null
            ? schema.childParentData
            : accepts;
        final intrinsic = _intrinsicTypes.contains(node.type);
        if (intrinsic) _intrinsicDepth++;
        final last = node.children.length - 1;
        for (var index = 0; index <= last; index++) {
          _walk(
            node.children[index],
            childDeclared,
            writable,
            actions,
            index == last
                ? schema.lastChildProtocol ?? childExpected
                : childExpected,
            childAccepts,
          );
        }
        for (final slot in node.slots.values) {
          _walk(
            slot,
            childDeclared,
            writable,
            actions,
            childExpected,
            childAccepts,
          );
        }
        if (intrinsic) _intrinsicDepth--;
      case ConditionDirective cond:
        // Transparent directives pass the parent's protocol requirement to each
        // possible rendered branch.
        _check(cond.roots, declared, cond.path);
        for (final branch in cond.branches) {
          _checkGlobalExpressions(branch.predicate, cond.path);
          _walk(branch.body, declared, writable, actions, expected, accepts);
        }
        final fallback = cond.fallback;
        if (fallback != null) {
          _walk(fallback, declared, writable, actions, expected, accepts);
        }
        _checkBodiesAgree(cond.path, cond);
      case SwitchDirective sw:
        _check(sw.roots, declared, sw.path);
        _checkGlobalExpressions(sw.selector, sw.path);
        for (final branch in sw.cases) {
          _walk(branch.branch, declared, writable, actions, expected, accepts);
        }
        final fallback = sw.fallback;
        if (fallback != null) {
          _walk(fallback, declared, writable, actions, expected, accepts);
        }
        _checkBodiesAgree(sw.path, sw);
      case LoopDirective loop:
        // Wrap names pass through compilation, so validate them before observer
        // dispatch can encounter an unknown strategy.
        if (!loopWraps.containsKey(loop.wrap)) {
          throw InvalidTemplateException(
            loop.path,
            'unknown loop layout "${loop.wrap}" — not a registered _wrap strategy (typo?).',
          );
        }
        // The container must match its parent; repeated items always use the box
        // protocol inside the selected container, and take the parent data of
        // the widget it lays them in.
        _checkProtocol(
          loop.path,
          '_loop._wrap "${loop.wrap}"',
          loopWrapProduces(loop.wrap),
          expected,
        );
        _check(loop.roots, declared, loop.path);
        _rejectGlobalAliases([loop.as, loop.index], loop.path);
        _checkGlobalExpressions([
          loop.source,
          loop.keyExpression,
          loop.wrapParams,
        ], loop.path);
        _rejectGlobalBind(loop.wrapParams['bind'], loop.path);
        if (_globalRoot != null &&
            loop.source is Expression &&
            (loop.source! as Expression).bareBindingKey == _globalRoot) {
          throw InvalidTemplateException(
            loop.path,
            'a loop source must be a list; "$_globalRoot" is a map.',
          );
        }
        // Loop frame variables are readable only within the repeated child.
        final wrapWidget = loopWrapWidget(loop.wrap);
        _walk(
          loop.child,
          {...declared, loop.as, loop.index},
          writable,
          actions,
          LayoutProtocol.box,
          _catalog.widgets[wrapWidget]?.childParentData ?? ParentDataKind.none,
        );
      case MorphDirective morph:
        _check(morph.roots, declared, morph.path);
        _rejectGlobalAliases([morph.as, morph.velocityAs], morph.path);
        _checkGlobalExpressions([
          morph.to,
          morph.from,
          morph.trigger,
        ], morph.path);
        // A morph variable is readable by its child but is not mutable state.
        _walk(
          morph.child,
          {...declared, morph.as, ?morph.velocityAs},
          writable,
          actions,
          expected,
          accepts,
        );
      case ScopeDirective scope:
        final bones = scope.skeleton;
        if (bones != null) {
          _checkSkeletonPlacement(scope.path, scope.child, bones, expected);
          // Legacy bones are walked for their structure only; their
          // bindings stay unchecked.
          _unbound++;
          _walk(
            bones,
            declared,
            writable,
            actions,
            LayoutProtocol.box,
            accepts,
          );
          _unbound--;
        }
        // Scope state and actions extend the child's lexical environment.
        final stateKeys = scope.config.state.keys.toSet();
        _rejectGlobalAliases(stateKeys, scope.path);
        final scopeDeclared = {...declared, ...stateKeys};
        // `set` targets only the defining scope, while `bind` walks to the nearest
        // declaring scope; their writable sets therefore differ deliberately.
        _checkActions(
          scope.actions,
          scopeDeclared,
          stateKeys,
          scope.path,
          legacyWritable: identical(scope, _root)
              ? {...stateKeys, ..._rootData}
              : stateKeys,
        );
        _walk(
          scope.child,
          scopeDeclared,
          {...writable, ...stateKeys},
          {...actions, ...scope.actions.keys},
          expected, // A scope is transparent to the parent's layout protocol.
          accepts,
        );
      case SkeletonDirective skeleton:
        _checkSkeletonPlacement(
          skeleton.path,
          skeleton.child,
          skeleton.bones,
          expected,
        );
        _walk(
          skeleton.bones,
          declared,
          writable,
          actions,
          LayoutProtocol.box,
          accepts,
        );
        _walk(
          skeleton.child,
          declared,
          writable,
          actions,
          LayoutProtocol.box,
          accepts,
        );
      case MergedBonesDirective merged:
        // The merged box holds the bones as its one box child.
        if (_parentDataOf(merged.bones) != ParentDataOutput.none) {
          throw InvalidTemplateException(
            merged.path,
            '"_skeleton: merge" on a parent-data node would move it out of '
            'its parent; put it on its child.',
          );
        }
        _checkProtocol(
          merged.path,
          '"_skeleton: merge"',
          LayoutProtocol.box,
          expected,
        );
        _walk(
          merged.bones,
          declared,
          writable,
          actions,
          LayoutProtocol.box,
          ParentDataKind.none,
        );
    }
  }

  /// Verifies a skeleton slot at [path]: it holds [child] or [bones] in a
  /// box, so neither may build parent data and the slot must sit where a
  /// box can.
  void _checkSkeletonPlacement(
    String path,
    Directive child,
    Directive bones,
    LayoutProtocol? expected,
  ) {
    if (_parentDataOf(child) != ParentDataOutput.none ||
        _parentDataOf(bones) != ParentDataOutput.none) {
      throw InvalidTemplateException(
        path,
        '"_skeleton" on or with a parent-data node would move it out of its '
        'parent; put "_skeleton" on its child.',
      );
    }
    _checkProtocol(path, '"_skeleton"', LayoutProtocol.box, expected);
  }

  /// The parent data [directive] builds, by the registered declarations.
  ParentDataOutput _parentDataOf(Directive directive) => parentDataOf(
    directive,
    (type) => _catalog.widgets[type]?.parentDataOutput ?? ParentDataOutput.none,
    _passesChild,
  );

  /// Whether the widget type passes its single child through, by the
  /// registered declaration.
  PassesChild? _passesChild(String type) => _catalog.widgets[type]?.passesChild;

  /// Verifies that the parent data [carried] by a `type` node at [path] is
  /// one its parent [accepts]: Flutter asserts on a mismatch while mounting
  /// and misplaces the child in release. An app parent that declares
  /// nothing takes none.
  void _checkParentData(
    String path,
    String type,
    ParentDataKind carried,
    ParentDataKind accepts,
  ) {
    if (carried == ParentDataKind.none || carried == accepts) return;
    final place = switch (carried) {
      ParentDataKind.flex => 'row/column/flex',
      ParentDataKind.stack => 'stack',
      ParentDataKind.none => '',
    };
    throw InvalidTemplateException(
      path,
      'parent data mismatch: "$type" carries ${carried.name} parent data but '
      'its parent takes ${accepts == ParentDataKind.none ? 'none' : '${accepts.name} parent data'} '
      '— put it directly in a $place (a misplaced parent-data widget '
      'crashes at mount time), or, if its parent is an app widget that lays '
      'it in one, declare childParentData: ParentDataKind.${carried.name} on '
      'that widget spec.',
    );
  }

  /// Verifies that every body of [directive] (a cond or switch) builds one
  /// layout protocol: the place it sits in takes only one, even under a
  /// parent that accepts both.
  void _checkBodiesAgree(String path, Directive directive) {
    final produced = producesOf(
      directive,
      (type) => _catalog.widgets[type]?.produces ?? LayoutProtocol.box,
    );
    if (produced != null) return;
    throw InvalidTemplateException(
      path,
      'layout protocol mismatch: the branches build both box and sliver '
      'children, but one place takes only one (a box↔sliver misplacement '
      'crashes at render time).',
    );
  }

  /// Verifies that [produced] satisfies the parent's [expected] layout protocol.
  ///
  /// A `null` expectation permits mixed protocols. Mismatches throw before
  /// Flutter can raise a render assertion outside node isolation. [what]
  /// identifies the producer in diagnostics.
  void _checkProtocol(
    String path,
    String what,
    LayoutProtocol produced,
    LayoutProtocol? expected,
  ) {
    if (expected == null || produced == expected) return;
    final need = expected == LayoutProtocol.sliver ? 'sliver' : 'box';
    final got = produced == LayoutProtocol.sliver ? 'sliver' : 'box';
    throw InvalidTemplateException(
      path,
      'layout protocol mismatch: $what produces $got but its parent requires a $need child '
      '($need is valid only ${need == 'sliver' ? 'inside a sliver viewport (custom_scroll_view, etc.)' : 'inside a box parent'} '
      '— a box↔sliver misplacement crashes at render time).',
    );
  }

  void _rejectGlobalAliases(Iterable<String?> aliases, String path) {
    final root = _globalRoot;
    if (root != null && aliases.contains(root)) {
      throw InvalidTemplateException(
        path,
        'cannot shadow global state root "$root".',
      );
    }
  }

  void _checkGlobalExpressions(Object? values, String path) {
    if (_globalRoot == null) return;
    for (final expression in CompiledValue.expressionsIn(values)) {
      _rejectGlobalAliases(expression.comprehensionAliases, path);
    }
  }

  void _rejectGlobalBind(Object? bind, String path) {
    final root = _globalRoot;
    if (root != null &&
        bind is String &&
        (bind == root || bind.startsWith('$root.'))) {
      throw InvalidTemplateException(
        path,
        'bind cannot target global state "$bind".',
      );
    }
  }

  /// Verifies that a bound input targets a writable declared state key.
  ///
  /// Input callbacks write directly and execute outside node error isolation, so
  /// invalid literal keys must fail at mount time. Nonliteral bind values cannot
  /// be checked statically and are skipped.
  void _checkBind(PlainDirective node, Set<String> writable) {
    final bind = node.props['bind'];
    _rejectGlobalBind(bind, node.path);
    if (bind is! String || bind.isEmpty || _unbound > 0) return;
    if (!writable.contains(bind)) {
      throw InvalidTemplateException(
        node.path,
        'bind writes to undeclared state key "$bind" — not found in the enclosing _scope._state (or rootData) '
        '(an input writes that key directly, so an undeclared key crashes on the first input; typo?).',
      );
    }
  }

  /// Verifies that a node's child shape matches its [WidgetSchema].
  ///
  /// The building layer reads only the child form supported by the specification;
  /// rejecting mismatches prevents unsupported children from being discarded.
  void _checkChildShape(WidgetSchema schema, PlainDirective node) {
    final hasChildren = node.children.isNotEmpty;
    final hasSlots = node.slots.isNotEmpty;
    // Exhaustiveness requires every new widget specification to define its child
    // shape here as well as in assembly.
    switch (schema.kind) {
      // Positional specifications do not consume named slots.
      case WidgetKind.eager:
      case WidgetKind.builder:
      case WidgetKind.action:
        if (hasSlots) {
          throw InvalidTemplateException(
            node.path,
            'widget "${node.type}" was given `_slots` but is not a slot widget — the building layer never reads them, so they are silently dropped.',
          );
        }
      // Slot specifications do not consume positional children.
      case WidgetKind.slot:
        if (hasChildren) {
          throw InvalidTemplateException(
            node.path,
            'widget "${node.type}" was given positional children (`_child`/`_children`) — a slot widget reads only `_slots`, so they are silently dropped.',
          );
        }
      // Self-binding inputs do not consume either child form.
      case WidgetKind.bound:
        if (hasChildren || hasSlots) {
          throw InvalidTemplateException(
            node.path,
            'widget "${node.type}" was given children/`_slots` but an input widget takes no children — they are silently dropped.',
          );
        }
    }
  }

  /// Verifies that `_on` events and their named actions are valid at this node.
  ///
  /// Resolving references before mount prevents misspelled actions from failing
  /// only when the user triggers an interaction.
  void _checkInteractions(
    Map<String, String> on,
    Set<String> actions,
    String path,
    WidgetSchema schema,
  ) {
    for (final entry in on.entries) {
      final event = entry.key;
      final name = entry.value;
      if (InteractionEvents.input.contains(event) &&
          schema.kind != WidgetKind.bound) {
        throw InvalidTemplateException(
          path,
          '"_on.$event" works only on input widgets (text_field/checkbox/…) — this widget does not support it.',
        );
      }
      if (_unbound == 0 && !actions.contains(name)) {
        throw InvalidTemplateException(
          path,
          'interaction references unknown action "$name" '
          '(not defined in the _action of the enclosing scope).',
        );
      }
    }
  }

  /// Validates action parameter reads and writes within their runtime environments.
  ///
  /// Driver semantics are opaque, but compiled binding roots remain checkable.
  /// The built-in `set` command may write only the defining scope's state. Handler
  /// shadows mirror runtime exactly: `_then` adds `$data`, `_error` adds
  /// `$error`, and `_always` adds neither; all are read-only.
  void _checkActions(
    Map<String, Action> actions,
    Set<String> declared,
    Set<String> writable,
    String path, {
    required Set<String> legacyWritable,
  }) {
    for (final action in actions.values) {
      _checkFlow(
        action.steps,
        {...declared, 'event'},
        writable,
        legacyWritable,
        path,
      );
    }
  }

  void _checkFlow(
    Flow flow,
    Set<String> declared,
    Set<String> writable,
    Set<String> legacyWritable,
    String path,
  ) {
    for (final batch in flow) {
      for (final command in batch) {
        _checkCommand(command, declared, writable, legacyWritable, path);
      }
    }
  }

  void _checkLegacyDismiss(Flow flow, Set<String> writable, String path) {
    for (final batch in flow) {
      for (final command in batch) {
        if (command.type == 'set') {
          for (final key in command.params.keys) {
            if (key.contains('.') && !writable.contains(key)) {
              throw InvalidTemplateException(
                path,
                'set target "$key" needs a state feature in "_requires" or a writable flat key.',
              );
            }
          }
        }
        for (final nested in [
          command.then,
          ...?command.onError?.values,
          command.dismiss,
          command.always,
        ].whereType<Flow>()) {
          _checkLegacyDismiss(nested, writable, path);
        }
      }
    }
  }

  /// Rejects typos in a literal `shape`: an unknown key in a `shapes` item,
  /// `shadow` or `backdrop`, and an unknown literal `op`.
  ///
  /// Bound values are not checked here; a bad bound value degrades at
  /// runtime.
  void _checkShape(PlainDirective node) {
    void checkKeys(Object? raw, Set<String> known, String what) {
      if (raw is! Map) return;
      for (final key in raw.keys) {
        if (!known.contains(key)) {
          throw InvalidTemplateException(
            node.path,
            'unknown $what key "$key" (supported: ${known.join(", ")}; typo?).',
          );
        }
      }
    }

    final shapes = node.props['shapes'];
    if (shapes is List) {
      for (final item in shapes) {
        checkKeys(item, BuiltinLanguage.shapeItemKeys, 'shape item');
        final op = item is Map ? item['op'] : null;
        final literal = op != null && op is! Expression && op is! Interpolation;
        if (literal && !BuiltinLanguage.shapeOps.contains(op)) {
          throw InvalidTemplateException(
            node.path,
            'unknown shape op "$op" '
            '(supported: ${BuiltinLanguage.shapeOps.join(", ")}; typo?).',
          );
        }
      }
    }
    checkKeys(node.props['shadow'], BuiltinLanguage.shapeShadowKeys, 'shadow');
    checkKeys(
      node.props['backdrop'],
      BuiltinLanguage.shapeBackdropKeys,
      'backdrop',
    );
  }

  /// Rejects a literal `animated_text` `effect` without a `type` or with a
  /// literal type outside [BuiltinLanguage.textEffects].
  ///
  /// A bound `effect` or `type` is not checked here; an unknown bound type
  /// shows the text without an effect at runtime.
  void _checkTextEffect(PlainDirective node) {
    final effect = node.props['effect'];
    if (effect is! Map) return;
    if (!effect.containsKey('type')) {
      throw InvalidTemplateException(
        node.path,
        '"effect" needs a "type" '
        '(supported: ${BuiltinLanguage.textEffects.join(", ")}).',
      );
    }
    final type = effect['type'];
    if (type is Expression || type is Interpolation) return;
    if (!BuiltinLanguage.textEffects.contains(type)) {
      throw InvalidTemplateException(
        node.path,
        'unknown animated_text effect "$type" '
        '(supported: ${BuiltinLanguage.textEffects.join(", ")}; typo?).',
      );
    }
  }

  /// Rejects a `model_2d` node that defines its sprite inline, with or
  /// without `src`: the definition lives only in the external JSON.
  void _checkModel2d(PlainDirective node) {
    for (final key in BuiltinLanguage.model2dInlineKeys) {
      if (node.props.containsKey(key)) {
        throw InvalidTemplateException(
          node.path,
          '"model_2d" defines "$key" inline; put the sprite definition in '
          'the JSON its "src" names.',
        );
      }
    }
  }

  /// Rejects `_motion` names absent from the catalog (when it enumerates them).
  void _checkMotions(PlainDirective node) {
    final known = _catalog.motions;
    if (known == null) return;
    for (final motion in node.motions) {
      if (!known.contains(motion.type)) {
        throw InvalidTemplateException(
          node.path,
          'unknown motion "${motion.type}" — not a registered motion or preset (typo?).',
        );
      }
    }
  }

  /// Rejects expression function calls absent from the catalog (when it
  /// enumerates them).
  void _checkCalls(Set<String> calls, String path) {
    final known = _catalog.functions;
    if (known == null) return;
    for (final name in calls) {
      if (!known.contains(name)) {
        throw InvalidTemplateException(
          path,
          'unknown function "$name(...)" — not a registered expression function (typo?).',
        );
      }
    }
  }

  void _checkCommand(
    Command command,
    Set<String> declared,
    Set<String> writable,
    Set<String> legacyWritable,
    String path,
  ) {
    // Resolve driver types before interaction can defer the failure to runtime.
    if (!_catalog.commands.contains(command.type)) {
      throw InvalidTemplateException(
        path,
        'unknown driver type "${command.type}" — not a registered driver (typo?).',
      );
    }
    _checkGlobalExpressions([command.params, command.when], path);
    _check(CompiledValue.rootsOf(command.params), declared, path);
    _checkCalls(CompiledValue.callsOf(command.params), path);
    final when = command.when;
    if (when != null) {
      _check(when.roots, declared, path);
      _checkCalls(when.calls, path);
    }
    if (command.type == 'set' && _unbound == 0) {
      _checkSetTargets(command.params, writable, path);
    }
    if (command.type == 'wait' && command.params.containsKey('until')) {
      if (command.params.containsKey('duration')) {
        throw InvalidTemplateException(
          path,
          '"wait.duration" and "until" are exclusive.',
        );
      }
      if (command.params['until'] is! Expression) {
        throw InvalidTemplateException(
          path,
          '"wait.until" must be an expression.',
        );
      }
      if (!command.params.containsKey('timeout')) {
        throw InvalidTemplateException(
          path,
          '"wait.until" requires "timeout".',
        );
      }
    }
    // Handler declarations intentionally mirror their runtime shadows.
    final then = command.then;
    if (then != null) {
      _checkFlow(then, {...declared, 'data'}, writable, legacyWritable, path);
    }
    final onError = command.onError;
    if (onError != null) {
      for (final flow in onError.values) {
        _checkFlow(
          flow,
          {...declared, 'error'},
          writable,
          legacyWritable,
          path,
        );
      }
    }
    final dismiss = command.dismiss;
    if (dismiss != null) {
      if (_statePaths || _globalRoot != null) {
        _checkFlow(dismiss, declared, writable, legacyWritable, path);
      } else {
        _checkLegacyDismiss(dismiss, legacyWritable, path);
      }
    }
    final always = command.always;
    if (always != null) {
      _checkFlow(always, declared, writable, legacyWritable, path);
    }
  }

  void _checkSetTargets(
    Map<String, Object?> writes,
    Set<String> writable,
    String path,
  ) {
    for (final key in writes.keys) {
      final dot = key.indexOf('.');
      final root = dot < 0 ? key : key.substring(0, dot);
      final global = root == _globalRoot;
      if (global && dot < 0) {
        throw InvalidTemplateException(
          path,
          'set cannot replace global root "$key".',
        );
      }
      if (global && !_statePaths && key.indexOf('.', dot + 1) >= 0) {
        throw InvalidTemplateException(
          path,
          'set path "$key" needs "${BuiltinLanguage.statePathFeature}" in "_requires".',
        );
      }
      final parsed = dot >= 0 && (_statePaths || global);
      if (parsed) {
        if (!BuiltinLanguage.statePath.hasMatch(key)) {
          throw InvalidTemplateException(path, 'invalid set path "$key".');
        }
        for (var i = dot; i >= 0; i = key.indexOf('.', i + 1)) {
          final parent = key.substring(0, i);
          if (writes.containsKey(parent)) {
            throw InvalidTemplateException(
              path,
              'set target "$key" overlaps "$parent".',
            );
          }
        }
      }
      if (!global && !writable.contains(parsed ? root : key)) {
        throw InvalidTemplateException(
          path,
          'set writes to undeclared state key "$key" — not found in the _state of this scope '
          '(writes, unlike reads, do not walk the scope chain; to target an ancestor key, define the action in that scope).',
        );
      }
    }
  }

  /// Throws for any root in [refs] that is absent from [declared].
  void _check(Set<String> refs, Set<String> declared, String path) {
    if (_unbound > 0) return;
    for (final root in refs) {
      if (!declared.contains(root)) {
        final hint = root == _catalog.globalStateRoot
            ? ' To access shared state, declare "${BuiltinLanguage.globalStateFeature}" in "_requires".'
            : '';
        throw InvalidTemplateException(
          path,
          'undeclared binding root "\$$root" — not declared '
          '(absent from rootData, _scope._state, and loop frames).$hint',
        );
      }
    }
  }
}
