import 'dart:async';

import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/testing.dart';

import 'support/engine_harness.dart';
import 'support/global_state_fixture.dart';

void main() {
  tearDown(resetEngineForTest);

  for (final deferred in [false, true]) {
    testWidgets(
      'AC-G5a network result replaces and removes keys (deferred=$deferred)',
      (tester) async {
        final backend = ControlledGlobalState({'old': 'remove-me'})
          ..holdEvents = deferred;
        addTearDown(backend.source.close);
        final client = _Network(
          (_) async => const NetworkResult(data: {'coins': 4}),
        );
        bootGlobalState(backend, networkClient: client);
        await pumpEngineTemplate(
          tester,
          _button({
            '_type': 'net',
            '_then': {
              '_type': 'set',
              'global.wallet': r'${data}',
              'global.old': null,
              '_then': {
                '_type': 'set',
                'status':
                    r'${global.wallet.coins == 4 and global.old == null and data == null ? "ok" : "wrong"}',
              },
            },
          }),
        );
        await tester.tap(find.text('dispatch'));
        await tester.pump();
        expect(find.text('ok'), findsOneWidget);
        expect(Engine.globalState.keys, ['wallet']);
        if (deferred) {
          expect(backend.held, {'wallet', 'old'});
          backend.publish();
        }
      },
    );
  }

  testWidgets(
    'AC-G5b coded and uncoded failures select handlers and the queue recovers',
    (tester) async {
      final backend = ControlledGlobalState({'wallet': 0});
      addTearDown(backend.source.close);
      final failures = <Object>[
        const CommandFailure('DECLINED', message: 'denied'),
        StateError('uncoded'),
      ];
      backend.beforeWrite = () async {
        if (failures.isNotEmpty) throw failures.removeAt(0);
      };
      bootGlobalState(backend);
      await pumpEngineTemplate(
        tester,
        _button({
          '_type': 'set',
          'global.wallet': 4,
          '_then': {'_type': 'set', 'status': 'committed'},
          '_error': {
            'DECLINED': {'_type': 'set', 'status': r'${error.message}'},
            '_': {'_type': 'set', 'status': 'fallback'},
          },
        }),
      );
      for (final (before, after, wallet) in [
        ('dispatch', 'denied', 0),
        ('denied', 'fallback', 0),
        ('fallback', 'committed', 4),
      ]) {
        await tester.tap(find.text(before));
        await tester.pump();
        expect(find.text(after), findsOneWidget);
        expect(Engine.globalState.read('wallet'), wallet);
      }
    },
  );

  testWidgets(
    'mixed set preserves a sibling local write while awaiting global',
    (tester) async {
      final backend = ControlledGlobalState({'wallet': 0});
      addTearDown(backend.source.close);
      final hold = Completer<void>();
      backend.beforeWrite = () => hold.future;
      bootGlobalState(backend);
      await pumpEngineTemplate(tester, {
        '_requires': ['global_state_v1', 'state_path_v1'],
        '_type': 'text',
        'value': r'${form.x}:${form.y}',
        '_on': {'tap': 'dispatch'},
        '_scope': {
          '_state': {
            'form': {'x': 0, 'y': 0},
          },
          '_action': {
            'dispatch': [
              [
                {'_type': 'set', 'global.wallet': 1, 'form.x': 2},
                {'_type': 'set', 'form.y': 3},
              ],
            ],
          },
        },
      });
      await tester.tap(find.text('0:0'));
      await tester.pump();
      expect(find.text('0:3'), findsOneWidget);
      expect(Engine.globalState.read('wallet'), 0);
      hold.complete();
      await tester.pump();
      expect(find.text('2:3'), findsOneWidget);
      expect(Engine.globalState.read('wallet'), 1);
    },
  );

  for (final result in ['success', 'failure', 'clear', 'invalid']) {
    testWidgets('AC-G5-mixed-$result preserves atomic command outcome', (
      tester,
    ) async {
      final backend = ControlledGlobalState({'wallet': 0});
      addTearDown(backend.source.close);
      final hold = Completer<void>();
      if (result != 'invalid') backend.beforeWrite = () => hold.future;
      bootGlobalState(backend);
      Future<void>? hostWrite;
      if (result == 'clear') {
        hostWrite = Engine.globalState.write({'inflight': true});
        await tester.pump();
      }
      await pumpEngineTemplate(
        tester,
        _button({
          '_type': 'set',
          'global.wallet': 4,
          if (result == 'invalid') 'local.child': 5 else 'local': 5,
          '_then': {
            '_type': 'set',
            'status':
                r'${local == 5 and global.wallet == 4 and data == null ? "committed" : "wrong"}',
          },
          '_error': {
            'STATE_PATH_CONFLICT': {'_type': 'set', 'status': 'invalid'},
            'DECLINED': {'_type': 'set', 'status': 'denied'},
            'GLOBAL_STATE_CLEARED': {'_type': 'set', 'status': 'cleared'},
          },
        }, value: r'${status}:${local}'),
      );
      await tester.tap(find.text('dispatch:0'));
      await tester.pump();
      if (result == 'invalid') {
        expect(find.text('invalid:0'), findsOneWidget);
        expect(backend.writes, isEmpty);
        return;
      }

      expect(find.text('dispatch:0'), findsOneWidget);
      expect(Engine.globalState.read('wallet'), 0);
      final clear = result == 'clear' ? Engine.globalState.clear() : null;
      if (result == 'failure') {
        hold.completeError(const CommandFailure('DECLINED'));
      } else {
        hold.complete();
      }
      await tester.pump();
      await hostWrite;
      await clear;
      expect(
        find.text(switch (result) {
          'success' => 'committed:5',
          'clear' => 'cleared:0',
          _ => 'denied:0',
        }),
        findsOneWidget,
      );
      expect(Engine.globalState.read('wallet'), switch (result) {
        'success' => 4,
        'clear' => null,
        _ => 0,
      });
    });
  }

  testWidgets(
    'AC-G5a-clear stale network continuation cannot repopulate a new account',
    (tester) async {
      final backend = ControlledGlobalState({'old': true});
      addTearDown(backend.source.close);
      final reply = Completer<NetworkResult>();
      bootGlobalState(backend, networkClient: _Network((_) => reply.future));
      await pumpEngineTemplate(
        tester,
        _button({
          '_type': 'net',
          '_then': {
            '_type': 'set',
            'global.wallet': r'${data}',
            'local': 1,
            '_error': {
              'GLOBAL_STATE_CLEARED': {'_type': 'set', 'status': 'cleared'},
            },
          },
        }, value: r'${status}:${local}'),
      );
      await tester.tap(find.text('dispatch:0'));
      await tester.pump();
      await Engine.globalState.clear();
      reply.complete(const NetworkResult(data: {'coins': 99}));
      await tester.pump();
      expect(find.text('cleared:0'), findsOneWidget);
      expect(Engine.globalState.keys, isEmpty);
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets(
    'AC-S5-set local-only writes complete while the global FIFO is held',
    (tester) async {
      final backend = ControlledGlobalState();
      addTearDown(backend.source.close);
      final hold = Completer<void>();
      backend.beforeWrite = () => hold.future;
      bootGlobalState(backend);
      final pending = Engine.globalState.write({'host': 1});
      for (final enabled in [false, true]) {
        await pumpEngineTemplate(
          tester,
          _button(
            {
              '_type': 'set',
              'local': 5,
              '_then': {
                '_type': 'set',
                'status': r'${local == 5 and data == null ? "ok" : "wrong"}',
              },
            },
            gates: [if (enabled) 'global_state_v1'],
            value: r'${status}:${local}',
          ),
        );
        await tester.tap(find.text('dispatch:0'));
        await tester.pump();
        expect(find.text('ok:5'), findsOneWidget);
        expect(backend.writes, [
          {'host': 1},
        ]);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      hold.complete();
      await pending;
    },
  );

  testWidgets(
    'AC-G4-cache later mounts share cached partner and LuckyTuk results',
    (tester) async {
      final backend = ControlledGlobalState({
        'luckytuks': ['initial'],
      });
      addTearDown(backend.source.close);
      final requests = <String>[];
      bootGlobalState(
        backend,
        networkClient: _Network((request) async {
          final op = request.fields['op']! as String;
          requests.add(op);
          return NetworkResult(data: op == 'partners' ? ['partner'] : [op]);
        }),
      );
      Map<String, Object?> request(String op, String key, [String? when]) => {
        '_type': 'net',
        'op': op,
        '_when': ?when,
        '_then': {'_type': 'set', key: r'${data}'},
      };
      final template = {
        '_requires': ['global_state_v1'],
        '_type': 'column',
        '_scope': {
          '_lifecycle': [
            {'on': 'mount', 'action': 'partners'},
          ],
          '_action': {
            'partners': request(
              'partners',
              'global.partners',
              r'${global.partners == null}',
            ),
            'apply': request('applied', 'global.luckytuks'),
            'deadline': request('expired', 'global.luckytuks'),
          },
        },
        '_children': [
          {'_type': 'text', 'value': r'${global.partners[0] ?? "empty"}'},
          {'_type': 'text', 'value': r'${global.luckytuks[0]}'},
          {
            '_type': 'text',
            'value': 'apply',
            '_on': {'tap': 'apply'},
          },
          {
            '_type': 'text',
            'value': 'deadline',
            '_on': {'tap': 'deadline'},
          },
        ],
      };
      await pumpEngineTemplate(tester, template);
      await tester.pumpAndSettle();
      expect(find.text('partner'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpEngineTemplate(tester, template);
      await tester.pumpAndSettle();
      expect(find.text('partner'), findsOneWidget);
      expect(requests, ['partners']);
      for (final (tap, result) in [
        ('apply', 'applied'),
        ('deadline', 'expired'),
      ]) {
        await tester.tap(find.text(tap));
        await tester.pump();
        expect(find.text(result), findsOneWidget);
      }
      expect(requests, ['partners', 'applied', 'expired']);
    },
  );
  testWidgets(
    'AC-G11a-snapshot net, storage, and modal retain command snapshots',
    (tester) async {
      final backend = ControlledGlobalState({'wallet': 'before'});
      addTearDown(backend.source.close);
      final requests = <NetworkRequest>[];
      final storage = _MemoryStorage();
      bootGlobalState(
        backend,
        appStorage: storage,
        networkClient: _Network((request) async {
          requests.add(request);
          return const NetworkResult();
        }),
      );
      await pumpEngineTemplate(
        tester,
        _button({
          '_type': 'net',
          'payload': [r'${global}'],
          '_then': [
            {
              '_type': 'app_storage',
              'key': 'saved',
              'value': {
                'copies': [r'${global}'],
              },
            },
            {
              '_type': 'modal',
              'modal': 'copy',
              'params': {
                'payload': {
                  'copies': [r'${global}'],
                },
              },
            },
          ],
        }),
        modalTemplates: {
          'copy': {'_type': 'text', 'value': r'${payload.copies[0].wallet}'},
        },
      );
      await tester.tap(find.text('dispatch'));
      await tester.pumpAndSettle();
      expect(find.text('before'), findsOneWidget);
      await Engine.globalState.write({'wallet': 'after'});
      await tester.pump();
      expect(requests.single.fields['payload'], [
        {'wallet': 'before'},
      ]);
      expect(storage.get('saved'), {
        'copies': [
          {'wallet': 'before'},
        ],
      });
      expect(find.text('before'), findsOneWidget);
    },
  );
}

Map<String, Object?> _button(
  Map<String, Object?> command, {
  List<String> gates = const ['global_state_v1', 'state_path_v1'],
  String value = r'${status}',
}) => {
  '_requires': gates,
  '_type': 'text',
  'value': value,
  '_on': {'tap': 'dispatch'},
  '_scope': {
    '_state': {'status': 'dispatch', 'local': 0},
    '_action': {'dispatch': command},
  },
};

final class _Network implements NetworkClient {
  const _Network(this.handler);

  final Future<NetworkResult> Function(NetworkRequest) handler;

  @override
  Future<NetworkResult> send(NetworkRequest request) => handler(request);
}

final class _MemoryStorage implements AppStorage {
  final values = <String, Object?>{};

  @override
  Object? get(String key) => values[key];

  @override
  Future<void> set(String key, Object? value) async {
    values[key] = value;
  }
}
