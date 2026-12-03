import 'package:flutter/material.dart' hide Action;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compiler/template_compiler.dart';
import 'package:sdui_engine/src/compile/template_parser.dart';
import 'package:sdui_engine/src/ir/model/action/command.dart';
import 'package:sdui_engine/src/ir/model/directive/_base.dart';
import 'package:sdui_engine/src/ir/model/presence_config.dart';
import 'package:sdui_engine/src/ir/model/scope_config.dart';
import 'package:sdui_engine/src/presentation/presence_style.dart';
import 'package:sdui_engine/src/presentation/presentation.dart';
import 'package:sdui_engine/src/runtime/engine_presentation.dart';
import 'package:sdui_engine/src/runtime/interpreter/building/node_builder.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';
import 'package:sdui_engine/src/runtime/widget/factory.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/skeleton_scope.dart';

/// Presence transitions of structural directives: the space axis (a slot
/// grows into and collapses out of its place) and the visual axis (`_motion`
/// entries with `on: exit|both` played backwards while content leaves).

Widget _content(Map<String, Object?> template) => NodeBuilder.build(
  TemplateCompiler.buildDirectiveTree(TemplateParser.buildUiTree(template)),
);

Widget _host(
  Map<String, Object?> state,
  Widget child, {
  bool reduceMotion = false,
  Map<String, Object?> actions = const {},
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: EngineMetrics(
      scale: 1.0,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 400,
          child: Scope(
            config: ScopeConfig(state: state),
            actions: actions.isEmpty ? const {} : _actions(actions),
            child: child,
          ),
        ),
      ),
    ),
  ),
);

/// Compiles [raw] `_action` entries through the template compiler.
Map<String, Action> _actions(Map<String, Object?> raw) {
  final scope = TemplateCompiler.buildDirectiveTree(
    TemplateParser.buildUiTree({
      '_type': 'sizedbox',
      '_scope': {'_action': raw},
    }),
  );
  return (scope as ScopeDirective).actions;
}

ScopeState _scope(WidgetTester tester) =>
    tester.state<ScopeState>(find.byType(Scope).first);

Map<String, Object?> _box(String label, {double height = 20}) => {
  '_type': 'sizedbox',
  'width': 100,
  'height': height,
  '_child': {'_type': 'text', 'value': label},
};

List<Map<String, Object?>> _items(List<String> ids) => [
  for (final id in ids) {'id': id},
];

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text)).dy;

double _opacityAbove(WidgetTester tester, String text) => tester
    .widget<Opacity>(
      find.ancestor(of: find.text(text), matching: find.byWidgetPredicate((w) => w is Opacity)).first,
    )
    .opacity;

/// A column with an `_if` box of height 50 labelled `top` over a box
/// labelled `below`, so `below`'s offset is the slot's height. Presence is
/// opted in unless [presence] says otherwise; `null` leaves `_presence` out.
Map<String, Object?> _toggled({
  Object? motion,
  Object? presence = true,
  String label = 'top',
}) => {
  '_type': 'column',
  '_children': [
    {
      ..._box(label, height: 50),
      '_if': r'${show}',
      '_motion': ?motion,
      '_presence': ?presence,
    },
    _box('below'),
  ],
};

/// No ticker is running (a running controller registers a transient
/// frame callback).
/// Every label in the current semantics tree.
List<String> _labels(WidgetTester tester) {
  final labels = <String>[];
  bool visit(SemanticsNode node) {
    labels.add(node.label);
    node.visitChildren(visit);
    return true;
  }

  final owner = tester.binding.renderViews.first.owner!;
  final root = owner.semanticsOwner!.rootSemanticsNode;
  if (root != null) visit(root);
  return labels;
}

bool _idle(WidgetTester tester) => tester.binding.transientCallbackCount == 0;

void main() {
  tearDown(EnginePresentation.reset);

  group('presence', () {
    testWidgets('the first build animates nothing and starts no ticker', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host({
          'show': true,
          'items': _items(['a', 'b']),
        }, _content(_toggled())),
      );

      expect(_top(tester, 'below'), 50);
      expect(_idle(tester), isTrue);
    });

    testWidgets('a settled slot schedules no frames', (tester) async {
      await tester.pumpWidget(
        _host({
          'show': true,
          'items': _items(['a', 'b']),
        }, _content(_toggled(motion: {'type': 'fade', 'on': 'exit'}))),
      );
      _scope(tester).set('show', false);
      await tester.pumpAndSettle();
      _scope(tester).set('show', true);
      await tester.pumpAndSettle();

      await tester.pump(const Duration(seconds: 1));
      expect(_idle(tester), isTrue);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('a cond that turns true grows its slot over 300 ms', (
      tester,
    ) async {
      await tester.pumpWidget(_host({'show': false}, _content(_toggled())));
      expect(_top(tester, 'below'), 0);

      _scope(tester).set('show', true);
      await tester.pump();
      expect(find.text('top'), findsOneWidget);
      expect(_top(tester, 'below'), 0);

      await tester.pump(const Duration(milliseconds: 150));
      // emphasized_decelerate is most of the way there half way through.
      expect(_top(tester, 'below'), inExclusiveRange(35, 50));

      await tester.pump(const Duration(milliseconds: 150));
      expect(_top(tester, 'below'), 50);
      await tester.pumpAndSettle();
      expect(_idle(tester), isTrue);
    });

    testWidgets(
      'a cond that turns false plays its exit motion backwards and collapses',
      (tester) async {
        await tester.pumpWidget(
          _host({
            'show': true,
          }, _content(_toggled(motion: {'type': 'fade', 'on': 'exit'}))),
        );
        expect(_opacityAbove(tester, 'top'), 1);

        _scope(tester).set('show', false);
        await tester.pump();
        expect(find.text('top'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 125));
        expect(_top(tester, 'below'), inExclusiveRange(0, 50));
        expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));

        await tester.pump(const Duration(milliseconds: 125));
        expect(_top(tester, 'below'), 0);
        // The fade (300 ms) outlasts the collapse (250 ms).
        expect(find.text('top'), findsOneWidget);

        await tester.pumpAndSettle();
        expect(find.text('top'), findsNothing);
        expect(_idle(tester), isTrue);
      },
    );

    testWidgets('a paced exit motion reaches its end before the slot leaves', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content(
            _toggled(
              motion: {
                'type': 'fade',
                'on': 'exit',
                'duration': 250,
                'curve': 'linear',
                'fps': 10,
              },
            ),
          ),
        ),
      );
      _scope(tester).set('show', false);
      await tester.pump();
      var last = _opacityAbove(tester, 'top');
      for (var ms = 0; ms < 600; ms++) {
        await tester.pump(const Duration(milliseconds: 1));
        if (find.text('top').evaluate().isEmpty) break;
        last = _opacityAbove(tester, 'top');
      }
      expect(find.text('top'), findsNothing);
      // The last frame the leaving content showed is the end of its exit.
      expect(last, lessThan(0.05));
    });

    testWidgets('leaving content keeps the values it showed last', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {
            'banner': {'title': 'Hello'},
          },
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'text',
                'value': r'${banner.title}',
                '_if': r'${banner != null}',
                '_presence': true,
              },
            ],
          }),
        ),
      );

      _scope(tester).set('banner', null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Hello'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Hello'), findsNothing);
    });

    testWidgets('coming back while exiting reverses on the same element', (
      tester,
    ) async {
      await tester.pumpWidget(_host({'show': true}, _content(_toggled())));
      final top = tester.element(find.text('top'));

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final collapsed = _top(tester, 'below');
      expect(collapsed, inExclusiveRange(0, 50));

      _scope(tester).set('show', true);
      await tester.pump();
      expect(_top(tester, 'below'), closeTo(collapsed, 0.01));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_top(tester, 'below'), greaterThan(collapsed));

      await tester.pumpAndSettle();
      expect(tester.element(find.text('top')), same(top));
      expect(_top(tester, 'below'), 50);
    });

    testWidgets('an if/else swap shows both while the size goes A to B', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'cond',
                '_presence': true,
                '_children': [
                  {..._box('A', height: 50), '_if': r'${show}'},
                  {..._box('B'), '_else': true},
                ],
              },
              _box('below'),
            ],
          }),
        ),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 150));
      expect(_top(tester, 'below'), inExclusiveRange(20, 50));

      await tester.pumpAndSettle();
      expect(find.text('A'), findsNothing);
      expect(find.text('B'), findsOneWidget);
      expect(_top(tester, 'below'), 20);
    });

    testWidgets('an if/else swap into a branch holding a reveal stays '
        'within A and B', (tester) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'cond',
                '_presence': true,
                '_children': [
                  {..._box('A', height: 50), '_if': r'${show}'},
                  {
                    '_type': 'column',
                    '_else': true,
                    '_children': [
                      {
                        ..._box('B'),
                        '_motion': {'type': 'reveal_right', 'duration': 800},
                      },
                    ],
                  },
                ],
              },
              _box('below'),
            ],
          }),
        ),
      );

      _scope(tester).set('show', false);
      final tops = <double>[];
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        tops.add(_top(tester, 'below'));
      }
      expect(tops.where((top) => top > 50 + 0.01), isEmpty, reason: '$tops');

      await tester.pumpAndSettle();
      expect(_top(tester, 'below'), 20);
    });

    testWidgets('a switch case change swaps the same way', (tester) async {
      await tester.pumpWidget(
        _host(
          {'tab': 'a'},
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'switch',
                '_value': r'${tab}',
                '_presence': true,
                '_children': [
                  {..._box('A', height: 50), '_case': 'a'},
                  {..._box('B'), '_case': 'b'},
                ],
              },
              _box('below'),
            ],
          }),
        ),
      );

      _scope(tester).set('tab', 'b');
      await tester.pump();
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 150));
      expect(_top(tester, 'below'), inExclusiveRange(20, 50));

      await tester.pumpAndSettle();
      expect(find.text('A'), findsNothing);
      expect(_top(tester, 'below'), 20);
    });

    testWidgets('an eager column loop collapses removed and grows new items', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {
            'items': _items(['a', 'b', 'c']),
          },
          _content({
            ..._box(r'${it.id}'),
            '_loop': {'_in': r'${items}', '_as': 'it', '_key': r'${it.id}'},
            '_presence': true,
          }),
        ),
      );

      _scope(tester).set('items', _items(['a', 'c']));
      await tester.pump();
      expect(find.text('b'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 125));
      expect(_top(tester, 'c'), inExclusiveRange(20, 40));
      await tester.pumpAndSettle();
      expect(find.text('b'), findsNothing);
      expect(_top(tester, 'c'), 20);

      _scope(tester).set('items', _items(['a', 'd', 'c']));
      await tester.pump();
      expect(_top(tester, 'd'), 20);
      expect(_top(tester, 'c'), 20);
      await tester.pump(const Duration(milliseconds: 150));
      expect(_top(tester, 'c'), inExclusiveRange(20, 40));
      await tester.pumpAndSettle();
      expect(_top(tester, 'c'), 40);
      expect(_idle(tester), isTrue);
    });

    testWidgets('an eager row loop collapses a removed item along its width', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {
            'items': _items(['a', 'b', 'c']),
          },
          _content({
            ..._box(r'${it.id}'),
            '_loop': {
              '_in': r'${items}',
              '_as': 'it',
              '_key': r'${it.id}',
              '_wrap': 'row',
            },
            '_presence': true,
          }),
        ),
      );

      _scope(tester).set('items', _items(['a', 'c']));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 125));
      expect(tester.getTopLeft(find.text('c')).dx, inExclusiveRange(100, 200));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('c')).dx, 100);
    });

    testWidgets('an expanded body keeps parent data and plays its exit', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content({
            '_type': 'row',
            '_children': [
              {'_type': 'sizedbox', 'width': 100, 'height': 20},
              {
                '_type': 'expanded',
                '_if': r'${show}',
                '_presence': true,
                '_motion': {'type': 'fade', 'on': 'exit'},
                '_child': {
                  '_type': 'sizedbox',
                  'height': 20,
                  '_child': {'_type': 'text', 'value': 'fill'},
                },
              },
            ],
          }),
        ),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
      expect(find.byType(Expanded), findsOneWidget);
      expect(tester.getTopLeft(find.text('fill')).dx, 100);
      expect(_opacityAbove(tester, 'fill'), inExclusiveRange(0, 1));

      await tester.pumpAndSettle();
      expect(find.text('fill'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    group('an app-registered widget', () {
      setUp(() {
        WidgetFactory.register(
          'app_fill',
          EagerSpec(
            (context, props, children) => Expanded(
              child: SizedBox(height: 20, child: Text('${props['label']}')),
            ),
          ),
        );
        WidgetFactory.register(
          'app_box',
          EagerSpec(
            (context, props, children) => SizedBox(
              width: 100,
              height: 50,
              child: Text('${props['label']}'),
            ),
          ),
        );
      });
      tearDown(WidgetFactory.reset);

      Map<String, Object?> fillRow(Map<String, Object?> fill) => {
        '_type': 'row',
        '_children': [
          {'_type': 'sizedbox', 'width': 100, 'height': 20},
          fill,
        ],
      };

      testWidgets('returning expanded under _if keeps its parent data', (
        tester,
      ) async {
        await tester.pumpWidget(
          _host(
            {'show': true},
            _content(
              fillRow({
                '_type': 'app_fill',
                'label': 'fill',
                '_if': r'${show}',
                '_presence': true,
              }),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(tester.getTopLeft(find.text('fill')).dx, 100);
        expect(tester.getSize(find.byType(Expanded)).width, 200);
      });

      testWidgets('returning expanded under _if can turn on', (tester) async {
        await tester.pumpWidget(
          _host(
            {'show': false},
            _content(
              fillRow({
                '_type': 'app_fill',
                'label': 'fill',
                '_if': r'${show}',
                '_presence': true,
              }),
            ),
          ),
        );

        _scope(tester).set('show', true);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getTopLeft(find.text('fill')).dx, 100);
        expect(tester.getSize(find.byType(Expanded)).width, 200);
      });

      testWidgets('returning expanded as an eager row loop body', (
        tester,
      ) async {
        await tester.pumpWidget(
          _host(
            {
              'items': _items(['a', 'b']),
            },
            _content({
              '_type': 'app_fill',
              'label': r'${it.id}',
              '_loop': {
                '_in': r'${items}',
                '_as': 'it',
                '_key': r'${it.id}',
                '_wrap': 'row',
              },
              '_presence': true,
            }),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(tester.getTopLeft(find.text('a')).dx, 0);
        expect(tester.getTopLeft(find.text('b')).dx, 150);

        _scope(tester).set('items', _items(['b']));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getTopLeft(find.text('b')).dx, 0);
      });

      testWidgets(
        'a box under _if takes no space animation but plays its exit',
        (tester) async {
          await tester.pumpWidget(
            _host(
              {'show': true},
              _content({
                '_type': 'column',
                '_children': [
                  {
                    '_type': 'app_box',
                    'label': 'top',
                    '_if': r'${show}',
                    '_presence': true,
                    '_motion': {'type': 'fade', 'on': 'exit'},
                  },
                  _box('below'),
                ],
              }),
            ),
          );
          expect(_top(tester, 'below'), 50);

          _scope(tester).set('show', false);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(find.text('top'), findsOneWidget);
          expect(_top(tester, 'below'), 50);
          expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));

          await tester.pumpAndSettle();
          expect(find.text('top'), findsNothing);
          expect(_top(tester, 'below'), 0);

          _scope(tester).set('show', true);
          await tester.pump();
          expect(_top(tester, 'below'), 50);
          await tester.pumpAndSettle();
        },
      );
    });

    testWidgets('popping the route mid-exit disposes without errors', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const SizedBox()),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => _host({
            'show': true,
          }, _content(_toggled(motion: {'type': 'fade', 'on': 'exit'}))),
        ),
      );
      await tester.pumpAndSettle();

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      navigator.currentState!.pop();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('top'), findsNothing);
    });

    testWidgets('removing the parent of an exiting cond disposes it at once', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'outer': true, 'inner': true},
          _content({
            '_type': 'column',
            '_if': r'${outer}',
            '_presence': false,
            '_children': [
              {
                ..._box('inner', height: 50),
                '_if': r'${inner}',
                '_presence': true,
                '_motion': {'type': 'fade', 'on': 'exit'},
              },
            ],
          }),
        ),
      );

      _scope(tester).set('inner', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('inner'), findsOneWidget);

      _scope(tester).set('outer', false);
      await tester.pump();

      expect(find.text('inner'), findsNothing);
      expect(tester.takeException(), isNull);
      expect(_idle(tester), isTrue);
    });

    testWidgets('reduced motion enters and exits at once', (tester) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content(_toggled(motion: {'type': 'fade', 'on': 'exit'})),
          reduceMotion: true,
        ),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      expect(find.text('top'), findsNothing);
      expect(_top(tester, 'below'), 0);

      _scope(tester).set('show', true);
      await tester.pump();
      expect(_top(tester, 'below'), 50);
      expect(_idle(tester), isTrue);
    });

    testWidgets('_presence: false keeps the change instant', (tester) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content(
            _toggled(motion: {'type': 'fade', 'on': 'exit'}, presence: false),
          ),
        ),
      );

      _scope(tester).set('show', false);
      await tester.pump();

      expect(find.text('top'), findsNothing);
      expect(_top(tester, 'below'), 0);
      expect(_idle(tester), isTrue);
    });

    testWidgets('without _presence an _if appears and leaves at once', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': false},
          _content(
            _toggled(motion: {'type': 'fade', 'on': 'exit'}, presence: null),
          ),
        ),
      );

      _scope(tester).set('show', true);
      await tester.pump();
      expect(find.text('top'), findsOneWidget);
      expect(_top(tester, 'below'), 50);
      expect(_idle(tester), isTrue);

      _scope(tester).set('show', false);
      await tester.pump();
      expect(find.text('top'), findsNothing);
      expect(_top(tester, 'below'), 0);
      expect(_idle(tester), isTrue);
    });

    testWidgets('space: false plays the exit without animating the size', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content(
            _toggled(
              motion: {'type': 'fade', 'on': 'exit'},
              presence: {'space': false},
            ),
          ),
        ),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(_top(tester, 'below'), 0);
      expect(find.text('top'), findsOneWidget);
      expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.text('top'), findsNothing);
    });

    testWidgets('sequential order fades out first, then collapses', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': true},
          _content(
            _toggled(
              motion: {'type': 'fade', 'on': 'both'},
              presence: {'order': 'sequential'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(_top(tester, 'below'), 50);
      expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));

      await tester.pump(const Duration(milliseconds: 275));
      expect(_top(tester, 'below'), inExclusiveRange(0, 50));
      await tester.pumpAndSettle();
      expect(find.text('top'), findsNothing);

      // Back in: the slot expands (300 ms), then the entrance fade starts.
      _scope(tester).set('show', true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(_top(tester, 'below'), inExclusiveRange(0, 50));
      expect(_opacityAbove(tester, 'top'), 0);
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 140));
      expect(_top(tester, 'below'), 50);
      expect(_opacityAbove(tester, 'top'), greaterThan(0));
      await tester.pumpAndSettle();
    });

    testWidgets('a reveal entrance owns the space instead of the slot', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host({'show': false}, _content(_toggled(motion: 'reveal_down'))),
      );

      _scope(tester).set('show', true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final reveal = find
          .ancestor(
            of: find.text('top'),
            matching: find.byWidgetPredicate(
              (w) => w is Align && w.heightFactor != null,
            ),
          )
          .first;
      final revealed = tester.getSize(reveal).height;
      expect(revealed, inExclusiveRange(0, 50));
      expect(_top(tester, 'below'), closeTo(revealed, 0.01));
      await tester.pumpAndSettle();
      expect(_top(tester, 'below'), 50);
    });

    testWidgets('a slot binding can be watched again after its last watcher '
        'left', (tester) async {
      // The `_scope` caches its subscription to `label`, which passes through
      // the slot's view — the second mount must be able to subscribe again.
      await tester.pumpWidget(
        _host(
          {'show': true, 'inner': true, 'label': 'a'},
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'column',
                '_if': r'${show}',
                '_presence': true,
                '_scope': {
                  '_state': {'local': 0},
                },
                '_children': [
                  {
                    '_type': 'text',
                    'value': r'${label}',
                    '_if': r'${inner}',
                    '_presence': false,
                  },
                ],
              },
            ],
          }),
        ),
      );
      expect(find.text('a'), findsOneWidget);

      _scope(tester).set('inner', false);
      await tester.pump();
      expect(find.text('a'), findsNothing);

      _scope(tester).set('inner', true);
      await tester.pump();
      expect(tester.takeException(), isNull);
      _scope(tester).set('label', 'b');
      await tester.pump();
      expect(find.text('b'), findsOneWidget);
    });

    testWidgets(
      'leaving content takes no input, semantics or action host and pauses '
      'its lifecycle',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          _host(
            {'show': true, 'taps': 0},
            _content({
              '_type': 'column',
              '_children': [
                {
                  '_type': 'sizedbox',
                  'width': 100,
                  'height': 50,
                  '_if': r'${show}',
                  '_presence': true,
                  '_on': {'tap': 'bump'},
                  '_scope': {
                    '_state': {'ticks': 0},
                    '_action': {
                      'tick': {'_type': 'set', 'ticks': r'${ticks + 1}'},
                    },
                    '_lifecycle': [
                      {'on': 'interval', 'action': 'tick', 'every': 50},
                    ],
                  },
                  '_child': {'_type': 'text', 'value': r'ticks ${ticks}'},
                },
                {'_type': 'text', 'value': r'taps ${taps}'},
              ],
            }),
            actions: {
              'bump': {'_type': 'set', 'taps': r'${taps + 1}'},
            },
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        final ticking = find.textContaining('ticks ');
        final before = tester.widget<Text>(ticking).data;
        expect(before, isNot('ticks 0'));
        expect(Scope.actionHost(tester.element(ticking)), isNotNull);

        _scope(tester).set('show', false);
        await tester.pump();
        expect(Scope.actionHost(tester.element(ticking)), isNull);
        expect(_labels(tester).where((l) => l.contains('ticks')), isEmpty);
        final frozen = tester.widget<Text>(ticking).data;

        await tester.tapAt(const Offset(50, 10));
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('taps 0'), findsOneWidget);
        expect(tester.widget<Text>(ticking).data, frozen);

        _scope(tester).set('show', true);
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 120));
        expect(Scope.actionHost(tester.element(ticking)), isNotNull);
        expect(tester.widget<Text>(ticking).data, isNot(frozen));
        semantics.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('on: both runs the entrance and plays it backwards to exit', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host({
          'show': false,
        }, _content(_toggled(motion: {'type': 'fade', 'on': 'both'}))),
      );

      _scope(tester).set('show', true);
      await tester.pump();
      expect(_opacityAbove(tester, 'top'), 0);
      await tester.pump(const Duration(milliseconds: 150));
      expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(_opacityAbove(tester, 'top'), 1);

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.text('top'), findsNothing);
    });

    testWidgets('an exit plays only the removed slot, not nested slots', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          {'show': true, 'inner': true},
          _content({
            '_type': 'column',
            '_children': [
              {
                '_type': 'column',
                '_if': r'${show}',
                '_presence': true,
                '_motion': {'type': 'fade', 'on': 'exit'},
                '_children': [
                  {
                    '_type': 'text',
                    'value': 'nested',
                    '_if': r'${inner}',
                    '_presence': true,
                    '_motion': {'type': 'scale', 'on': 'exit'},
                  },
                ],
              },
            ],
          }),
        ),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(_opacityAbove(tester, 'nested'), inExclusiveRange(0, 1));
      final scale = tester.widget<Transform>(
        find
            .ancestor(of: find.text('nested'), matching: find.byType(Transform))
            .first,
      );
      expect(scale.transform.getMaxScaleOnAxis(), 1);
      await tester.pumpAndSettle();
    });

    testWidgets('the presence style sets the app-wide timing', (tester) async {
      EnginePresentation.value = const SduiPresentation(
        presence: PresenceStyle(
          exit: Duration(milliseconds: 100),
          exitCurve: Curves.linear,
        ),
      );
      await tester.pumpWidget(_host({'show': true}, _content(_toggled())));

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_top(tester, 'below'), closeTo(25, 0.5));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      expect(find.text('top'), findsNothing);
    });

    testWidgets('a template duration and curve override the style', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host({
          'show': true,
        }, _content(_toggled(presence: {'duration': 100, 'curve': 'linear'}))),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_top(tester, 'below'), closeTo(25, 0.5));
    });

    testWidgets('muted tickers finish an exit at once', (tester) async {
      Widget page(bool enabled) => TickerMode(
        enabled: enabled,
        child: _host({
          'show': true,
        }, _content(_toggled(motion: {'type': 'fade', 'on': 'exit'}))),
      );
      await tester.pumpWidget(page(true));

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('top'), findsOneWidget);

      await tester.pumpWidget(page(false));
      await tester.pump();
      expect(find.text('top'), findsNothing);
      expect(_idle(tester), isTrue);
    });

    testWidgets('a reseed removes content at once, without an exit', (
      tester,
    ) async {
      final template = _toggled(motion: {'type': 'fade', 'on': 'exit'});
      await tester.pumpWidget(_host({'show': true}, _content(template)));
      expect(_top(tester, 'below'), 50);

      await tester.pumpWidget(_host({'show': false}, _content(template)));
      expect(find.text('top'), findsNothing);
      expect(_top(tester, 'below'), 0);
      expect(_idle(tester), isTrue);

      await tester.pumpWidget(_host({'show': true}, _content(template)));
      expect(_top(tester, 'below'), 50);
      expect(_idle(tester), isTrue);

      // A commit after the reseed frame animates again.
      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('top'), findsOneWidget);
    });

    testWidgets('a reseed that brings content back mid-exit shows it at rest', (
      tester,
    ) async {
      final template = _toggled(motion: {'type': 'fade', 'on': 'exit'});
      await tester.pumpWidget(
        _host({'show': true, 'rev': 0}, _content(template)),
      );

      _scope(tester).set('show', false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(_opacityAbove(tester, 'top'), inExclusiveRange(0, 1));

      await tester.pumpWidget(
        _host({'show': true, 'rev': 1}, _content(template)),
      );
      expect(_top(tester, 'below'), 50);
      expect(_opacityAbove(tester, 'top'), 1);
      expect(_idle(tester), isTrue);
    });

    testWidgets('a leaving text field gives up focus and the keyboard', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: _host(
              {'show': true, 'q': ''},
              _content({
                '_type': 'column',
                '_children': [
                  {'_type': 'text', 'value': r'q=${q}'},
                  {
                    '_type': 'text_field',
                    'bind': 'q',
                    '_if': r'${show}',
                    '_presence': true,
                  },
                ],
              }),
            ),
          ),
        ),
      );
      await tester.showKeyboard(find.byType(TextField));
      final field = tester.element(find.byType(EditableText));
      final focus = tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode;
      expect(tester.testTextInput.hasAnyClients, isTrue);

      _scope(tester).set('show', false);
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      expect(focus.hasFocus, isFalse);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(find.text('q='), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 100));
      _scope(tester).set('show', true);
      await tester.pump();
      await tester.showKeyboard(find.byType(TextField));
      expect(tester.element(find.byType(EditableText)), same(field));
      expect(focus.hasFocus, isTrue);
      await tester.enterText(find.byType(TextField), 'hi');
      await tester.pump();
      expect(find.text('q=hi'), findsOneWidget);
    });

    group('leaving focusables', () {
      /// A field `a`, a leaving branch with a field, a checkbox and a toggle,
      /// then a field `b`, under a theme [dark] can rebuild.
      Widget page(ValueNotifier<bool> dark) => MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: dark,
          builder: (context, isDark, child) => Theme(
            data: isDark ? ThemeData.dark() : ThemeData.light(),
            child: child!,
          ),
          child: Material(
            child: _host(
              {'show': true, 'a': '', 'q': '', 'b': '', 'c': false, 't': false},
              _content({
                '_type': 'column',
                '_children': [
                  {'_type': 'text_field', 'bind': 'a'},
                  {
                    '_type': 'column',
                    '_if': r'${show}',
                    '_presence': true,
                    '_children': [
                      {'_type': 'text_field', 'bind': 'q'},
                      {'_type': 'checkbox', 'bind': 'c'},
                      {'_type': 'toggle', 'bind': 't'},
                    ],
                  },
                  {'_type': 'text_field', 'bind': 'b'},
                ],
              }),
            ),
          ),
        ),
      );

      List<FocusNode> fields(WidgetTester tester) => [
        for (final e in tester.widgetList<EditableText>(
          find.byType(EditableText),
        ))
          e.focusNode,
      ];

      bool leavingFocused(WidgetTester tester) {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null) return false;
        final branch = [
          ...find.byType(Checkbox).evaluate(),
          ...find.byType(Switch).evaluate(),
          tester.element(find.byType(EditableText).at(1)),
        ];
        var inside = false;
        context.visitAncestorElements((a) => !(inside = branch.contains(a)));
        return inside || branch.contains(context);
      }

      testWidgets('Tab skips a leaving branch and leaves outside focus be', (
        tester,
      ) async {
        final dark = ValueNotifier(false);
        addTearDown(dark.dispose);
        await tester.pumpWidget(page(dark));
        await tester.showKeyboard(find.byType(TextField).first);
        final [a, q, b] = fields(tester);

        _scope(tester).set('show', false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(a.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(b.hasFocus, isTrue);
        expect(q.hasFocus, isFalse);
        expect(leavingFocused(tester), isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(a.hasFocus, isTrue);
        expect(leavingFocused(tester), isFalse);
      });

      testWidgets('a rebuild of the leaving branch keeps it unfocusable', (
        tester,
      ) async {
        final dark = ValueNotifier(false);
        addTearDown(dark.dispose);
        await tester.pumpWidget(page(dark));
        await tester.showKeyboard(find.byType(TextField).first);
        final [_, q, b] = fields(tester);

        _scope(tester).set('show', false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        dark.value = true;
        await tester.pump();
        expect(find.byType(Checkbox), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(b.hasFocus, isTrue);
        expect(leavingFocused(tester), isFalse);

        await tester.tap(find.byType(TextField).at(1));
        await tester.pump();
        expect(q.hasFocus, isFalse);
        expect(b.hasFocus, isTrue);
      });

      testWidgets('coming back mid-exit makes the branch focusable again', (
        tester,
      ) async {
        final dark = ValueNotifier(false);
        addTearDown(dark.dispose);
        await tester.pumpWidget(page(dark));
        await tester.showKeyboard(find.byType(TextField).first);
        final field = tester.element(find.byType(EditableText).at(1));
        final [a, q, _] = fields(tester);

        _scope(tester).set('show', false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        _scope(tester).set('show', true);
        await tester.pump();
        expect(tester.element(find.byType(EditableText).at(1)), same(field));
        expect(a.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(q.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(leavingFocused(tester), isTrue);

        await tester.showKeyboard(find.byType(TextField).at(1));
        expect(q.hasFocus, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
      });

      testWidgets('a tap on a leaving in-place field does not focus it', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Material(
              child: _host(
                {'show': true, 'q': ''},
                _content({
                  '_type': 'row',
                  '_children': [
                    {'_type': 'sizedbox', 'width': 100, 'height': 20},
                    {
                      '_type': 'expanded',
                      '_if': r'${show}',
                      '_presence': true,
                      '_motion': {'type': 'fade', 'on': 'exit'},
                      '_child': {'_type': 'text_field', 'bind': 'q'},
                    },
                  ],
                }),
              ),
            ),
          ),
        );
        final field = tester.element(find.byType(EditableText));
        final [q] = fields(tester);
        await tester.showKeyboard(find.byType(TextField));

        _scope(tester).set('show', false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(q.hasFocus, isFalse);

        await tester.tap(find.byType(TextField));
        await tester.pump();
        expect(q.hasFocus, isFalse);
        expect(tester.testTextInput.hasAnyClients, isFalse);

        _scope(tester).set('show', true);
        await tester.pump();
        await tester.tap(find.byType(TextField));
        await tester.pump();
        expect(tester.element(find.byType(EditableText)), same(field));
        expect(q.hasFocus, isTrue);
      });
    });

    group('skeleton swap', () {
      testWidgets('goes from the skeleton size to the content size', (
        tester,
      ) async {
        final loading = ValueNotifier(true);
        addTearDown(loading.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SkeletonScope(
                loading: loading,
                presence: PresenceConfig.on,
                skeleton: const SizedBox(width: 100, height: 120),
                child: const SizedBox(
                  width: 100,
                  height: 40,
                  child: Text('content'),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        loading.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('content'), findsOneWidget);
        expect(
          tester.getSize(find.byType(SkeletonScope)).height,
          inExclusiveRange(40, 120),
        );

        await tester.pumpAndSettle();
        expect(tester.getSize(find.byType(SkeletonScope)).height, 40);
        expect(find.byType(ShaderMask), findsNothing);
      });

      testWidgets('swaps while a focus node elsewhere goes in the same frame', (
        tester,
      ) async {
        final loading = ValueNotifier(true);
        final field = ValueNotifier(true);
        addTearDown(loading.dispose);
        addTearDown(field.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: ValueListenableBuilder(
              valueListenable: field,
              builder: (context, shown, _) => Column(
                children: [
                  if (shown) Focus(child: const SizedBox(height: 10)),
                  SkeletonScope(
                    loading: loading,
                    presence: PresenceConfig.on,
                    skeleton: const SizedBox(width: 100, height: 120),
                    child: const SizedBox(width: 100, height: 40),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        field.value = false;
        loading.value = false;
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.getSize(find.byType(SkeletonScope)).height, 40);
      });

      testWidgets('swaps beside focus nodes of other routes and tabs', (
        tester,
      ) async {
        final loading = ValueNotifier(true);
        addTearDown(loading.dispose);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigator,
            home: Material(
              child: Column(
                children: [
                  SizedBox(
                    height: 60,
                    child: IndexedStack(
                      children: const [Text('tab'), TextField(), TextField()],
                    ),
                  ),
                  SkeletonScope(
                    loading: loading,
                    presence: PresenceConfig.on,
                    skeleton: const SizedBox(width: 100, height: 120),
                    child: const TextField(),
                  ),
                ],
              ),
            ),
          ),
        );
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Material(
              child: Column(children: [TextField(), TextField()]),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.showKeyboard(find.byType(TextField).last);
        final focused = FocusManager.instance.primaryFocus;

        loading.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(FocusManager.instance.primaryFocus, same(focused));
      });
    });
  });
}
