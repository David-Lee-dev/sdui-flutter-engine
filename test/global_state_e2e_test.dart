import 'dart:async';

import 'package:flutter/widgets.dart' show Curves, Offset, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compile.dart';
import 'package:sdui_engine/src/compile/invalid_template_exception.dart';
import 'package:sdui_engine/src/compile/schema/widget_schema_registry.dart';
import 'package:sdui_engine/src/runtime/engine_registries.dart';
import 'package:sdui_engine/testing.dart';

import 'support/engine_harness.dart';
import 'support/global_state_fixture.dart';

void main() {
  tearDown(resetEngineForTest);

  test('AC-G6 independently compiled roots must declare their own gate', () {
    final reader = {'_type': 'text', 'value': r'${global.wallet.coins}'};
    expect(
      () => Compile.build(reader, const {}),
      throwsA(isA<InvalidTemplateException>()),
    );
    expect(
      () => Compile.build({
        ...reader,
        '_requires': ['global_state_v1'],
      }, const {}),
      returnsNormally,
    );
  });

  test('compile registry reset restores the default global root', () {
    final backend = ControlledGlobalState();
    addTearDown(backend.source.close);
    bootGlobalState(backend, root: 'shared');
    const template = {
      '_requires': ['global_state_v1'],
      '_type': 'text',
      'value': 'root',
    };
    expect(Compile.build(template, const {}).globalStateRoot, 'shared');

    WidgetSchemaRegistry.reset();

    expect(Compile.build(template, const {}).globalStateRoot, 'global');
  });

  testWidgets('global membership does not enumerate backend keys', (
    tester,
  ) async {
    final backend = ControlledGlobalState({'wallet': false});
    addTearDown(backend.source.close);
    bootGlobalState(backend);
    await pumpEngineTemplate(tester, {
      '_requires': ['global_state_v1'],
      '_type': 'text',
      'value': r'${"wallet" in global}:${"missing" in global}',
    });

    expect(find.text('true:false'), findsOneWidget);
    expect(backend.keyEnumerations, 0);

    await Engine.globalState.write({'wallet': null});
    await tester.pump();
    expect(find.text('false:false'), findsOneWidget);
    expect(backend.keyEnumerations, 0);
  });

  testWidgets('AC-G4 global map lookup, membership, length and list source', (
    tester,
  ) async {
    await Engine.globalState.write({
      'literal.dot': 'literal',
      'offerwall': [
        {'id': 'first'},
      ],
    });
    await pumpEngineTemplate(
      tester,
      {
        '_type': 'column',
        '_requires': ['global_state_v1'],
        '_children': [
          {'_type': 'text', 'value': r'${global.missing ?? "missing"}'},
          {'_type': 'text', 'value': r'${global["literal.dot"]}'},
          {'_type': 'text', 'value': r'${global[lookup][0].id}'},
          {'_type': 'text', 'value': r'${global[1] ?? "non-string"}'},
          {
            '_type': 'text',
            'value': r'${"offerwall" in global ? "present" : "absent"}',
          },
          {'_type': 'text', 'value': r'count=${len(global)}'},
          {
            '_type': 'text',
            'value': r'${[entry.id for entry in global.offerwall][0]}',
          },
        ],
      },
      rootData: {'lookup': 'offerwall'},
    );
    for (final value in [
      'missing',
      'literal',
      'non-string',
      'present',
      'count=2',
    ]) {
      expect(find.text(value), findsOneWidget);
    }
    expect(find.text('first'), findsNWidgets(2));
  });

  testWidgets('AC-G3b host writes update an injected backend and its reader', (
    tester,
  ) async {
    final backend = ControlledGlobalState();
    addTearDown(backend.source.close);
    final bare = Engine.globalState;
    bootGlobalState(backend, root: 'shared');
    final active = Engine.globalState;
    expect(active, isNot(same(bare)));
    await pumpEngineTemplate(tester, {
      '_requires': ['global_state_v1'],
      '_type': 'text',
      'value': r'${shared.offerwall[0].id ?? "empty"}',
    });
    expect(find.text('empty'), findsOneWidget);
    await active.write({
      'offerwall': [
        {'id': 'offer'},
      ],
    });
    expect(backend.read('offerwall'), [
      {'id': 'offer'},
    ]);
    await tester.pump();
    expect(find.text('offer'), findsOneWidget);
  });

  test('AC-P11 bare/overlap and AC-P12 global member gates', () {
    for (final (gates, writes) in [
      (['global_state_v1'], {'global': 1}),
      (
        ['global_state_v1', 'state_path_v1'],
        {'global.wallet': {}, 'global.wallet.coins': 1},
      ),
      (['global_state_v1'], {'global.wallet.coins': 1}),
    ]) {
      expect(
        () => Compile.build(
          _actionTemplate(gates, {'_type': 'set', ...writes}),
          const {},
        ),
        throwsA(isA<InvalidTemplateException>()),
      );
    }
  });

  testWidgets('AC-P11 FIFO sibling patches reach only the stored key', (
    tester,
  ) async {
    final backend = ControlledGlobalState({
      'wallet': {'coins': 0, 'points': 0},
    });
    addTearDown(backend.source.close);
    final hold = Completer<void>();
    backend.beforeWrite = () => hold.future;
    bootGlobalState(backend);
    await pumpEngineTemplate(tester, {
      '_requires': ['global_state_v1', 'state_path_v1'],
      '_type': 'column',
      '_scope': {
        '_action': {
          'coins': {'_type': 'set', 'global.wallet.coins': 1},
          'points': {'_type': 'set', 'global.wallet.points': 2},
        },
      },
      '_children': [
        {
          '_type': 'text',
          'value': 'coins',
          '_on': {'tap': 'coins'},
        },
        {
          '_type': 'text',
          'value': 'points',
          '_on': {'tap': 'points'},
        },
      ],
    });
    await tester.tap(find.text('coins'));
    await tester.pump();
    await tester.tap(find.text('points'));
    await tester.pump();
    expect(backend.writes, [
      {
        'wallet': {'coins': 1, 'points': 0},
      },
    ]);
    hold.complete();
    await tester.pump();
    expect(backend.writes, [
      {
        'wallet': {'coins': 1, 'points': 0},
      },
      {
        'wallet': {'coins': 1, 'points': 2},
      },
    ]);
  });

  testWidgets('AC-P11-custom sets shared state and an ordinary local global', (
    tester,
  ) async {
    final backend = ControlledGlobalState();
    addTearDown(backend.source.close);
    bootGlobalState(backend, root: 'shared');
    await pumpEngineTemplate(
      tester,
      _actionTemplate(
        ['global_state_v1'],
        {'_type': 'set', 'shared.wallet': 9, 'global': 1},
        state: {'global': 0},
        value: r'${global}:${shared.wallet ?? 0}',
      ),
    );
    await tester.tap(find.text('0:0'));
    await tester.pump();
    expect(find.text('1:9'), findsOneWidget);
    expect(backend.writes, [
      {'wallet': 9},
    ]);
  });

  testWidgets('AC-P11-featureless uses the ordinary local declaration', (
    tester,
  ) async {
    final backend = ControlledGlobalState();
    addTearDown(backend.source.close);
    bootGlobalState(backend);
    final command = {'_type': 'set', 'global': 4};
    expect(
      () => Compile.build(_actionTemplate([], command), const {}),
      throwsA(isA<InvalidTemplateException>()),
    );
    await pumpEngineTemplate(
      tester,
      _actionTemplate([], command, state: {'global': 0}, value: r'${global}'),
    );
    await tester.tap(find.text('0'));
    await tester.pump();
    expect(find.text('4'), findsOneWidget);
    expect(backend.writes, isEmpty);
  });
  testWidgets('AC-G10 and AC-G13 root data collision is omitted and logged', (
    tester,
  ) async {
    final backend = ControlledGlobalState({'wallet': 'shared-value'});
    addTearDown(backend.source.close);
    final logs = <String>[];
    bootGlobalState(backend, logOutput: logs.add);
    for (final scope in [false, true]) {
      await pumpEngineTemplate(
        tester,
        {
          '_requires': ['global_state_v1'],
          '_type': 'text',
          if (scope)
            '_scope': {
              '_state': {'marker': 0},
            },
          'value': r'${global.wallet}',
        },
        rootData: {
          'global': {'wallet': 'route-value'},
        },
      );
      expect(find.text('shared-value'), findsOneWidget);
      expect(find.text('route-value'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    expect(
      logs.where(
        (line) => line.contains('[global]') && line.contains('global'),
      ),
      hasLength(2),
    );
    expect(logs.where((line) => line.contains('route-value')), isEmpty);
  });

  testWidgets(
    'AC-G11a-snapshot external commands receive frozen nested values',
    (tester) async {
      final backend = ControlledGlobalState({
        'wallet': {'coins': 1},
      });
      addTearDown(backend.source.close);
      final capture = _Capture();
      bootGlobalState(backend, commands: [capture]);
      await pumpEngineTemplate(
        tester,
        _actionTemplate(
          ['global_state_v1'],
          {
            '_type': 'capture',
            'payload': {
              'values': [r'${global}'],
            },
            '_then': [
              {
                '_type': 'capture',
                '_background': true,
                'payload': {
                  'values': [r'${global}'],
                },
              },
              {'_type': 'set', 'local': r'${global}'},
            ],
          },
          state: {'local': null},
          value: r'${local.wallet.coins ?? "snapshot"}',
        ),
      );
      await tester.tap(find.text('snapshot'));
      await tester.pump();
      expect(capture.params, hasLength(2));
      expect(find.text('1'), findsOneWidget);
      await Engine.globalState.write({
        'wallet': {'coins': 2},
      });
      await tester.pump();
      for (final params in capture.params) {
        expect(params, {
          'payload': {
            'values': [
              {
                'wallet': {'coins': 1},
              },
            ],
          },
        });
      }
      expect(find.text('1'), findsOneWidget);
    },
  );
  testWidgets('ungated anchor flight resolves outer state', (tester) async {
    await pumpEngineTemplate(tester, {
      '_type': 'anchor_scope',
      'id': 'rewards',
      '_scope': {
        '_state': {'reward': 5},
      },
      'items': {
        'coin': {'_type': 'text', 'value': r'+${reward}'},
      },
      '_child': {'_type': 'text', 'value': 'scope'},
    });
    final anchor = EngineRegistryScope.of(
      tester.element(find.text('scope')),
    )!.anchorScopes.resolve(null)!;
    unawaited(
      anchor.launch(
        item: 'coin',
        from: Offset.zero,
        to: const Offset(30, 30),
        duration: const Duration(seconds: 1),
        curve: Curves.linear,
      ),
    );
    await tester.pump();
    expect(find.text('+5'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('anchor flight with missing global gate logs and stays a no-op', (
    tester,
  ) async {
    final backend = ControlledGlobalState({'wallet': 'ready'});
    addTearDown(backend.source.close);
    final logs = <String>[];
    bootGlobalState(backend, root: 'shared', logOutput: logs.add);
    await pumpEngineTemplate(tester, {
      '_type': 'anchor_scope',
      'id': 'rewards',
      'items': {
        'invalid': {'_type': 'text', 'value': r'invalid=${shared.wallet}'},
      },
      '_child': {'_type': 'text', 'value': 'scope'},
    });
    final anchor = EngineRegistryScope.of(
      tester.element(find.text('scope')),
    )!.anchorScopes.resolve('rewards')!;
    await anchor.launch(
      item: 'invalid',
      from: Offset.zero,
      to: const Offset(30, 30),
      duration: const Duration(seconds: 1),
      curve: Curves.linear,
    );
    await tester.pump();
    expect(find.textContaining('invalid='), findsNothing);
    expect(logs, contains(contains('Declare "global_state_v1" on the item')));
  });

  testWidgets('AC-G8 and AC-G14a anchor flight has its own custom-root gate', (
    tester,
  ) async {
    final backend = ControlledGlobalState({'wallet': 'ready'});
    addTearDown(backend.source.close);
    final logs = <String>[];
    bootGlobalState(backend, root: 'shared', logOutput: logs.add);
    await pumpEngineTemplate(
      tester,
      {
        '_type': 'anchor_scope',
        'id': 'rewards',
        'items': {
          'valid': {
            '_requires': ['global_state_v1'],
            '_type': 'text',
            'value': r'flight=${shared.wallet}',
          },
          'legacy': {'_type': 'text', 'value': r'legacy=${shared.wallet}'},
          'invalid': {
            '_requires': ['global_state_v1'],
            '_type': 'text',
            'value': r'invalid=${undeclared}',
          },
        },
        '_child': {'_type': 'text', 'value': 'scope'},
      },
      rootData: {
        'shared': {'wallet': 'legacy'},
      },
    );
    final anchor = EngineRegistryScope.of(
      tester.element(find.text('scope')),
    )!.anchorScopes.resolve(null)!;
    unawaited(
      anchor.launch(
        item: 'valid',
        from: Offset.zero,
        to: const Offset(30, 30),
        duration: const Duration(seconds: 1),
        curve: Curves.linear,
      ),
    );
    await tester.pump();
    expect(find.text('flight=ready'), findsOneWidget);
    unawaited(
      anchor.launch(
        item: 'legacy',
        from: Offset.zero,
        to: const Offset(30, 30),
        duration: const Duration(seconds: 1),
        curve: Curves.linear,
      ),
    );
    await tester.pump();
    expect(find.text('legacy=legacy'), findsOneWidget);
    await anchor.launch(
      item: 'invalid',
      from: Offset.zero,
      to: const Offset(30, 30),
      duration: const Duration(seconds: 1),
      curve: Curves.linear,
    );
    await tester.pump();
    expect(find.textContaining('invalid='), findsNothing);
    expect(
      logs.any((line) => line.contains('[global]') && line.contains('invalid')),
      isTrue,
    );
    await tester.pumpAndSettle();
  });
  testWidgets(
    'AC-P15 delayed source compares against the last delivered wallet',
    (tester) async {
      final backend = ControlledGlobalState({
        'wallet': {'coins': 1, 'points': 2},
      })..holdEvents = true;
      addTearDown(backend.source.close);
      final observed = <String>[];
      bootGlobalState(
        backend,
        functions: {
          'observe': (args) {
            observed.add(args.first! as String);
            return args.last;
          },
        },
      );
      await pumpEngineTemplate(tester, {
        '_requires': ['global_state_v1'],
        '_type': 'column',
        '_scope': {
          '_state': {'result': 0},
          '_action': {
            'write': {
              '_type': 'set',
              'global.wallet': {'coins': 3, 'points': 2},
              '_then': {
                '_type': 'set',
                'result': r'${data == null ? global.wallet.coins : -1}',
              },
            },
          },
        },
        '_children': [
          {
            '_type': 'text',
            'value': r"coins=${observe('coins', global.wallet.coins)}",
          },
          {
            '_type': 'text',
            'value': r"points=${observe('points', global.wallet.points)}",
          },
          {'_type': 'text', 'value': r"count=${observe('root', len(global))}"},
          {'_type': 'text', 'value': r'result=${result}'},
          {
            '_type': 'text',
            'value': 'write',
            '_on': {'tap': 'write'},
          },
        ],
      });
      observed.clear();
      await tester.tap(find.text('write'));
      await tester.pump();
      expect(find.text('result=3'), findsOneWidget);
      expect(find.text('coins=1'), findsOneWidget);
      expect(observed, isEmpty);
      backend.publish();
      await tester.pump();
      expect(find.text('coins=3'), findsOneWidget);
      expect(observed, unorderedEquals(['coins', 'root']));
    },
  );

  testWidgets(
    'AC-S6 and AC-G11a-read one key update leaves unrelated keys unread',
    (tester) async {
      final backend = ControlledGlobalState({
        'wallet': {'coins': 1},
        'offerwall': List.generate(200, (i) => {'id': i}),
        for (var i = 0; i < 100; i++) 'unused$i': i,
      });
      addTearDown(backend.source.close);
      bootGlobalState(backend);
      await pumpEngineTemplate(tester, {
        '_requires': ['global_state_v1'],
        '_type': 'column',
        '_children': [
          {'_type': 'text', 'value': r'coins=${global.wallet.coins}'},
          {'_type': 'text', 'value': r'offer=${global.offerwall[0].id}'},
        ],
      });
      backend.reads.clear();
      backend.keyEnumerations = 0;
      await Engine.globalState.write({
        'offerwall': [
          {'id': 5},
        ],
      });
      await tester.pump();
      expect(find.text('offer=5'), findsOneWidget);
      expect(find.text('coins=1'), findsOneWidget);
      expect(backend.reads, isNotEmpty);
      expect(backend.reads.toSet(), {'offerwall'});
      expect(backend.keyEnumerations, 0);
    },
  );

  testWidgets(
    'AC-G11b source errors and malformed JSON recover without payload logs',
    (tester) async {
      final backend = ControlledGlobalState();
      addTearDown(backend.source.close);
      final logs = <String>[];
      bootGlobalState(backend, logOutput: logs.add);
      backend.invalid['wallet'] = {'secret-value': Object()};
      await pumpEngineTemplate(tester, {
        '_requires': ['global_state_v1'],
        '_type': 'text',
        'value': r'${global.wallet ?? "empty"}',
      });
      expect(find.text('empty'), findsOneWidget);
      backend.source.addError(StateError('stream-secret'));
      backend.source.add({'wallet'});
      await tester.pump();
      final warnings = logs.where((line) => line.contains('[global]')).toList();
      expect(warnings.where((line) => line.contains('wallet')), hasLength(1));
      expect(
        warnings.where((line) => line.contains('change stream failed')),
        hasLength(1),
      );
      expect(warnings.join(), isNot(contains('secret')));
      backend.invalid.clear();
      await Engine.globalState.write({'wallet': 'recovered'});
      await tester.pump();
      expect(find.text('recovered'), findsOneWidget);
    },
  );
}

Map<String, Object?> _actionTemplate(
  List<String> gates,
  Map<String, Object?> command, {
  Map<String, Object?> state = const {},
  String value = 'dispatch',
}) => {
  '_requires': gates,
  '_type': 'text',
  'value': value,
  '_on': {'tap': 'run'},
  '_scope': {
    '_state': state,
    '_action': {'run': command},
  },
};

final class _Capture extends ExternalCommand {
  final params = <Map<String, Object?>>[];

  @override
  String get type => 'capture';

  @override
  Future<Object?> run(CommandInvocation invocation) async {
    params.add(invocation.params);
    return invocation.params;
  }
}
