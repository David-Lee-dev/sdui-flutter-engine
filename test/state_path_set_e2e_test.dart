import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compile.dart';
import 'package:sdui_engine/src/compile/invalid_template_exception.dart';
import 'package:sdui_engine/src/runtime/driver/_base.dart';
import 'package:sdui_engine/src/runtime/driver/set_driver.dart';
import 'package:sdui_engine/src/runtime/environment/scope/scope_environment.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';

import 'support/engine_harness.dart';

void main() {
  test('AC-P8b rejects overlapping, undeclared and ancestor-only writes', () {
    Map<String, Object?> template(
      Map<String, Object?> command, {
      bool nested = false,
    }) {
      final target = {
        '_type': 'text',
        'value': 'patch',
        '_scope': {
          '_state': {if (!nested) 'sections': <String, Object?>{}},
          '_action': {'patch': command},
        },
      };
      return nested
          ? {
              '_requires': ['state_path_v1'],
              '_type': 'column',
              '_scope': {
                '_state': {'sections': <String, Object?>{}},
              },
              '_children': [target],
            }
          : {
              '_requires': ['state_path_v1'],
              ...target,
            };
    }

    for (final (command, target, nested) in [
      ({'_type': 'set', 'sections': {}, 'sections.x': 1}, 'sections.x', false),
      (
        {'_type': 'set', 'sections.x': 1, 'sections.x.y': 2},
        'sections.x.y',
        false,
      ),
      ({'_type': 'set', 'missing.x': 1}, 'missing.x', false),
      ({'_type': 'set', 'sections.x': 1}, 'sections.x', true),
    ]) {
      expect(
        () => Compile.build(template(command, nested: nested), const {}),
        throwsA(
          isA<InvalidTemplateException>().having(
            (error) => error.toString(),
            'diagnostic',
            contains(target),
          ),
        ),
      );
    }
  });

  testWidgets('AC-P8a dotted set creates absent maps and commits atomically', (
    tester,
  ) async {
    await pumpEngineTemplate(tester, {
      '_requires': ['state_path_v1'],
      '_type': 'column',
      '_scope': {
        '_state': {
          'sections': {'adjacent': 'kept'},
          'result': '',
        },
        '_action': {
          'patch': [
            {
              '_type': 'set',
              'sections.payback.total': 12,
              'sections.payback.optional': null,
              '_then': [
                {
                  '_type': 'set',
                  'result': r'''${sections.payback.total == 12 and
                      'optional' in sections.payback and
                      sections.payback.optional == null and
                      sections.adjacent == 'kept' and data == null
                      ? 'committed' : 'invalid'}''',
                },
              ],
            },
          ],
        },
      },
      '_children': [
        {
          '_type': 'text',
          'value': 'patch',
          '_on': {'tap': 'patch'},
        },
        {'_type': 'text', 'value': r'${result}'},
      ],
    });
    await tester.tap(find.text('patch'));
    await tester.pump();
    expect(find.text('committed'), findsOneWidget);
  });

  for (final conflicting in <Object?>[
    3,
    null,
    [1],
  ]) {
    testWidgets('AC-P8c conflict is atomic for ${conflicting.runtimeType}', (
      tester,
    ) async {
      await pumpEngineTemplate(
        tester,
        {
          '_requires': ['state_path_v1'],
          '_type': 'column',
          '_scope': {
            '_state': {
              'sections': {
                'payback': {'total': 1},
              },
              'other': 'original',
              'result': 'pending',
            },
            '_action': {
              'patch': {
                '_type': 'set',
                'other': 'changed',
                'sections.payback.total': 2,
                '_error': {
                  'STATE_PATH_CONFLICT': {'_type': 'set', 'result': 'conflict'},
                  '_': {'_type': 'set', 'result': 'uncoded'},
                },
              },
            },
          },
          '_children': [
            {
              '_type': 'text',
              'value': 'patch',
              '_on': {'tap': 'patch'},
            },
            {'_type': 'text', 'value': r'${other}'},
            {'_type': 'text', 'value': r'${result}'},
            {
              '_type': 'text',
              'value': r'${sections.payback.total ?? "untouched"}',
            },
          ],
        },
        rootData: {
          'sections': {'payback': conflicting},
        },
      );
      await tester.tap(find.text('patch'));
      await tester.pump();
      expect(find.text('conflict'), findsOneWidget);
      expect(find.text('original'), findsOneWidget);
      expect(find.text('untouched'), findsOneWidget);
    });
  }

  test('AC-P12 featureless targets keep flat key semantics', () async {
    expect(
      () => Compile.build(
        _singleWrite('sections.rows', [], enabled: false),
        const {},
      ),
      throwsA(isA<InvalidTemplateException>()),
    );
    final state = ScopeEnvironment({
      'sections.rows': 0,
      'sections': {'rows': 1},
    });
    final ctx = DriverContext(
      params: {'sections.rows': 2},
      state: state,
      isCancelled: () => false,
    );
    expect(await const SetDriver().run(ctx), isNull);
    expect(state.read('sections.rows'), 2);
    expect(state.read('sections'), {'rows': 1});
  });

  test('AC-P13 malformed write path segments are rejected', () {
    for (final key in [
      'sections.0',
      'sections..entry',
      'sections.entry[0]',
      r'sections.a\.b',
    ]) {
      expect(
        () => Compile.build(_singleWrite(key, 1), const {}),
        throwsA(
          isA<InvalidTemplateException>().having(
            (error) => error.message,
            'message',
            contains(key),
          ),
        ),
      );
    }
  });

  testWidgets('AC-P13 complete list replacement at a valid leaf', (
    tester,
  ) async {
    await pumpEngineTemplate(tester, _singleWrite('sections.rows', [1, 2]));
    await tester.tap(find.text('patch'));
    await tester.pump();
    final env = Scope.envOf(tester.element(find.text('patch')))!;
    expect(env.read('sections'), {
      'rows': [1, 2],
    });
  });

  testWidgets('AC-P14 dotted rootData spelling cannot shadow a path', (
    tester,
  ) async {
    final template = _singleWrite('sections.rows', [2])
      ..['value'] = r"${sections['literal.dot']}";
    await pumpEngineTemplate(
      tester,
      template,
      rootData: {
        'sections': {
          'rows': [1],
          'literal.dot': 'literal',
        },
        'sections.rows': 'flat',
      },
    );
    await tester.tap(find.text('literal'));
    await tester.pump();
    final env = Scope.envOf(tester.element(find.text('literal')))!;
    expect(env.read('sections'), {
      'rows': [2],
      'literal.dot': 'literal',
    });
    expect(env.read('sections.rows'), 'flat');
  });
}

Map<String, Object?> _singleWrite(
  String key,
  Object? value, {
  bool enabled = true,
}) => {
  if (enabled) '_requires': ['state_path_v1'],
  '_type': 'text',
  'value': 'patch',
  '_on': {'tap': 'patch'},
  '_scope': {
    '_state': {'sections': <String, Object?>{}},
    '_action': {
      'patch': {'_type': 'set', key: value},
    },
  },
};
