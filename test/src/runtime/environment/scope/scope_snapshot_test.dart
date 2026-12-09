import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/ir/expression.dart';
import 'package:sdui_engine/src/contract/json_value.dart';
import 'package:sdui_engine/src/runtime/environment/scope/scope_store.dart';

void main() {
  group('ScopeStore seed and commit', () {
    group('seed / read', () {
      test('seed 값을 읽는다', () {
        final s = ScopeStore(const {'count': 0, 'name': 'kim'});
        expect(s.read('count'), 0);
        expect(s.read('name'), 'kim');
      });

      test('결측 키와 선언된 null을 구분한다', () {
        final s = ScopeStore(const {'n': null});
        expect(s.contains('n'), isTrue);
        expect(s.read('n'), isNull);
        expect(s.contains('missing'), isFalse);
        expect(s.read('missing'), isNull);
      });

      test('seed 값은 정규화돼 불변이다', () {
        final s = ScopeStore({
          'items': <Object?>[1, 2],
        });
        expect(() => (s.read('items') as List).add(3), throwsUnsupportedError);
      });

      test('키 집합을 노출한다', () {
        final s = ScopeStore(const {'a': 1, 'b': 2});
        expect(s.keys.toSet(), {'a', 'b'});
      });
    });

    group('commit', () {
      test(
        'commit updates only the touched value and retains key identity',
        () {
          final store = ScopeStore({
            'a': 1,
            'b': [2],
          });
          final old = store.read('b');
          final keys = store.keys;
          store.commit({'a': 9});

          expect(store.read('a'), 9);
          expect(store.read('b'), same(old));
          expect(store.keys, same(keys));
          expect(() => keys.add('c'), throwsUnsupportedError);
        },
      );

      test('여러 키를 한 번에 적용', () {
        final s0 = ScopeStore(const {
          'loading': true,
          'data': null,
          'error': null,
        });
        s0.commit(const {'loading': false, 'data': 'ok'});
        expect(s0.read('loading'), false);
        expect(s0.read('data'), 'ok');
        expect(s0.read('error'), isNull);
      });

      test('empty commit retains stored identity without notifying', () {
        final store = ScopeStore({
          'a': [1],
        });
        final before = store.read('a');
        var calls = 0;
        store
            .subscribePaths(DependencyPaths.fromRoots({'a'}))
            .addListener(() => calls++);
        store.commit(const {});
        expect(store.read('a'), same(before));
        expect(calls, 0);
      });

      test('결과도 불변', () {
        final s0 = ScopeStore(const {'a': 1});
        s0.commit({
          'a': JsonValue.normalize(<Object?>[1]),
        });
        expect(() => (s0.read('a') as List).add(2), throwsUnsupportedError);
      });
    });
  });
}
