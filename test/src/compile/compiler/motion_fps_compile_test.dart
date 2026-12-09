import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/compile/compiler/template_compiler.dart';
import 'package:sdui_engine/src/compile/template_parser.dart';
import 'package:sdui_engine/src/ir/model/directive/_base.dart';

Directive _compile(Map<String, Object?> template) =>
    TemplateCompiler.buildRoot(TemplateParser.buildUiTree(template)).directive;

MorphDirective _morph(Map<String, Object?> morph) =>
    _compile({'_type': 'text', 'value': r'${n}', '_morph': morph})
        as MorphDirective;

void main() {
  group('_morph _fps', () {
    test('C1: _fps 값을 directive에 싣는다', () {
      final m = _morph({'_to': 1, '_as': 'n', '_fps': 30});
      expect(m.fps, 30);
      expect(m.durationMs, 400);
    });

    test('C2: _fps가 없으면 null(화면 주사율)', () {
      expect(_morph({'_to': 1, '_as': 'n'}).fps, isNull);
    });

    test('C3: 지원하지 않는 _fps도 컴파일 오류가 아니고 값은 런타임이 판정한다', () {
      for (final bad in <Object?>[24, 'x', 240]) {
        final m = _morph({'_to': 1, '_as': 'n', '_fps': bad, '_duration': 200});
        expect(m.fps, bad, reason: '$bad');
        expect(m.durationMs, 200, reason: '$bad');
      }
    });

    test('C4: _spring과 함께 써도 spring은 그대로 남는다', () {
      final m = _morph({
        '_to': 1,
        '_as': 'n',
        '_spring': 'spatial_default',
        '_fps': 30,
      });
      expect(m.spring, isNotNull);
    });
  });

  test('C5: motion_fps_v1은 _requires에 선언할 수 있다', () {
    expect(TemplateCompiler.knownFeatures, contains('motion_fps_v1'));
    expect(
      () => _compile({
        '_requires': ['motion_fps_v1'],
        '_type': 'text',
        'value': 'a',
        '_motion': {'type': 'fade', 'repeat': true, 'fps': 15},
      }),
      returnsNormally,
    );
  });

  test('C6: _motion 항목의 fps는 모션 인자로 전달된다', () {
    final node =
        _compile({
              '_type': 'text',
              'value': 'a',
              '_motion': {'type': 'fade', 'fps': 30},
            })
            as PlainDirective;
    expect(node.motions.single.params['fps'], 30);
  });
}
