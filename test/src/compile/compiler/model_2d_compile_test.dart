import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compiler/template_compiler.dart';
import 'package:sdui_engine/src/compile/invalid_template_exception.dart';
import 'package:sdui_engine/src/compile/template_parser.dart';
import 'package:sdui_engine/src/compile/template_validator.dart';

void _compile(Map<String, Object?> node, {bool requires = true}) {
  final result = TemplateCompiler.buildRoot(
    TemplateParser.buildUiTree({
      if (requires) '_requires': ['model_2d_sprite_v1'],
      '_type': 'column',
      '_scope': {
        '_state': {'clip': 'pull', 'taps': 0},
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

const _node = <String, Object?>{
  '_type': 'model_2d',
  'format': 'sprite',
  'src': '/assets/radish.json',
  'animation': r'${clip}',
  'animation_trigger': r'${taps}',
  'width': 211,
  'height': 211,
};

void main() {
  group('model_2d_sprite_v1 gate', () {
    test('model_2d without the capability is a compile error', () {
      expect(
        () => _compile(_node, requires: false),
        _fails('"model_2d" needs "model_2d_sprite_v1" in "_requires"'),
      );
    });

    test('model_2d with the capability compiles', () {
      expect(TemplateCompiler.knownFeatures, contains('model_2d_sprite_v1'));
      expect(() => _compile(_node), returnsNormally);
    });
  });

  group('model_2d inline definitions', () {
    test(
      'a literal inline definition is a compile error, with or without src',
      () {
        for (final key in [
          'images',
          'frames',
          'bones',
          'joints',
          'layers',
          'mesh',
          'animations',
        ]) {
          expect(
            () => _compile({..._node, key: const <Object?>[]}),
            _fails('"model_2d" defines "$key" inline'),
            reason: key,
          );
          final inlineOnly = Map.of(_node)..remove('src');
          expect(
            () => _compile({...inlineOnly, key: const <Object?>[]}),
            _fails('"model_2d" defines "$key" inline'),
            reason: key,
          );
        }
      },
    );
  });
}
