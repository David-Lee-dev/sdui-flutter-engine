import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compiler/template_compiler.dart';
import 'package:sdui_engine/src/compile/invalid_template_exception.dart';
import 'package:sdui_engine/src/compile/template_parser.dart';
import 'package:sdui_engine/src/compile/template_validator.dart';

void _compile(Map<String, Object?> node, {bool requires = true}) {
  final result = TemplateCompiler.buildRoot(
    TemplateParser.buildUiTree({
      if (requires) '_requires': ['animated_text_v1'],
      '_type': 'column',
      '_scope': {
        '_state': {'step': 0, 'kind': 'rise'},
      },
      '_children': [node],
    }),
  );
  TemplateValidator.validate(result.directive, {});
}

Matcher _fails(String message) => throwsA(
  isA<InvalidTemplateException>().having(
    (e) => e.message,
    'message',
    contains(message),
  ),
);

const _effects = [
  'rise',
  'fade',
  'blur',
  'pop',
  'typewriter',
  'scramble',
  'split_flap',
  'wave',
  'highlight',
  'mask',
];

Map<String, Object?> _node(Object? effect) => {
  '_type': 'animated_text',
  'value': 'hello',
  'effect': ?effect,
};

void main() {
  group('animated_text_v1 gate', () {
    test('animated_text without the capability is a compile error', () {
      expect(
        () => _compile(_node({'type': 'rise'}), requires: false),
        _fails('"animated_text" needs "animated_text_v1" in "_requires"'),
      );
    });

    test('animated_text with the capability compiles', () {
      expect(() => _compile(_node({'type': 'rise'})), returnsNormally);
    });
  });

  group('effect.type', () {
    test('an unknown literal effect type is a validation error', () {
      expect(
        () => _compile(_node({'type': 'explode'})),
        _fails('unknown animated_text effect "explode"'),
      );
    });

    test('a literal effect without a type is a validation error', () {
      expect(
        () => _compile(_node({'unit': 'word'})),
        _fails('"effect" needs a "type"'),
      );
    });

    test('each of the ten effect types is accepted', () {
      for (final type in _effects) {
        expect(
          () => _compile(_node({'type': type})),
          returnsNormally,
          reason: type,
        );
      }
    });

    test('a bound effect type and a missing effect are not checked', () {
      expect(() => _compile(_node({'type': r'${kind}'})), returnsNormally);
      expect(() => _compile(_node(null)), returnsNormally);
    });
  });
}
