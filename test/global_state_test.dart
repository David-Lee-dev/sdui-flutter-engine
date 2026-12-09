import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import 'package:sdui_engine/src/runtime/environment/global_environment.dart';
import 'package:sdui_engine/testing.dart';

import 'support/global_state_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(resetEngineForTest);
  test('AC-G1a broadcast listeners see atomic commits and removals', () async {
    final GlobalState state = MemoryGlobalState();
    final observations = <List<Object?>>[];
    final first = Completer<void>();
    final second = Completer<void>();
    StreamSubscription<Set<String>> observe(Completer<void> settled) =>
        state.changes.listen((keys) {
          observations.add([keys, state.read('a'), state.read('b')]);
          if (state.keys.isEmpty) settled.complete();
        });
    addTearDown(observe(first).cancel);
    addTearDown(observe(second).cancel);
    await state.write({'a': 1, 'b': 2});
    expect(state.keys, unorderedEquals(['a', 'b']));
    expect(state.read('a'), 1);
    expect(state.read('b'), 2);
    await state.clear();
    await Future.wait([first.future, second.future]);
    expect(observations, [
      [
        {'a', 'b'},
        1,
        2,
      ],
      [
        {'a', 'b'},
        1,
        2,
      ],
      [
        {'a', 'b'},
        null,
        null,
      ],
      [
        {'a', 'b'},
        null,
        null,
      ],
    ]);
  });

  test(
    'AC-G1b and AC-G2 invalid writes are atomic; equal writes are silent',
    () async {
      final input = {
        'coins': [1],
      };
      final state = MemoryGlobalState({'wallet': input, 'keep': 1});
      final changes = <Set<String>>[];
      addTearDown(state.changes.listen(changes.add).cancel);
      final wallet = state.read('wallet');
      input['coins']!.add(2);
      expect(wallet, {
        'coins': [1],
      });
      await state.write({
        'wallet': {
          'coins': [1],
        },
        'absent': null,
      });
      expect(state.read('wallet'), same(wallet));
      await expectLater(
        state.write({'keep': 2, 'bad': double.infinity}),
        throwsArgumentError,
      );
      expect(state.read('keep'), 1);
      expect(state.keys, unorderedEquals(['wallet', 'keep']));
      expect(changes, isEmpty);
      expect(MemoryGlobalState().keys, isEmpty);
    },
  );

  test(
    'AC-G5a-clear clear rejects queued writes from the old generation',
    () async {
      final backend = ControlledGlobalState({'old': true});
      addTearDown(backend.source.close);
      final started = Completer<void>();
      final release = Completer<void>();
      backend.beforeWrite = () {
        if (!started.isCompleted) started.complete();
        return release.future;
      };
      bootGlobalState(backend);
      final state = Engine.globalState;
      final events = <Set<String>>[];
      final removal = Completer<void>();
      addTearDown(
        state.changes.listen((keys) {
          events.add(keys);
          if (keys.contains('old')) removal.complete();
        }).cancel,
      );
      final inFlight = state.write({'first': 1});
      await started.future;
      final old = expectLater(state.write({'queued': 2}), throwsA(_cleared));
      final clear = state.clear();
      final blocked = expectLater(
        state.write({'blocked': 3}),
        throwsA(_cleared),
      );
      release.complete();
      await Future.wait([inFlight, old, clear, blocked]);
      expect(state.keys, isEmpty);
      expect(backend.writes, [
        {'first': 1},
      ]);
      await removal.future;
      expect(events, [
        {'first'},
        {'first', 'old'},
      ]);
      await state.write({'new': 4});
      expect(state.read('new'), 4);
    },
  );

  test('AC-G5a-failure blocks updates until a successful retry', () async {
    final backend = ControlledGlobalState({'old': true});
    addTearDown(backend.source.close);
    backend.beforeClear = () => Future<void>.error(StateError('clear failed'));
    bootGlobalState(backend);
    final state = Engine.globalState;
    await expectLater(state.clear(), throwsStateError);
    expect(state.read('old'), true);
    await expectLater(state.write({'forbidden': 1}), throwsA(_cleared));
    backend.beforeClear = null;
    await state.clear();
    await state.write({'allowed': 2});
    expect(state.keys, ['allowed']);
  });
  test(
    'AC-G14 reset detaches the old source and invalidates queued writes',
    () async {
      final oldBackend = ControlledGlobalState({'previous': 1})
        ..holdEvents = true;
      addTearDown(oldBackend.source.close);
      final started = Completer<void>();
      final release = Completer<void>();
      oldBackend.beforeWrite = () {
        started.complete();
        return release.future;
      };
      bootGlobalState(oldBackend, root: 'shared');
      final old = Engine.globalState;
      final inFlight = old.write({'running': true});
      await started.future;
      final pending = expectLater(
        old.write({'queued': true}),
        throwsStateError,
      );
      expect(oldBackend.source.hasListener, isTrue);

      resetEngineForTest();
      expect(oldBackend.source.hasListener, isFalse);
      expect(LanguageCatalog.fromRegistries().globalStateRoot, 'global');
      final nextBackend = ControlledGlobalState({'current': 2});
      addTearDown(nextBackend.source.close);
      bootGlobalState(nextBackend, root: 'currentState');
      final next = Engine.globalState;
      expect(next, isNot(same(old)));
      final notifications = <Set<String>>[];
      addTearDown(next.changes.listen(notifications.add).cancel);
      release.complete();
      await inFlight;
      await pending;
      oldBackend.publish();
      expect(old.keys, isEmpty);
      expect(next.keys, ['current']);
      expect(next.read('current'), 2);
      expect(notifications, isEmpty);
      expect(LanguageCatalog.fromRegistries().globalStateRoot, 'currentState');
    },
  );

  test(
    'AC-S4a-index global delivery deduplicates overlapping active subscriptions',
    () async {
      final backend = ControlledGlobalState({'a': 0, 'b': 0, 'unrelated': 0});
      addTearDown(backend.source.close);
      bootGlobalState(backend);
      final env = GlobalEnvironment('global', parent: null);
      final watchBoth = env.observe(
        DependencyPaths([
          ['global', 'a'],
          ['global', 'b'],
        ]),
        {'global'},
      )!;
      final watchA = env.observe(
        DependencyPaths([
          ['global', 'a'],
        ]),
        {'global'},
      )!;
      final watchOther = env.observe(
        DependencyPaths([
          ['global', 'unrelated'],
        ]),
        {'global'},
      )!;
      final called = <String>[];
      void removed() => called.add('removed');
      watchBoth.addListener(() {
        called.add('both');
        watchA.removeListener(removed);
      });
      watchA.addListener(removed);
      watchOther.addListener(() => called.add('other'));
      await Engine.globalState.write({'a': 1, 'b': 1});
      expect(called, ['both']);
    },
  );
}

final _cleared = isA<CommandFailure>().having(
  (error) => error.code,
  'code',
  'GLOBAL_STATE_CLEARED',
);
