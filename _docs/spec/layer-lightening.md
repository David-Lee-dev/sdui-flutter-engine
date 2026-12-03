# Layer lightening, stages 1 + 2 (0.32.0)

Owner approval 2026-12-03 ("1 ~ 3단계 먼저 진행해"); this file covers stages 1 and 2 (stage 3, shape, is a separate task). Source: two independent reviews of the tuk home layer census (239 layers: OpacityLayer 56 of which 50 at alpha 255, OffsetLayer 65, PictureLayer 91).

Goal: fewer compositing layers and picture splits with pixel-identical output. No YAML contract change, no feature loss, engine structure kept, no experimental API, Flutter 3.38.9 and 3.50.0.

## Requirements

- **L1 settled opacity (A1).** The catalog `opacity` widget and the `fade` motion composite only while `0 < alpha < 255` (alpha = `Color.getAlphaFromOpacity`). At 255 the child paints directly: no `OpacityLayer`, not a repaint boundary. At 0 nothing paints and semantics follow Flutter's `Opacity` (excluded unless `alwaysIncludeSemantics`); hit testing is unchanged (Flutter's `Opacity` does not block hits). The widget and render object type never change with the value, so the child subtree is never remounted. Precedent: `RenderAnimatedOpacityMixin` already flips its boundary at alpha 0.
- **L2 settled fade transition (A2).** The same policy for animation-driven fades: the loading image's `AnimatedSwitcher` transition, the exported `fadeInImageFrame`, every fade in `transition_factory.dart` (route effects, including the container-transform `Opacity`s), and the modal fades in `modal_frame.dart`. During the fade the alpha, curve, duration and repaint isolation are what `FadeTransition` / `AnimatedOpacity` gave; at rest (alpha 255) no layer.
- **L3 stable no-op filters (A6).** `blur` motion keeps one `ImageFiltered` and disables it at σ < 0.01 (today it swaps to the bare child, remounting the subtree when a blur-in ends — bug B1). `tint` adds no `ColorFilterLayer` when the tint is a no-op (alpha 0 with any blend but `modulate`, which zeroes the child); `saturate` adds none at saturation exactly 1. Same widget type at every value.
- **L4 shared element (B2).** `shared_element` always builds `SharedVideoScope` around its child and passes whether sharing is enabled; `SharedVideoScope.of` returns the scope only when enabled. A TickerMode/route flip no longer remounts the subtree. Videos still switch between a shared lease and their own controller on that flip (dependency notification).
- **L5 non-scrolling loops (A3).** Loop `_wrap: list` / `grid` with `physics: never` build without per-item repaint boundaries (`addRepaintBoundaries: false`). Every other loop wrap is unchanged.
- **L6 lifecycle scope isolation (A5).** A `_scope` gets its repaint boundary (`_isolated`) only when one of its lifecycle hooks is `interval`. Scopes with only `mount` / `render` / `remount` / `dispose` / `exit_back` hooks change as often as an interaction does and are not isolated (same reasoning the code already applies to hook-less scopes). Morph isolation is unchanged.
- **L7 loop telemetry notification (A8).** `LoopTelemetryScope.updateShouldNotify` compares entries by content (index, key, entity), not list identity.

Out of scope: shape's repaint boundary (A4, stage 3), any template change, app changes (the app switching to `engine.fadeInImageFrame` is the app task).

## Structure

- New `lib/src/runtime/widget/util/settled_opacity.dart`: `SettledOpacity extends Opacity` and `SettledFadeTransition extends FadeTransition` with render objects subclassing `RenderOpacity` / `RenderAnimatedOpacity` that stop compositing at alpha 255. Subclassing keeps the public shape (`opacity`, `alwaysIncludeSemantics`) and the framework's own paint, semantics and hit-test code.
- New `lib/src/runtime/widget/util/settled_color_filtered.dart`: `SettledColorFiltered extends ColorFiltered` with `enabled`; its render object pushes a `ColorFilterLayer` only when enabled.
- Modified: `opacity_widget.dart`, `motion/atom/{fade,blur,tint,saturate}.dart`, `media/loading_image.dart`, `transition/transition_factory.dart`, `driver/modal/modal_frame.dart`, `media/shared_video_session.dart`, `widget/catalog/custom/shared_element_widget.dart`, `interpreter/building/observer/loop_observer.dart`, `interpreter/building/node_builder.dart`.

## Tests

Levels: widget = `testWidgets`; layers read through `tester.layers` (the real layer tree), boundaries through `RenderObject.isRepaintBoundary`.

| id | req | input | preconditions | expected | level |
|---|---|---|---|---|---|
| O1 | L1 | catalog `opacity: 1` over a child | pumped | no `OpacityLayer`; render object not a repaint boundary; child painted | widget |
| O2 | L1 | `opacity: 0.5` | pumped | one `OpacityLayer` alpha 128; repaint boundary | widget |
| O3 | L1 | `opacity: 0` | semantics on | no `OpacityLayer`, child semantics absent; hit test still reaches child | widget |
| O4 | L1 | stateful keyed child, opacity 1.0 → 0.5 → 1.0 | — | same child `State`; layer only at 0.5 | widget |
| F1 | L1 | `fade` motion `frame` at t 0, 0.5, 1 | — | same widget type; opacity values as before | widget |
| F2 | L1 | `_motion: fade` on a node, run to completion | engine template | mid-run `OpacityLayer`; settled none | widget |
| T1 | L2 | `SettledFadeTransition` driven by a controller 0.5 → 1 → 0.5 | stateful child | layer at 0.5, none at 1; child `State` kept; at 0 child semantics absent | widget |
| T2 | L2 | pending image loads (loading switcher) | fade settled | no `OpacityLayer` | widget |
| T3 | L2 | `fadeInImageFrame` with frame null → 0 | mid fade and settled | mid: `OpacityLayer` with alpha of easeOut(t); settled: none | widget |
| T4 | L2 | `fade`, `slide`, `zoom`, `shared_axis` page effect built at t 0.5 and 1 | — | layer at 0.5, none at 1 | widget |
| T5 | L2 | dialog `ModalFrame` opened | mid-open and settled | layers mid-open; none settled | widget |
| B1 | L3 | `_motion: blur` (8 → 0) around a stateful child | run to end | same child `State` (no remount); no `ImageFilterLayer` at rest | widget |
| B2 | L3 | `tint` frame at end `#00000000` (src_atop) | pumped | no `ColorFilterLayer`; at t 0 one layer; same widget type | widget |
| B3 | L3 | `tint` with `blend: modulate` at alpha 0 | pumped | `ColorFilterLayer` kept (modulate is not a no-op) | widget |
| B4 | L3 | `saturate` at 1 and at 0.5 | pumped | none at 1, one at 0.5; same widget type | widget |
| S1 | L4 | `shared_element` around a stateful child, `TickerMode` toggled | in a route | same child `State` | widget |
| S2 | L4 | existing shared video suite | — | unchanged | widget |
| L1a | L5 | loop `grid` with `physics: never` | engine template | no repaint boundary on item cells | widget |
| L1b | L5 | loop `list` with `physics: never` | — | same | widget |
| L1c | L5 | loop `grid` / `list` without `physics` | — | per-item boundaries kept | widget |
| C1 | L6 | `_scope` with only a `mount` hook | — | no `RepaintBoundary` between scope and its child | widget |
| C2 | L6 | `_scope` with an `interval` hook | — | child isolated | widget |
| N1 | L7 | `LoopTelemetryScope` rebuilt with equal new list | dependent | dependent not rebuilt; changed entry → rebuilt | widget |
| R | all | full engine suite on 3.50.0 | — | green; `analyze` no new issues | — |

New cases live in `test/src/runtime/layer_lightening_test.dart` (S1 in `shared_element_test.dart`).

### Existing test edits

- `find.byType(Opacity | FadeTransition | AnimatedOpacity)` matches the exact runtime type, so it no longer finds the engine's subclasses. Tests that locate engine fades use `find.byWidgetPredicate((w) => w is …)`, which matches what they matched before; expectations unchanged.
- `blur_test`: the two cases asserting "σ < 0.01 returns the bare child" encoded bug B1; they now assert a disabled `ImageFiltered` around the same child.
- `scope_test`, `parent_data_declaration_test`, `node_output_protocol_test`: cases about a lifecycle scope's boundary (placement under parent data, no repaint from outside) used a `mount` hook, which no longer isolates (L6). They use an `interval` hook with a period that never fires in the test, and unmount at the end to cancel its timer.
