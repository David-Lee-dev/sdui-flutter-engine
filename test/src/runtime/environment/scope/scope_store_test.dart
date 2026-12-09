import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import 'package:sdui_engine/src/runtime/environment/scope/commit_scheduler.dart';
import 'package:sdui_engine/src/runtime/environment/scope/scope_store.dart';

/// 전달을 붙잡아두는(즉시 flush 안 하는) 테스트 스케줄러 — `immediate` 우회를 관찰하기 위해.
class _HoldingScheduler implements CommitScheduler {
  void Function(Set<String>)? _held;
  Set<String>? _keys;

  @override
  void schedule(Set<String> changedKeys, void Function(Set<String>) flush) {
    _keys = changedKeys;
    _held = flush;
  }

  void release() => _held?.call(_keys!);

  @override
  void dispose() {}
}

void main() {
  group('ScopeStore', () {
    group('commit', () {
      test('다중키 커밋이 값들을 함께 발행한다', () {
        final store = ScopeStore({
          'loading': true,
          'data': null,
          'error': null,
        });
        store.commit({'loading': false, 'data': 'ok'});
        expect(store.read('loading'), false);
        expect(store.read('data'), 'ok');
        expect(store.read('error'), isNull);
      });

      test('AC-S1a: a listener sees the entire commit', () {
        final store = ScopeStore({
          'a': 1,
          'b': 2,
          'untouched': [3],
        });
        final untouched = store.read('untouched');
        final observed = <Object?>[];
        store.subscribePaths(DependencyPaths.fromRoots({'a'})).addListener(() {
          observed.addAll([store.read('a'), store.read('b')]);
        });
        store.commit({'a': 4, 'b': 5});
        expect(observed, [4, 5]);
        expect(store.read('untouched'), same(untouched));
      });

      test('미선언 키면 StateError, 전체 미커밋', () {
        final store = ScopeStore({'a': 1});
        expect(() => store.commit({'a': 2, 'nope': 9}), throwsStateError);
        expect(store.read('a'), 1); // a도 안 바뀐다(전체 abort)
      });

      test('비유한 double 값이면 throw, 전체 미커밋', () {
        final store = ScopeStore({'a': 1, 'b': 2});
        expect(
          () => store.commit({'a': 5, 'b': double.nan}),
          throwsArgumentError,
        );
        expect(store.read('a'), 1);
      });

      test('AC-S3: equal maps retain the stored object and do not notify', () {
        final store = ScopeStore({
          'a': {'x': 1, 'y': 2},
        });
        final before = store.read('a');
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a'}))
            .addListener(() => calls++);
        store.commit({
          'a': {'y': 2, 'x': 1},
        });
        expect(store.read('a'), same(before));
        expect(calls, 0);
      });

      test('AC-S2a: only engine-normalized containers reuse identity', () {
        final store = ScopeStore({
          'first': {'value': 1},
          'second': null,
        });
        final first = store.read('first');
        store.commit({'second': first});
        expect(store.read('second'), same(first));

        final backing = <String, Object?>{'value': 2};
        store.commit({'second': UnmodifiableMapView(backing)});
        backing['value'] = 3;
        expect(store.read('second'), {'value': 2});
      });

      test('원본 컬렉션을 나중에 바꿔도 read에 안 샌다', () {
        final store = ScopeStore({'items': <Object?>[]});
        final input = <Object?>[1, 2];
        store.commit({'items': input});
        input.add(3);
        expect((store.read('items') as List), [1, 2]);
      });

      test('read로 받은 컬렉션은 불변', () {
        final store = ScopeStore({
          'items': <Object?>[1],
        });
        expect(
          () => (store.read('items') as List).add(2),
          throwsUnsupportedError,
        );
      });

      test('dispose 뒤 커밋은 조용히 드롭', () {
        final store = ScopeStore({'a': 1});
        store.dispose();
        expect(() => store.commit({'a': 2}), returnsNormally);
      });
    });

    group('subscribe / 전달', () {
      test('{a} 구독자는 {b} 커밋에 안 깨어난다', () {
        final store = ScopeStore({'a': 1, 'b': 2});
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a'}))
            .addListener(() => calls++);
        store.commit({'b': 9});
        expect(calls, 0);
      });

      test('{a} 구독자는 {a} 커밋에 한 번 깨어난다', () {
        final store = ScopeStore({'a': 1, 'b': 2});
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a'}))
            .addListener(() => calls++);
        store.commit({'a': 9});
        expect(calls, 1);
      });

      test('{a,b} 구독자는 다중키 커밋에도 정확히 1회', () {
        final store = ScopeStore({'a': 1, 'b': 2});
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a', 'b'}))
            .addListener(() => calls++);
        store.commit({'a': 9, 'b': 8});
        expect(calls, 1);
      });

      test('두 독립 구독이 각자 해당될 때 1회씩', () {
        final store = ScopeStore({'a': 1, 'b': 2});
        var aCalls = 0, bCalls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a'}))
            .addListener(() => aCalls++);
        store
            .subscribePaths(DependencyPaths.fromRoots({'b'}))
            .addListener(() => bCalls++);
        store.commit({'a': 9});
        expect(aCalls, 1);
        expect(bCalls, 0);
      });

      test('AC-S4a-index: delivery uses the active matching snapshot', () {
        final store = ScopeStore({'a': 1, 'b': 2, 'c': 3});
        final calls = <String>[];
        late final KeySubscription removed;
        void onRemoved() => calls.add('removed');
        store.subscribePaths(DependencyPaths.fromRoots({'a', 'b'})).addListener(
          () {
            calls.add('both');
            removed.removeListener(onRemoved);
            store
                .subscribePaths(DependencyPaths.fromRoots({'a'}))
                .addListener(() => calls.add('new'));
          },
        );
        removed = store.subscribePaths(DependencyPaths.fromRoots({'b'}))
          ..addListener(onRemoved);
        store
            .subscribePaths(DependencyPaths.fromRoots({'c'}))
            .addListener(() => calls.add('unrelated'));

        store.commit({'a': 4, 'b': 5});
        expect(calls, ['both']);
      });

      test('no-op 커밋은 통지 없음', () {
        final store = ScopeStore({'a': 1});
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a'}))
            .addListener(() => calls++);
        store.commit({'a': 1}); // 같은 값
        expect(calls, 0);
      });
    });

    group('immediate 플래그', () {
      test('기본은 스케줄러 경유(붙잡히면 통지 안 옴), immediate는 즉시 통지', () {
        final scheduler = _HoldingScheduler();
        final store = ScopeStore({'a': 1, 'b': 2}, scheduler: scheduler);
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a', 'b'}))
            .addListener(() => calls++);

        store.commit({'a': 9}); // 스케줄러가 붙잡음
        expect(calls, 0);
        scheduler.release();
        expect(calls, 1);

        store.commit({'b': 8}, immediate: true); // 우회 → 즉시
        expect(calls, 2);
      });
    });
  });
}
