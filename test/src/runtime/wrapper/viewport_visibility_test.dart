import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/wrapper/viewport_visibility.dart';

/// Visibility of a slot in every ancestor viewport (spec motion-frame-clock
/// R6).

/// An inner 100 px scroll view holding a sliver keyed [key], [top] px down
/// an outer 300 px scroll view.
Widget _nested(Key key, {required double top}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: 100,
      height: 300,
      child: SingleChildScrollView(
        child: Column(
          children: [
            SizedBox(height: top),
            SizedBox(
              height: 100,
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    key: key,
                    child: const SizedBox(height: 50),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2000),
          ],
        ),
      ),
    ),
  ),
);

bool _visible(WidgetTester tester, Key key) {
  final element = tester.element(find.byKey(key));
  final sliver = element.findRenderObject();
  expect(sliver, isA<RenderSliver>());
  return isVisibleInViewports(sliver, findAncestorScrollables(element));
}

void main() {
  testWidgets('V6: 안쪽 viewport에 보이는 sliver도 바깥 viewport 밖이면 보이지 않는다', (
    tester,
  ) async {
    const key = Key('sliver');
    await tester.pumpWidget(_nested(key, top: 0));
    expect(_visible(tester, key), isTrue);

    await tester.pumpWidget(_nested(key, top: 1000));
    expect(_visible(tester, key), isFalse);
  });
}
