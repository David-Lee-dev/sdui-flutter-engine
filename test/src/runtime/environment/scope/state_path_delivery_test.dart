import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import 'package:sdui_engine/src/runtime/environment/scope/commit_scheduler.dart';
import 'package:sdui_engine/src/runtime/environment/scope/scope_environment.dart';
import 'package:sdui_engine/src/runtime/environment/scope/scope_store.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';

void main() {
  test('AC-P1a static traversal and computed targets', () {
    final paths = Expression.compile(
      "f(a.b.c, a['b'].c, a['x.y'], a.x.y, a.h[k][j].c, "
      "q.rows[0].v, (left.x ?? right.y)[z].m, w, w.x)",
    ).paths.segments;
    expect(
      paths,
      unorderedEquals([
        ['a', 'b', 'c'],
        ['a', 'x.y'],
        ['a', 'x', 'y'],
        ['a', 'h'],
        ['k'],
        ['j'],
        ['q', 'rows'],
        ['left', 'x'],
        ['right', 'y'],
        ['z'],
        ['w'],
      ]),
    );
  });

  test('AC-P1b source uses outer comprehension binding', () {
    final paths = Expression.compile(
      '[item.name + suffix for item in item.rows if item.ok and flags.ready]',
    ).paths.segments;
    expect(
      paths,
      unorderedEquals([
        ['item', 'rows'],
        ['suffix'],
        ['flags', 'ready'],
      ]),
    );
  });

  testWidgets('AC-P3 a mounted scope rebinds to its new owner', (tester) async {
    final old = ScopeEnvironment({
      'a': {'b': 1},
    })..pathObservation = true;
    final next = ScopeEnvironment({
      'a': {'b': 2},
    })..pathObservation = true;
    addTearDown(old.dispose);
    addTearDown(next.dispose);
    final scopeKey = GlobalKey<ScopeState>();
    final reads = <Object?>[];
    final paths = DependencyPaths([
      ['a', 'b'],
    ]);
    final child = Scope.ofState(
      const {},
      key: scopeKey,
      child: Builder(
        builder: (context) {
          final env = Scope.envOf(context)!;
          return ListenableBuilder(
            listenable: env.listenPaths(paths)!,
            builder: (_, _) {
              reads.add((env.parent!.read('a')! as Map)['b']);
              return const SizedBox.shrink();
            },
          );
        },
      ),
    );
    await tester.pumpWidget(Scope.provideEnv(env: old, child: child));
    final state = scopeKey.currentState;
    expect(reads, [1]);
    await tester.pumpWidget(Scope.provideEnv(env: next, child: child));
    expect(scopeKey.currentState, same(state));
    expect(reads, [1, 2]);
    old.set('a', {'b': 3});
    await tester.pump();
    expect(reads, [1, 2]);
    next.set('a', {'b': 3});
    await tester.pump();
    expect(reads, [1, 2, 3]);
  });

  test('AC-P4a prefixes, equal replacements, membership and atomic lists', () {
    final store = ScopeStore({
      'a': {
        'b': 1,
        'c': 2,
        'rows': [
          {'id': 1},
        ],
      },
    });
    final calls = <String>[];
    for (final key in ['b', 'c', 'absent']) {
      store
          .subscribePaths(
            DependencyPaths([
              ['a', key],
            ]),
          )
          .addListener(() => calls.add(key));
    }
    store
        .subscribePaths(DependencyPaths.fromRoots({'a'}))
        .addListener(() => calls.add('parent'));
    store
        .subscribePaths(Expression.compile('a.rows[0].id').paths)
        .addListener(() => calls.add('row'));
    final next = {
      'a': {
        'b': 4,
        'c': 2,
        'absent': null,
        'rows': [
          {'id': 2},
        ],
      },
    };
    store.commit(next);
    expect(calls, ['b', 'absent', 'parent', 'row']);
    store.commit(next);
    expect(calls, hasLength(4));
  });

  testWidgets('AC-P4b and AC-P5 capped changes and coalesced delivery', (
    tester,
  ) async {
    final scheduler = FlutterCommitScheduler();
    final leaf = List.generate(9, (i) => 'level$i');
    Map<String, Object?> deep(int value) {
      Object nested = {'changed': value, 'stable': true};
      for (final part in leaf.reversed) {
        nested = {part: nested};
      }
      return nested as Map<String, Object?>;
    }

    Map<String, Object?> wide(int value) => {
      for (var i = 0; i < 33; i++) 'key$i': value,
      'stable': true,
    };
    final store = ScopeStore({
      'd': deep(0),
      'w': wide(0),
      'a': {'b': 0, 'c': 0, 'stable': true},
    }, scheduler: scheduler);
    addTearDown(store.dispose);
    final calls = <String>[];
    void listen(String name, List<List<String>> paths) {
      store
          .subscribePaths(DependencyPaths(paths))
          .addListener(() => calls.add(name));
    }

    listen('deep', [
      ['d', ...leaf, 'stable'],
    ]);
    listen('wide', [
      ['w', 'stable'],
    ]);
    listen('siblings', [
      ['a', 'b'],
      ['a', 'c'],
    ]);
    listen('unrelated', [
      ['a', 'stable'],
    ]);
    await tester.pumpWidget(
      Builder(
        builder: (_) {
          store.commit({
            'd': deep(1),
            'w': wide(1),
            'a': {'b': 1, 'c': 0, 'stable': true},
          });
          store.commit({
            'a': {'b': 1, 'c': 1, 'stable': true},
          });
          listen('late', [
            ['a', 'c'],
          ]);
          expect((store.read('a')! as Map)['c'], 1);
          expect(calls, isEmpty);
          return const SizedBox.shrink();
        },
      ),
    );
    expect(calls.where((name) => name != 'late'), ['deep', 'wide', 'siblings']);
    expect(calls.where((name) => name == 'late').length, lessThanOrEqualTo(1));
  });
}
