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

  testWidgets('V7: 안쪽 viewport가 잘라 낸 뒤 바깥 viewport에 남는 곳이 없으면 보이지 않는다', (
    tester,
  ) async {
    // Outer viewport y 0–100; inner viewport at y 150–250; the box spans
    // y 50–300. Each viewport overlaps the box, but the part the inner one
    // shows (150–250) lies outside the outer one.
    const key = Key('box');
    final inner = ScrollController();
    addTearDown(inner.dispose);
    Widget nested(double top) => Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 100,
          height: 100,
          child: SingleChildScrollView(
            child: Column(
              children: [
                SizedBox(height: top),
                SizedBox(
                  height: 100,
                  child: SingleChildScrollView(
                    controller: inner,
                    child: const Column(
                      children: [
                        SizedBox(key: key, width: 100, height: 250),
                        SizedBox(height: 1000),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2000),
              ],
            ),
          ),
        ),
      ),
    );
    bool visible() {
      final element = tester.element(find.byKey(key));
      return isVisibleInViewports(
        element.findRenderObject(),
        findAncestorScrollables(element),
      );
    }

    await tester.pumpWidget(nested(0));
    expect(visible(), isTrue);

    await tester.pumpWidget(nested(150));
    inner.jumpTo(100);
    await tester.pump();
    expect(visible(), isFalse);
  });
}
