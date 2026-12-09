import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/primitive/tab_bar_view_widget.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';

/// [TabBarView]는 [DefaultTabController] 조상과 자식 수 = length가 필요하다.
Future<void> _pump(
  WidgetTester tester,
  Map<String, Object?> props, {
  List<Widget> children = const [],
}) => tester.pumpWidget(
  MaterialApp(
    home: DefaultTabController(
      length: children.length,
      child: EngineMetrics(
        scale: 1.0,
        child: Builder(
          builder: (context) =>
              TabBarViewWidget.build(context, props, children),
        ),
      ),
    ),
  ),
);

Future<void> _switchTo(WidgetTester tester, int index) async {
  final context = tester.element(find.byType(TabBarView));
  DefaultTabController.of(context).animateTo(index);
  await tester.pumpAndSettle();
}

class _CounterPage extends StatefulWidget {
  const _CounterPage();

  @override
  State<_CounterPage> createState() => _CounterPageState();
}

class _CounterPageState extends State<_CounterPage> {
  final _scroll = ScrollController(keepScrollOffset: false);
  int _count = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        GestureDetector(
          onTap: () => setState(() => _count++),
          child: Text('Count: $_count'),
        ),
        Expanded(
          child: ListView(
            controller: _scroll,
            children: const [SizedBox(height: 2000)],
          ),
        ),
      ],
    );
  }
}

void main() {
  group('TabBarViewWidget', () {
    group('build', () {
      testWidgets('탭당 자식을 받아 선택된 탭을 보인다', (tester) async {
        await _pump(
          tester,
          const {},
          children: [const Text('탭0'), const Text('탭1')],
        );
        expect(
          tester.widget<TabBarView>(find.byType(TabBarView)).children.length,
          2,
        );
        expect(find.text('탭0'), findsOneWidget);
      });

      testWidgets('disposes the first page by default', (tester) async {
        await _pump(
          tester,
          const {},
          children: const [_CounterPage(), Text('Second page')],
        );
        final firstPage = tester.state(find.byType(_CounterPage));

        await _switchTo(tester, 1);

        expect(find.text('Second page'), findsOneWidget);
        expect(firstPage.mounted, isFalse);
      });

      testWidgets('keep_alive preserves the counter and scroll offset', (
        tester,
      ) async {
        await _pump(
          tester,
          const {'keep_alive': true},
          children: const [_CounterPage(), Text('Second page')],
        );
        await tester.tap(find.text('Count: 0'));
        final list = find.byType(ListView);
        await tester.drag(list, const Offset(0, -200));
        await tester.pumpAndSettle();
        final offset = tester.widget<ListView>(list).controller!.offset;
        expect(offset, greaterThan(0));
        expect(find.text('Count: 1'), findsOneWidget);

        await _switchTo(tester, 1);
        expect(find.text('Second page'), findsOneWidget);
        await _switchTo(tester, 0);

        expect(find.text('Count: 1'), findsOneWidget);
        expect(tester.widget<ListView>(list).controller!.offset, offset);
      });
    });
  });
}
