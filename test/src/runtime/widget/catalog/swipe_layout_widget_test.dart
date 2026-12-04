import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/engine_runner.dart';
import 'package:sdui_engine/src/runtime/util/engine_metrics.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/swipe_layout_widget.dart';
import 'package:sdui_engine/src/runtime/widget/catalog/custom/swipe_pane_widget.dart';
import 'package:sdui_engine/src/runtime/widget/contract/action_sink.dart';
import 'package:sdui_engine/src/runtime/widget/swipe/swipe_controller_scope.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';

class _FakeSink implements ActionSink {
  final List<(String, Object?)> calls = <(String, Object?)>[];

  @override
  void handle(String action, {Object? event, ActionInvocation? invocation}) =>
      calls.add((action, event));

  @override
  Future<void> handleAwaitable(
    String action, {
    Object? event,
    ActionInvocation? invocation,
  }) async => calls.add((action, event));
}

/// A pane so the layout has something to drive; irrelevant children otherwise.
Widget _pane(BuildContext context) => SwipePaneWidget.build(
  context,
  const {},
  const [Text('p0'), Text('p1'), Text('p2')],
);

Future<void> _pump(
  WidgetTester tester,
  Map<String, Object?> props, {
  ActionSink? dispatch,
}) => tester.pumpWidget(
  MaterialApp(
    home: EngineMetrics(
      scale: 1.0,
      child: Center(
        child: SizedBox(
          width: 400,
          height: 300,
          child: Builder(
            builder: (context) => SwipeLayoutWidget.build(
              context,
              props,
              const [Builder(builder: _pane)],
              dispatch,
            ),
          ),
        ),
      ),
    ),
  ),
);

/// Two stacked panes over the same layout, so a drag of the first can be
/// checked against the second.
Widget _twoPanes(BuildContext context) => Column(
  children: [
    for (final name in ['A', 'B'])
      SizedBox(
        height: 150,
        child: Builder(
          builder: (c) => SwipePaneWidget.build(c, const {}, [
            for (var i = 0; i < 3; i++) Text('$name$i'),
          ]),
        ),
      ),
  ],
);

Future<void> _pumpTwoPanes(
  WidgetTester tester,
  Map<String, Object?> props,
  ActionSink dispatch,
) => tester.pumpWidget(
  MaterialApp(
    home: EngineMetrics(
      scale: 1.0,
      child: Center(
        child: SizedBox(
          width: 400,
          height: 300,
          child: Builder(
            builder: (context) => SwipeLayoutWidget.build(
              context,
              props,
              const [Builder(builder: _twoPanes)],
              dispatch,
            ),
          ),
        ),
      ),
    ),
  ),
);

PageController _pageController(WidgetTester tester, int at) =>
    tester.widget<PageView>(find.byType(PageView).at(at)).controller!;

SwipeControllerScope _scope(WidgetTester tester) =>
    tester.widget<SwipeControllerScope>(find.byType(SwipeControllerScope));

void main() {
  group('SwipeLayoutWidget', () {
    group('build', () {
      testWidgets('provides a controller sized to length at the bound index', (
        tester,
      ) async {
        await _pump(tester, const {'length': 3, 'index': 1});
        final controller = _scope(tester).controller;
        expect(controller.length, 3);
        expect(controller.index, 1);
      });
    });

    group('scope binding', () {
      testWidgets('writes the settled index back through on_changed', (
        tester,
      ) async {
        final sink = _FakeSink();
        await _pump(tester, const {
          'length': 3,
          'on_changed': 'set_tab',
        }, dispatch: sink);
        final controller = _scope(tester).controller;

        // Do not await: goTo's future tracks the pane animation, which only
        // advances under pump. onSettled fires synchronously inside goTo, so the
        // dispatch has already happened by the next frame.
        unawaited(controller.goTo(2));
        await tester.pumpAndSettle();

        expect(sink.calls, contains(('set_tab', 2)));
      });

      testWidgets('follows a scope-driven index change', (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: EngineMetrics(
              scale: 1.0,
              child: SizedBox(
                width: 400,
                height: 300,
                child: ValueListenableBuilder<int>(
                  valueListenable: index,
                  builder: (context, value, _) => Builder(
                    builder: (c) => SwipeLayoutWidget.build(
                      c,
                      {'length': 3, 'index': value},
                      const [Builder(builder: _pane)],
                      null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(_scope(tester).controller.index, 0);

        index.value = 2;
        await tester.pump();

        expect(_scope(tester).controller.index, 2);
        await tester.pumpAndSettle(); // flush the pane animation
      });
    });

    group('settle on release', () {
      testWidgets('a drag past half reports on_changed at release, once', (
        tester,
      ) async {
        final sink = _FakeSink();
        await _pumpTwoPanes(tester, const {
          'length': 3,
          'loop': false,
          'on_changed': 'set_tab',
        }, sink);

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView).first),
        );
        await gesture.moveBy(const Offset(-300, 0));
        await tester.pump();
        await gesture.up();

        // The landing page is known at release; the snap is still running.
        expect(sink.calls, [('set_tab', 1)]);
        expect(_pageController(tester, 0).page, lessThan(0.99));

        await tester.pumpAndSettle();

        expect(sink.calls, [('set_tab', 1)]);
        expect(_pageController(tester, 0).page, closeTo(1, .001));
        expect(_pageController(tester, 1).page, closeTo(1, .001));
      });

      testWidgets('a short fling reports the next page at release', (
        tester,
      ) async {
        final sink = _FakeSink();
        await _pumpTwoPanes(tester, const {
          'length': 3,
          'loop': false,
          'on_changed': 'set_tab',
        }, sink);

        await tester.fling(
          find.byType(PageView).first,
          const Offset(-80, 0),
          1500,
        );

        expect(sink.calls, [('set_tab', 1)]);
        expect(_pageController(tester, 0).page, lessThan(0.99));

        await tester.pumpAndSettle();

        expect(sink.calls, [('set_tab', 1)]);
        expect(_pageController(tester, 1).page, closeTo(1, .001));
      });

      testWidgets('a release short of the threshold reports nothing', (
        tester,
      ) async {
        final sink = _FakeSink();
        await _pumpTwoPanes(tester, const {
          'length': 3,
          'loop': false,
          'on_changed': 'set_tab',
        }, sink);
        final controller = _scope(tester).controller;

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView).first),
        );
        await gesture.moveBy(const Offset(-100, 0));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(sink.calls, isEmpty);
        expect(controller.index, 0);
        expect(_pageController(tester, 0).page, closeTo(0, .001));
      });

      testWidgets('a looping drag back from the first item reports the last', (
        tester,
      ) async {
        final sink = _FakeSink();
        await _pumpTwoPanes(tester, const {
          'length': 3,
          'loop': true,
          'on_changed': 'set_tab',
        }, sink);

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView).first),
        );
        await gesture.moveBy(const Offset(300, 0));
        await tester.pump();
        await gesture.up();

        expect(sink.calls, [('set_tab', 2)]);

        await tester.pumpAndSettle();

        expect(sink.calls, [('set_tab', 2)]);
        expect(_scope(tester).controller.index, 2);
        expect(find.text('B2'), findsOneWidget);
      });

      testWidgets('autoplay resumes from the release, not the snap end', (
        tester,
      ) async {
        await _pumpTwoPanes(tester, const {
          'length': 3,
          'loop': false,
          'autoplay_interval': 1000,
          'autoplay_resume_delay': 50,
        }, _FakeSink());
        final controller = _scope(tester).controller;

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView).first),
        );
        await gesture.moveBy(const Offset(-300, 0));
        await tester.pump();
        expect(controller.isInteracting, isTrue);
        await gesture.up();

        expect(controller.isInteracting, isFalse);
        expect(controller.index, 1);

        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 1100));
        expect(controller.index, 2); // resumed and ticked once
        await tester.pumpWidget(const SizedBox());
      });
    });

    group('autoplay', () {
      testWidgets('advances on the interval and stops when disposed', (
        tester,
      ) async {
        await _pump(tester, const {
          'length': 3,
          'autoplay_interval': 100,
          'loop': true,
        });
        final controller = _scope(tester).controller;
        expect(controller.index, 0);

        await tester.pump(const Duration(milliseconds: 120));
        expect(controller.index, 1);

        await tester.pumpWidget(const SizedBox()); // dispose → cancel timers
      });

      testWidgets('pauses while the user is interacting', (tester) async {
        await _pump(tester, const {'length': 3, 'autoplay_interval': 100});
        final controller = _scope(tester).controller;

        controller.beginInteraction('user'); // fires onInteractionStart → pause
        await tester.pump(const Duration(milliseconds: 250));
        expect(controller.index, 0); // did not advance while paused

        controller.endInteraction('user', 0); // schedules resume
        await tester.pumpWidget(const SizedBox()); // dispose → cancel timers
      });

      testWidgets('resumes after the dragged pane is removed by _if', (
        tester,
      ) async {
        Map<String, Object?> pane(String name) => {
          '_type': 'swipe_pane',
          '_children': [
            for (var i = 0; i < 3; i++) {'_type': 'text', 'value': '$name$i'},
          ],
        };
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EngineRunner(
                template: {
                  '_type': 'swipe_layout',
                  'length': 3,
                  'loop': false,
                  'autoplay_interval': 1000,
                  'autoplay_resume_delay': 50,
                  '_scope': {
                    '_state': {'show': true},
                  },
                  '_child': {
                    '_type': 'column',
                    '_children': [
                      {
                        '_type': 'sizedbox',
                        'height': 150,
                        '_if': r'${show}',
                        '_presence': false,
                        '_child': pane('A'),
                      },
                      {'_type': 'sizedbox', 'height': 150, '_child': pane('B')},
                    ],
                  },
                },
              ),
            ),
          ),
        );
        final controller = _scope(tester).controller;
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView).first),
        );
        await gesture.moveBy(const Offset(-450, 0));
        await tester.pump();
        expect(controller.isInteracting, isTrue);
        final target = controller.page.round();

        tester.state<ScopeState>(find.byType(Scope).first).set('show', false);
        await tester.pump();
        await gesture.up();
        expect(controller.isInteracting, isFalse);
        await tester.pump(); // starts the deferred settle animation
        await tester.pump(const Duration(milliseconds: 310));

        expect(controller.index, target);
        final remaining = tester.widget<PageView>(find.byType(PageView));
        expect(remaining.controller!.page, closeTo(target.toDouble(), .001));
        // Autoplay resumed: its first tick is one interval after the resume.
        await tester.pump(const Duration(milliseconds: 1000));
        expect(controller.index, (target + 1).clamp(0, 2));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    });
  });
}
