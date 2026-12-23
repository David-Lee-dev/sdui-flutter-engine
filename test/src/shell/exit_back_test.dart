import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sdui_engine/sdui_engine.dart';

final class _Loader implements ScreenLoader {
  @override
  Future<LoadedScreen> load(String screenId) async => (
    template: switch (screenId) {
      'hook' => _hookScreen(),
      'slow' => _hookScreen(slow: true),
      'opener' => _openerScreen(),
      'locked' => _openerScreen(dismissible: false),
      'bubble_opener' => _openerScreen(modal: 'bubble'),
      _ => <String, Object?>{'_type': 'text', 'value': screenId},
    },
    modals: _modals,
  );
}

/// A screen whose root scope counts its `exit_back` hook runs in `n`; the
/// slow one keeps its hook action running for a second after counting.
Map<String, Object?> _hookScreen({bool slow = false}) => {
  '_requires': ['lifecycle_exit_back_v1', if (slow) 'wait_v1'],
  '_type': 'text',
  'value': r'hook ${n}',
  '_scope': {
    '_state': {'n': 0},
    '_action': {
      'ask': [
        {'_type': 'set', 'n': r'${n + 1}'},
        if (slow) {'_type': 'wait', 'duration': 1000},
      ],
    },
    '_lifecycle': [
      {'on': 'exit_back', 'action': 'ask'},
    ],
  },
};

/// A screen with an `exit_back` hook counting in `n` whose `open` text opens
/// [modal] and keeps how it ended in `result`.
Map<String, Object?> _openerScreen({
  String modal = 'sheet',
  bool dismissible = true,
}) => {
  '_requires': ['lifecycle_exit_back_v1'],
  '_type': 'column',
  '_scope': {
    '_state': {'n': 0, 'result': 'none'},
    '_action': {
      'ask': {'_type': 'set', 'n': r'${n + 1}'},
      'open': {
        '_type': 'modal',
        'modal': modal,
        'variant': 'bottom_sheet',
        'dismissible': dismissible,
        '_then': {'_type': 'set', 'result': 'closed'},
        '_dismiss': {'_type': 'set', 'result': 'dismissed'},
      },
    },
    '_lifecycle': [
      {'on': 'exit_back', 'action': 'ask'},
    ],
  },
  '_children': [
    {
      '_type': 'text',
      'value': 'open',
      '_on': {'tap': 'open'},
    },
    {'_type': 'text', 'value': r'opener ${result} ${n}'},
  ],
};

const _modals = <String, Object?>{
  'sheet': {
    '_type': 'column',
    'main_axis_size': 'min',
    '_scope': {
      '_state': <String, Object?>{},
      '_action': {
        'nest': {'_type': 'modal', 'modal': 'inner'},
      },
    },
    '_children': [
      {'_type': 'text', 'value': 'sheet'},
      {
        '_type': 'text',
        'value': 'nest',
        '_on': {'tap': 'nest'},
      },
    ],
  },
  'inner': {'_type': 'text', 'value': 'inner'},
  'bubble': {
    '_requires': ['anchored_overlay_v1'],
    '_type': 'column',
    'main_axis_size': 'min',
    '_scope': {
      '_state': {'shown': true},
      '_action': {
        'hide': {'_type': 'set', 'shown': false},
      },
    },
    '_children': [
      {'_type': 'text', 'value': r'bubble ${shown}'},
      {
        '_type': 'anchored_overlay',
        '_if': r'${shown}',
        'on_dismiss': 'hide',
        '_children': <Object?>[],
      },
    ],
  },
};

final _loader = _Loader();

Widget _page(String screenId) => SduiScreenPage(
  key: ValueKey(screenId),
  screenId: screenId,
  loader: _loader,
);

GoRoute _screen(String path, String screenId) =>
    GoRoute(path: path, builder: (context, state) => _page(screenId));

/// Records what one test tells the platform about backs.
final class _Exit {
  int systemPops = 0;

  /// The last `setFrameworkHandlesBack` report, `null` before the first.
  bool? handlesBack;
}

Future<_Exit> _pump(
  WidgetTester tester, {
  required List<RouteBase> routes,
  String initialLocation = '/',
  void Function(GoRouter router)? onRouter,
  ThemeData? theme,
}) async {
  final exit = _Exit();
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'SystemNavigator.pop') exit.systemPops++;
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
        exit.handlesBack = call.arguments as bool;
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  final router = Sdui.router(initialLocation: initialLocation, routes: routes);
  addTearDown(router.dispose);
  onRouter?.call(router);
  await tester.pumpWidget(
    MaterialApp.router(routerConfig: router, theme: theme),
  );
  await tester.pumpAndSettle();
  return exit;
}

Future<void> _back(WidgetTester tester) async {
  // ignore: invalid_use_of_protected_member
  await tester.binding.handlePopRoute();
  await tester.pump();
  await tester.pump();
}

/// [home] and [second] as tabs, in a shell that turns a back on the second tab
/// into a switch to the first.
List<RouteBase> _tabs(String second, {String home = 'home'}) => [
  StatefulShellRoute.indexedStack(
    builder: (_, _, shell) => PopScope<Object?>(
      canPop: shell.currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) shell.goBranch(0);
      },
      child: Material(child: shell),
    ),
    branches: [
      StatefulShellBranch(routes: [_screen('/home', home)]),
      StatefulShellBranch(routes: [_screen('/tab', second)]),
    ],
  ),
];

Future<void> _openModal(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Future<void> _settledBack(WidgetTester tester) async {
  await _back(tester);
  await tester.pumpAndSettle();
}

/// Commits an Android predictive back gesture.
Future<void> _backGesture(WidgetTester tester) async {
  Future<void> send(String method, [Object? arguments]) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.backGesture.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        (_) {},
      );
  await send('startBackGesture', {
    'touchOffset': [5.0, 300.0],
    'progress': 0.0,
    'swipeEdge': 0,
  });
  await tester.pump();
  await send('commitBackGesture');
  await tester.pumpAndSettle();
}

/// The navigator that shows the routes above the whole app.
NavigatorState _rootNavigator(WidgetTester tester) =>
    tester.state<NavigatorState>(find.byType(Navigator).first);

void main() {
  group('exit_back lifecycle', () {
    test('X-A1 the public API has no app exit-back callback', () {
      expect(
        File('lib/sdui_engine.dart').readAsStringSync(),
        isNot(contains('SduiExitBackHandler')),
      );
      expect(
        File('lib/src/shell/sdui.dart').readAsStringSync(),
        isNot(contains('onExitBack')),
      );
    });

    testWidgets('X-R1 an unhandled back runs the visible hook once and stays', (
      tester,
    ) async {
      final exit = await _pump(tester, routes: [_screen('/', 'hook')]);

      await _back(tester);

      expect(find.text('hook 1'), findsOneWidget);
      expect(exit.systemPops, 0);
    });

    testWidgets('X-R2 without a visible hook back exits', (tester) async {
      final exit = await _pump(tester, routes: [_screen('/', 'plain')]);

      await _back(tester);

      expect(exit.systemPops, 1);
    });

    testWidgets('X-R3 a pushed route pops without the hook', (tester) async {
      late GoRouter router;
      final exit = await _pump(
        tester,
        routes: [_screen('/', 'hook'), _screen('/detail', 'detail')],
        onRouter: (value) => router = value,
      );
      router.push('/detail');
      await tester.pumpAndSettle();

      await _back(tester);
      await tester.pumpAndSettle();

      expect(find.text('detail'), findsNothing);
      expect(find.text('hook 0'), findsOneWidget);
      expect(exit.systemPops, 0);
    });

    testWidgets('X-R3 PopScope(canPop: false) blocks without the hook', (
      tester,
    ) async {
      var blocked = 0;
      final exit = await _pump(
        tester,
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => PopScope<Object?>(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) blocked++;
              },
              child: _page('hook'),
            ),
          ),
        ],
      );

      await _back(tester);

      expect(blocked, 1);
      expect(find.text('hook 0'), findsOneWidget);
      expect(exit.systemPops, 0);
    });

    testWidgets('X-R3 an onExit veto keeps the route without the hook', (
      tester,
    ) async {
      var consulted = 0;
      final exit = await _pump(
        tester,
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => _page('hook'),
            onExit: (context, state) {
              consulted++;
              return false;
            },
          ),
        ],
      );

      await _back(tester);

      expect(consulted, 1);
      expect(find.text('hook 0'), findsOneWidget);
      expect(exit.systemPops, 0);
    });

    testWidgets('X-R4 a hook on an inactive shell branch does not fire', (
      tester,
    ) async {
      late GoRouter router;
      final exit = await _pump(
        tester,
        initialLocation: '/b',
        routes: [
          StatefulShellRoute.indexedStack(
            builder: (_, _, shell) => shell,
            branches: [
              StatefulShellBranch(routes: [_screen('/a', 'plain')]),
              StatefulShellBranch(routes: [_screen('/b', 'hook')]),
            ],
          ),
        ],
        onRouter: (value) => router = value,
      );
      router.go('/a');
      await tester.pumpAndSettle();

      await _back(tester);

      expect(exit.systemPops, 1);
      expect(find.text('hook 0', skipOffstage: false), findsOneWidget);
    });

    testWidgets(
      'X-R5 a back while the hook action runs is deduplicated and consumed',
      (tester) async {
        final exit = await _pump(tester, routes: [_screen('/', 'slow')]);

        await _back(tester);
        await _back(tester);

        expect(find.text('hook 1'), findsOneWidget);
        expect(exit.systemPops, 0);
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('X-R6 a disposed hook screen no longer counts', (tester) async {
      late GoRouter router;
      final exit = await _pump(
        tester,
        routes: [_screen('/', 'hook'), _screen('/a', 'plain')],
        onRouter: (value) => router = value,
      );
      router.go('/a');
      await tester.pumpAndSettle();
      expect(find.text('hook 0', skipOffstage: false), findsNothing);

      await _back(tester);

      expect(exit.systemPops, 1);
    });

    testWidgets('X-R6 a hook screen removed from a current route no longer '
        'counts', (tester) async {
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      final exit = await _pump(
        tester,
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => ValueListenableBuilder(
              valueListenable: shown,
              builder: (_, show, _) =>
                  show ? _page('hook') : const Text('gone'),
            ),
          ),
        ],
      );
      expect(find.text('hook 0'), findsOneWidget);
      shown.value = false;
      await tester.pumpAndSettle();

      await _back(tester);

      expect(exit.systemPops, 1);
    });
  });

  group('back with an open modal', () {
    testWidgets('M1 on a tab closes the modal as a backdrop tap does and keeps '
        'the tab', (tester) async {
      await _pump(tester, routes: _tabs('opener'), initialLocation: '/tab');
      await _openModal(tester);

      await _settledBack(tester);

      expect(find.text('sheet'), findsNothing);
      expect(find.text('opener dismissed 0'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets(
      'M1 on a root screen runs no exit_back hook and does not exit',
      (tester) async {
        final exit = await _pump(tester, routes: [_screen('/', 'opener')]);
        await _openModal(tester);

        await _settledBack(tester);

        expect(find.text('sheet'), findsNothing);
        expect(find.text('opener dismissed 0'), findsOneWidget);
        expect(exit.systemPops, 0);

        await _settledBack(tester);
        expect(find.text('opener dismissed 1'), findsOneWidget);
      },
    );

    testWidgets('M1 on a pushed page keeps the page', (tester) async {
      late GoRouter router;
      await _pump(
        tester,
        routes: [_screen('/', 'home'), _screen('/detail', 'opener')],
        onRouter: (value) => router = value,
      );
      router.push('/detail').ignore();
      await tester.pumpAndSettle();
      await _openModal(tester);

      await _settledBack(tester);
      expect(find.text('sheet'), findsNothing);
      expect(find.text('opener dismissed 0'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('M2 is consumed by a modal that is not dismissible', (
      tester,
    ) async {
      final exit = await _pump(
        tester,
        routes: _tabs('locked'),
        initialLocation: '/tab',
      );
      await _openModal(tester);

      await _settledBack(tester);
      await _settledBack(tester);

      expect(find.text('sheet').hitTestable(), findsOneWidget);
      expect(find.text('opener none 0'), findsOneWidget);
      expect(exit.systemPops, 0);
    });

    testWidgets('M3 closes nested modals one per back, top first', (
      tester,
    ) async {
      await _pump(tester, routes: _tabs('opener'), initialLocation: '/tab');
      await _openModal(tester);
      await tester.tap(find.text('nest'));
      await tester.pumpAndSettle();
      expect(find.text('inner'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('inner'), findsNothing);
      expect(find.text('sheet'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('sheet'), findsNothing);
      expect(find.text('opener dismissed 0'), findsOneWidget);
    });

    testWidgets('M3 is consumed while a modal plays its exit', (tester) async {
      await _pump(tester, routes: _tabs('opener'), initialLocation: '/tab');
      await _openModal(tester);
      await tester.tap(find.text('nest'));
      await tester.pumpAndSettle();

      await _back(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('inner'), findsOneWidget);
      await _settledBack(tester);
      expect(find.text('inner'), findsNothing);
      expect(find.text('sheet'), findsOneWidget);

      await _back(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('sheet'), findsOneWidget);
      await _settledBack(tester);
      expect(find.text('opener dismissed 0'), findsOneWidget);
    });

    testWidgets('M4 ignores a modal in a hidden tab', (tester) async {
      late GoRouter router;
      final exit = await _pump(
        tester,
        routes: _tabs('opener'),
        initialLocation: '/tab',
        onRouter: (value) => router = value,
      );
      await _openModal(tester);
      router.go('/home');
      await tester.pumpAndSettle();

      await _settledBack(tester);
      expect(exit.systemPops, 1);

      router.go('/tab');
      await tester.pumpAndSettle();
      expect(find.text('sheet'), findsOneWidget);
      await _settledBack(tester);
      expect(find.text('opener dismissed 0'), findsOneWidget);
    });

    testWidgets('M4 closes a root dialog above the modal first', (
      tester,
    ) async {
      await _pump(tester, routes: _tabs('opener'), initialLocation: '/tab');
      await _openModal(tester);
      showDialog<void>(
        context: _rootNavigator(tester).context,
        builder: (_) => const Text('app dialog'),
      ).ignore();
      await tester.pumpAndSettle();

      await _settledBack(tester);
      expect(find.text('app dialog'), findsNothing);
      expect(find.text('sheet'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('opener dismissed 0'), findsOneWidget);
    });

    testWidgets('M4 pops a root page above the modal first', (tester) async {
      late GoRouter router;
      await _pump(
        tester,
        routes: [..._tabs('opener'), _screen('/detail', 'detail')],
        initialLocation: '/tab',
        onRouter: (value) => router = value,
      );
      await _openModal(tester);
      router.push('/detail').ignore();
      await tester.pumpAndSettle();
      expect(find.text('sheet').hitTestable(), findsNothing);

      await _settledBack(tester);
      expect(find.text('detail'), findsNothing);
      expect(find.text('sheet'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('opener dismissed 0'), findsOneWidget);
    });

    testWidgets('M4 closes a modal that stays above a page pushed on its own '
        'navigator first', (tester) async {
      late GoRouter router;
      await _pump(
        tester,
        routes: [_screen('/', 'opener'), _screen('/detail', 'detail')],
        onRouter: (value) => router = value,
      );
      await _openModal(tester);
      router.push('/detail').ignore();
      await tester.pumpAndSettle();
      expect(find.text('sheet').hitTestable(), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('sheet'), findsNothing);
      expect(find.text('detail'), findsOneWidget);

      await _settledBack(tester);
      expect(find.text('opener dismissed 0'), findsOneWidget);
    });

    testWidgets(
      'M4 reaches a BackButtonListener opened above the modal first',
      (tester) async {
        await _pump(tester, routes: _tabs('opener'), initialLocation: '/tab');
        await _openModal(tester);
        late final OverlayEntry web;
        Future<bool> closeWeb() async {
          web.remove();
          return true;
        }

        web = OverlayEntry(
          builder: (_) => BackButtonListener(
            onBackButtonPressed: closeWeb,
            child: const Text('web'),
          ),
        );
        _rootNavigator(tester).overlay!.insert(web);
        await tester.pumpAndSettle();

        await _settledBack(tester);
        expect(find.text('web'), findsNothing);
        expect(find.text('sheet'), findsOneWidget);

        await _settledBack(tester);
        expect(find.text('opener dismissed 0'), findsOneWidget);
      },
    );

    for (final (place, routes, location) in [
      ('a tab', _tabs('bubble_opener'), '/tab'),
      ('a root screen', [_screen('/', 'bubble_opener')], '/'),
    ]) {
      testWidgets('M4 closes an anchored_overlay in the modal before the modal '
          'on $place', (tester) async {
        await _pump(tester, routes: routes, initialLocation: location);
        await _openModal(tester);

        await _settledBack(tester);
        expect(find.text('bubble false'), findsOneWidget);

        await _settledBack(tester);
        expect(find.text('bubble false'), findsNothing);
        expect(find.text('opener dismissed 0'), findsOneWidget);
      });
    }

    testWidgets('M4 ignores an anchored_overlay in a modal of a hidden tab', (
      tester,
    ) async {
      late GoRouter router;
      final exit = await _pump(
        tester,
        routes: _tabs('bubble_opener'),
        initialLocation: '/tab',
        onRouter: (value) => router = value,
      );
      await _openModal(tester);
      router.go('/home');
      await tester.pumpAndSettle();

      await _settledBack(tester);

      expect(exit.systemPops, 1);
      expect(find.text('bubble true', skipOffstage: false), findsOneWidget);
    });

    testWidgets('M4 a back the shell blocks leaves an anchored_overlay in a '
        'modal of a hidden tab open', (tester) async {
      late GoRouter router;
      await _pump(
        tester,
        routes: _tabs('plain', home: 'bubble_opener'),
        initialLocation: '/home',
        onRouter: (value) => router = value,
      );
      await _openModal(tester);
      router.go('/tab');
      await tester.pumpAndSettle();

      await _settledBack(tester);

      expect(find.text('bubble true'), findsOneWidget);
    });

    testWidgets('M5 leaves a programmatic pop to the page', (tester) async {
      late GoRouter router;
      await _pump(
        tester,
        routes: [_screen('/', 'home'), _screen('/detail', 'opener')],
        onRouter: (value) => router = value,
      );
      router.push('/detail').ignore();
      await tester.pumpAndSettle();
      await _openModal(tester);

      router.pop();
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
      expect(find.text('sheet'), findsNothing);
    });

    testWidgets('M7 is reported to the platform while a modal is open', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final blocks = ValueNotifier(false);
      addTearDown(blocks.dispose);
      final exit = await _pump(
        tester,
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => ValueListenableBuilder(
              valueListenable: blocks,
              builder: (_, block, child) =>
                  PopScope<Object?>(canPop: !block, child: child!),
              child: _page('opener'),
            ),
          ),
        ],
      );
      expect(exit.handlesBack, isFalse);

      await _openModal(tester);
      expect(exit.handlesBack, isTrue);

      // Another handler coming and going does not withdraw the report.
      blocks.value = true;
      await tester.pumpAndSettle();
      blocks.value = false;
      await tester.pumpAndSettle();
      expect(exit.handlesBack, isTrue);

      await _settledBack(tester);
      expect(exit.handlesBack, isFalse);

      // Closing the modal does not withdraw another handler's report.
      await _openModal(tester);
      blocks.value = true;
      await tester.pumpAndSettle();
      await _settledBack(tester);
      expect(find.text('sheet'), findsNothing);
      expect(exit.handlesBack, isTrue);
    });

    testWidgets('M7 a predictive back gesture closes the modal, not the page', (
      tester,
    ) async {
      late GoRouter router;
      await _pump(
        tester,
        routes: [_screen('/', 'home'), _screen('/detail', 'opener')],
        onRouter: (value) => router = value,
        theme: ThemeData(
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
            },
          ),
        ),
      );
      router.push('/detail').ignore();
      await tester.pumpAndSettle();
      await _openModal(tester);

      await _backGesture(tester);
      expect(find.text('sheet'), findsNothing);
      expect(find.text('opener dismissed 0'), findsOneWidget);

      await _backGesture(tester);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('M8 the route under a modal keeps its swipe back on iOS', (
      tester,
    ) async {
      await _pump(tester, routes: [_screen('/', 'opener')]);
      await _openModal(tester);

      final route = ModalRoute.of(tester.element(find.text('open')))!;
      expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });
}
