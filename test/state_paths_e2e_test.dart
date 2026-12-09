import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/util/function_registry.dart';

import 'support/engine_harness.dart';

void main() {
  for (final enabled in [false, true]) {
    testWidgets('AC-P7 sibling refresh with state_path_v1=$enabled', (
      tester,
    ) async {
      final reads = <Object?>[];
      FunctionRegistry.register('observePath', (args) {
        reads.add(args.single);
        return args.single;
      });
      addTearDown(FunctionRegistry.reset);
      await pumpEngineTemplate(tester, {
        if (enabled) '_requires': ['state_path_v1'],
        '_type': 'column',
        '_scope': {
          '_state': {
            'wallet': {'coins': 1, 'points': 2},
          },
          '_action': {
            'change': [
              {
                '_type': 'set',
                'wallet': {'coins': 1, 'points': 3},
              },
            ],
          },
        },
        '_children': [
          {'_type': 'text', 'value': r'${observePath(wallet.coins)}'},
          {'_type': 'text', 'value': r'${wallet.points}'},
          {
            '_type': 'text',
            'value': 'change',
            '_on': {'tap': 'change'},
          },
        ],
      });
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      reads.clear();

      await tester.tap(find.text('change'));
      await tester.pump();

      expect(find.text('1'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(reads, enabled ? isEmpty : [1]);
    });
  }

  testWidgets('AC-P2 independent structural and plain observers', (
    tester,
  ) async {
    final reads = <Object?>[];
    FunctionRegistry.register('observePath', (args) {
      reads.add(args.first);
      return args.last;
    });
    addTearDown(FunctionRegistry.reset);
    await pumpEngineTemplate(tester, {
      '_requires': ['state_path_v1'],
      '_type': 'column',
      '_scope': {
        '_state': {
          'vm': {
            'text': 'plain',
            'condition': true,
            'selected': 'a',
            'rows': [
              {'id': 'row', 'label': 'first'},
            ],
          },
          'item': {'label': 'outer'},
        },
      },
      '_children': [
        {'_type': 'text', 'value': r"${observePath('plain', vm.text)}"},
        {
          '_type': 'text',
          'value': 'condition',
          '_if': r"${observePath('condition', vm.condition)}",
        },
        {
          '_type': 'switch',
          '_value': r"${observePath('switch', vm.selected)}",
          '_children': [
            {'_type': 'text', '_case': 'a', 'value': 'selected-a'},
            {'_type': 'text', '_case': 'b', 'value': 'selected-b'},
          ],
        },
        {
          '_type': 'text',
          'value': r"${observePath('row', item.label)}",
          '_loop': {
            '_in': r"${observePath('loop', vm.rows)}",
            '_key': r'${item.id}',
          },
        },
      ],
    });
    expect(find.text('first'), findsOneWidget);
    final state = tester.state<ScopeState>(find.byType(Scope).first);
    reads.clear();
    state.set('item', {'label': 'changed outer'});
    await tester.pump();
    expect(reads, isEmpty);
    state.set('vm', {
      'text': 'plain',
      'condition': true,
      'selected': 'b',
      'rows': [
        {'id': 'row', 'label': 'first'},
      ],
    });
    await tester.pump();
    expect(find.text('selected-b'), findsOneWidget);
    expect(reads, ['switch']);
  });

  testWidgets('AC-P3a wait evaluates only for its watched path', (
    tester,
  ) async {
    final checks = <Object?>[];
    FunctionRegistry.register('observePath', (args) {
      checks.add(args.single);
      return args.single;
    });
    addTearDown(FunctionRegistry.reset);
    await pumpEngineTemplate(tester, {
      '_requires': ['state_path_v1', 'wait_v1'],
      '_type': 'column',
      '_scope': {
        '_state': {
          'flags': {'ready': false, 'other': false},
          'done': false,
        },
        '_action': {
          'start': [
            {
              '_type': 'wait',
              'until': r'${observePath(flags.ready)}',
              'timeout': 1000,
              '_then': [
                {'_type': 'set', 'done': true},
              ],
            },
          ],
        },
      },
      '_children': [
        {
          '_type': 'text',
          'value': 'start',
          '_on': {'tap': 'start'},
        },
        {'_type': 'text', 'value': r'${done ? "done" : "pending"}'},
      ],
    });
    await tester.tap(find.text('start'));
    await tester.pump();
    expect(checks, [false]);
    final state = tester.state<ScopeState>(find.byType(Scope).first);
    state.set('flags', {'ready': false, 'other': true});
    await tester.pump();
    expect(checks, [false]);
    expect(find.text('pending'), findsOneWidget);
    state.set('flags', {'ready': true, 'other': true});
    await tester.pump();
    expect(checks, [false, true]);
    expect(find.text('done'), findsOneWidget);
  });

  for (final spring in [false, true]) {
    testWidgets('AC-P3a morph target and trigger paths (spring=$spring)', (
      tester,
    ) async {
      final reads = <Object?>[];
      FunctionRegistry.register('observePath', (args) {
        reads.add(args.first);
        return args.last;
      });
      addTearDown(FunctionRegistry.reset);
      await pumpEngineTemplate(tester, {
        '_requires': ['state_path_v1', 'press_v1', if (spring) 'spring_v1'],
        '_type': 'column',
        '_scope': {
          '_state': {
            'vm': {'target': 0, 'trigger': 0, 'other': 0},
          },
          '_action': {'tap': <Object?>[]},
        },
        '_children': [
          {
            '_type': 'text',
            '_morph': {
              '_as': 'm',
              '_from': 0,
              '_to': r"${observePath('target', vm.target)}",
              '_trigger': r"${observePath('trigger', vm.trigger)}",
              if (spring) '_spring': 'spatial_fast' else '_duration': 100,
            },
            'value': r'${m > 0.9 ? "moved" : "start"}',
          },
          {
            '_type': 'text',
            '_on': {
              'tap': {'do': 'tap', 'pressed_as': 'held'},
            },
            'value': r'${held ? "held" : "press"}',
          },
        ],
      });
      expect(find.text('start'), findsOneWidget);
      final state = tester.state<ScopeState>(find.byType(Scope).first);
      reads.clear();
      state.set('vm', {'target': 0, 'trigger': 0, 'other': 1});
      await tester.pump();
      expect(reads, isEmpty);
      state.set('vm', {'target': 1, 'trigger': 0, 'other': 1});
      await tester.pumpAndSettle();
      expect(reads, containsAll(['target', 'trigger']));
      expect(find.text('moved'), findsOneWidget);
      reads.clear();
      state.set('vm', {'target': 1, 'trigger': 1, 'other': 1});
      await tester.pump();
      expect(reads, containsAll(['target', 'trigger']));
      expect(find.text('start'), findsOneWidget);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('press')),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('held'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
    });
  }

  testWidgets('AC-P6 loop reseed and frozen local path during exit', (
    tester,
  ) async {
    await pumpEngineTemplate(tester, {
      '_requires': ['state_path_v1', 'presence_v1'],
      '_type': 'column',
      '_scope': {
        '_state': {
          'panel': {'visible': true, 'label': 'original'},
          'rows': [
            {'id': 'a', 'value': 'before'},
          ],
        },
      },
      '_children': [
        {
          '_type': 'text',
          'value': r'${panel.label}',
          '_if': r'${panel.visible}',
          '_presence': true,
        },
        {
          '_type': 'text',
          'value': r'${item.value}',
          '_loop': {'_in': r'${rows}', '_key': r'${item.id}'},
        },
      ],
    });
    expect(find.text('original'), findsOneWidget);
    expect(find.text('before'), findsOneWidget);
    final state = tester.state<ScopeState>(find.byType(Scope).first);
    state.set('panel', {'visible': false, 'label': 'first hidden'});
    await tester.pump();
    state.set('panel', {'visible': false, 'label': 'second hidden'});
    state.set('rows', [
      {'id': 'a', 'value': 'after'},
    ]);
    await tester.pump();
    expect(find.text('original'), findsOneWidget);
    expect(find.text('second hidden'), findsNothing);
    expect(find.text('after'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('original'), findsNothing);
  });
}
