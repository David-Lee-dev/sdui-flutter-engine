import 'package:flutter/widgets.dart' show Column, Expanded;
import 'package:flutter_test/flutter_test.dart';
import 'package:sdui_engine/src/runtime/wrapper/scope/scope.dart';
import 'package:sdui_engine/testing.dart';

import 'support/engine_harness.dart';
import 'support/global_state_fixture.dart';

void main() {
  tearDown(resetEngineForTest);

  testWidgets(
    'AC-G8 and AC-G12a modal, overlay and another runner share state',
    (tester) async {
      final backend = ControlledGlobalState({'wallet': 'ready'});
      addTearDown(backend.source.close);
      bootGlobalState(backend, root: 'shared');
      await pumpEngineHost(
        tester,
        Column(
          children: [
            Expanded(
              child: EngineRunner(
                rootData: {
                  'shared': {'wallet': 'legacy'},
                },
                template: {
                  '_type': 'text',
                  'value': r'legacy=${shared.wallet}',
                  '_on': {'tap': 'open'},
                  '_scope': {
                    '_action': {
                      'open': {
                        '_type': 'modal',
                        'modal': 'details',
                        'params': {'shared': 'modal collision'},
                      },
                    },
                  },
                },
                modalTemplates: {
                  'details': {
                    '_requires': ['global_state_v1'],
                    '_type': 'text',
                    'value': r'modal=${shared.wallet}',
                    '_on': {'tap': 'write'},
                    '_scope': {
                      '_action': {
                        'write': {'_type': 'set', 'shared.wallet': 'updated'},
                      },
                    },
                  },
                },
              ),
            ),
            Expanded(
              child: EngineRunner(
                template: {
                  '_requires': ['global_state_v1', 'anchored_overlay_v1'],
                  '_type': 'column',
                  '_scope': {
                    '_state': {'open': false},
                    '_action': {
                      'show': {'_type': 'set', 'open': true},
                    },
                  },
                  '_children': [
                    {
                      '_type': 'anchor',
                      'id': 'badge',
                      '_child': {
                        '_type': 'text',
                        'value': r'route=${shared.wallet}',
                      },
                    },
                    {
                      '_type': 'anchored_overlay',
                      'anchor': 'badge',
                      '_if': r'${open}',
                      '_children': [
                        {
                          '_type': 'anchored',
                          'placement': 'over',
                          '_child': {
                            '_type': 'text',
                            'value': r'overlay=${shared.wallet}',
                          },
                        },
                      ],
                    },
                  ],
                },
              ),
            ),
          ],
        ),
      );
      final route = Scope.actionHost(tester.element(find.text('route=ready')))!;
      await tester.tap(find.text('legacy=legacy'));
      await tester.pumpAndSettle();
      final modal = Scope.actionHost(tester.element(find.text('modal=ready')))!;
      route.handle('show');
      await tester.pumpAndSettle();
      expect(find.text('overlay=ready'), findsOneWidget);

      modal.handle('write');
      await tester.pumpAndSettle();
      expect(find.text('legacy=legacy'), findsOneWidget);
      expect(find.text('route=updated'), findsOneWidget);
      expect(find.text('modal=updated'), findsOneWidget);
      expect(find.text('overlay=updated'), findsOneWidget);
    },
  );

  testWidgets(
    'AC-G12b retained global views read current data without rebuilding',
    (tester) async {
      final state = Engine.globalState;
      await state.write({'wallet': 'before'});
      await pumpEngineTemplate(tester, {
        '_requires': ['global_state_v1', 'presence_v1'],
        '_type': 'column',
        '_scope': {
          '_state': {'visible': true},
          '_action': {
            'hide': {'_type': 'set', 'visible': false},
          },
        },
        '_children': [
          {
            '_type': 'text',
            'value': r'${global.wallet}',
            '_if': r'${visible}',
            '_presence': true,
          },
          {
            '_type': 'text',
            'value': 'hide',
            '_on': {'tap': 'hide'},
          },
        ],
      });
      final displayed = find.text('before');
      final retained = Scope.envOf(tester.element(displayed))!;
      final initialView = retained.readBinding('global')! as Map;
      await tester.tap(find.text('hide'));
      await tester.pump();
      await state.write({'wallet': 'after'});
      await tester.pump();
      expect(initialView['wallet'], 'after');
      expect(displayed, findsOneWidget);
      expect(find.text('after'), findsNothing);
      await tester.pumpAndSettle();
      expect(displayed, findsNothing);
    },
  );

  testWidgets('AC-G12b featureless modal preserves ordinary root data', (
    tester,
  ) async {
    final state = Engine.globalState;
    await state.write({'wallet': 'shared'});
    await pumpEngineTemplate(
      tester,
      {
        '_requires': ['global_state_v1'],
        '_type': 'text',
        'value': r'${global.wallet}',
        '_on': {'tap': 'open'},
        '_scope': {
          '_action': {
            'open': {
              '_type': 'modal',
              'modal': 'details',
              'params': {
                'global': {'wallet': 'ordinary'},
              },
            },
          },
        },
      },
      modalTemplates: {
        'details': {'_type': 'text', 'value': r'${global.wallet}'},
      },
    );
    await tester.tap(find.text('shared'));
    await tester.pumpAndSettle();
    expect(find.text('ordinary'), findsOneWidget);
    await state.write({'wallet': 'new shared'});
    await tester.pump();
    expect(find.text('ordinary'), findsOneWidget);
    expect(find.text('new shared'), findsOneWidget);
  });
}
