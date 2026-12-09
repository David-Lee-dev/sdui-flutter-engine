import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compile.dart';
import 'package:sdui_engine/src/compile/invalid_template_exception.dart';
import 'package:sdui_engine/src/compile/schema/builtin_language.dart';
import 'package:sdui_engine/src/compile/schema/language_catalog.dart';

void main() {
  test('compile consumes the root feature list once', () {
    final requires = _FeatureList(['global_state_v1', 'state_path_v1']);
    final compiled = Compile.build({
      '_requires': requires,
      '_type': 'text',
      'value': r'${global.wallet}',
    }, const {});
    expect(compiled.features, {'global_state_v1', 'state_path_v1'});
    expect(compiled.globalStateRoot, 'global');
    expect(requires.iterations, 1);
  });

  test('AC-G7 global root cannot be shadowed or bound for write-back', () {
    final text = {'_type': 'text', 'value': 'label'};
    Map<String, Object?> wrap(Map<String, Object?> props) => {
      ...text,
      ...props,
    };
    final cases = <Map<String, Object?>>[
      wrap({
        '_scope': {
          '_state': {'global': 0},
        },
      }),
      wrap({
        '_loop': {'_in': r'${rows}', '_as': 'global', '_key': r'${global.id}'},
      }),
      wrap({
        '_loop': {'_in': r'${rows}', '_index': 'global', '_key': r'${item.id}'},
      }),
      wrap({
        '_loop': {'_in': r'${global}', '_key': r'${item.id}'},
      }),
      wrap({
        '_loop': {
          '_in': r'${rows}',
          '_key': r'${item.id}',
          '_wrap': {'_type': 'reorderable', 'bind': 'global.wallet'},
        },
      }),
      wrap({
        '_morph': {'_as': 'global', '_to': 1},
      }),
      wrap({
        '_morph': {'_as': 'n', '_velocity': 'global', '_to': 1},
      }),
      wrap({
        '_scope': {
          '_action': {
            'go': {'_type': 'set', 'global.key': 1},
          },
        },
        '_on': {
          'tap': {'do': 'go', 'pressed_as': 'global'},
        },
      }),
      {
        '_type': 'layout_builder',
        '_provides': ['global'],
        '_child': text,
      },
      wrap({'value': r'${len([global.id for global in rows])}'}),
      {'_type': 'text_field', 'bind': 'global.wallet'},
    ];
    final gated = ['global_state_v1', 'press_v1', 'layout_builder_v1'];
    for (final candidate in cases) {
      expect(
        () => Compile.build({...candidate, '_requires': gated}, {'rows'}),
        throwsA(
          isA<InvalidTemplateException>().having(
            (e) => e.message,
            'message',
            contains('global'),
          ),
        ),
        reason: '$candidate',
      );
    }
    final defaultItem = wrap({
      '_loop': {'_in': r'${rows}', '_key': r'${item.id}'},
    });
    final catalog = LanguageCatalog(
      widgets: BuiltinLanguage.widgets,
      commands: BuiltinLanguage.commands,
      globalStateRoot: 'item',
    );
    expect(
      () => Compile.build(
        {...defaultItem, '_requires': gated},
        {'rows'},
        catalog: catalog,
      ),
      throwsA(isA<InvalidTemplateException>()),
    );
    expect(
      () => Compile.build(defaultItem, {'rows'}, catalog: catalog),
      returnsNormally,
    );
    expect(() => Compile.build(cases.first, const {}), returnsNormally);
  });

  test('ungated handler validation reports the legacy scope path', () {
    expect(
      () => Compile.build({
        '_type': 'text',
        'value': 'mount',
        '_scope': {
          '_state': {'local': 0},
          '_action': {
            'go': {
              '_type': 'set',
              'local': 1,
              '_then': {'_type': 'set', 'missing': 2},
            },
          },
        },
      }, const {}),
      throwsA(
        isA<InvalidTemplateException>().having(
          (error) => error.path,
          'path',
          'root',
        ),
      ),
    );
  });

  test('AC-G9 detects gated set syntax inside nested dismiss flows', () {
    Map<String, Object?> template(List<String> requires, String key) => {
      '_type': 'text',
      'value': 'mount',
      '_requires': requires,
      '_scope': {
        '_state': {'local': {}},
        '_lifecycle': [
          {'on': 'mount', 'action': 'go'},
        ],
        '_action': {
          'go': {
            '_type': 'modal',
            '_dismiss': {
              '_type': 'modal',
              '_then': {'_type': 'set', '_background': true, key: 1},
            },
          },
        },
      },
    };

    for (final (gates, key) in [
      (<String>[], 'local.path'),
      (['global_state_v1'], 'global.wallet.field'),
      (['state_path_v1'], 'local..bad'),
    ]) {
      expect(
        () => Compile.build(template(gates, key), const {}),
        throwsA(
          isA<InvalidTemplateException>().having(
            (e) => e.message,
            'message',
            contains(key),
          ),
        ),
      );
    }
    expect(
      () => Compile.build(template([], 'legacyUnknown'), const {}),
      returnsNormally,
    );
    expect(
      () => Compile.build(template([], 'flat.key'), {'flat.key'}),
      returnsNormally,
    );
  });
}

final class _FeatureList extends ListBase<String> {
  _FeatureList(this._values);

  final List<String> _values;
  int iterations = 0;

  @override
  Iterator<String> get iterator {
    iterations++;
    return _values.iterator;
  }

  @override
  bool contains(Object? element) => _values.contains(element);

  @override
  int get length => _values.length;

  @override
  set length(int value) => _values.length = value;

  @override
  String operator [](int index) => _values[index];

  @override
  void operator []=(int index, String value) => _values[index] = value;
}
