# Layer lightening, stages 1–3 (0.32.0)

Owner approval 2026-12-03 ("1 ~ 3단계 먼저 진행해"); this file covers stages 1 and 2 and, in its last section, stage 3 (the `shape` render path). Source: two independent reviews of the tuk home layer census (239 layers: OpacityLayer 56 of which 50 at alpha 255, OffsetLayer 65, PictureLayer 91).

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

## Stage 3 — shape

Owner approval 2026-12-03 (same message), with one owner change to the reference design: in-shader gradients have no colour restriction. Goal: fewer render passes per frame for `shape` with the same pixels. No YAML contract change; paint order stays shadow → backdrop → fill → rim and each stage stays isolated (`EngineErrors.isolate`). Files: `shape_widget.dart`, `shaders/sdf_shapes.frag`.

### Requirements

- **H1 empty fill (P1).** The fill stage is skipped when the fill is a solid colour with alpha 0 and there is no fill gradient, on the shader and the hard path. Exact: srcOver at alpha 0 changes nothing.
- **H2 in-shader gradients (P2).** A fill or rim gradient is computed inside the SDF shader, one draw and no layer, when the shader can express it exactly:
  - `LinearGradient`, `RadialGradient` (no focal point) or `SweepGradient`;
  - 2–8 colours, all sRGB; implicit stops (`i / (n - 1)`) or explicit non-decreasing stops in [0, 1] (equal stops make a hard edge);
  - any tile mode (`clamp`, `repeated`, `mirror`, `decal`);
  - no `transform`; non-degenerate geometry (linear `begin != end`, radial radius > 0, sweep `endAngle > startAngle`).

  Geometry is resolved against `Offset.zero & size` exactly as `createShader(Offset.zero & size)`: linear `begin/end.withinRect`, radial `center.withinRect` and `radius × shortestSide`, sweep `center.withinRect` with angles in radians from +x, clockwise (y down). Tile and stop lookup follow Impeller's `IPFloatTile` and stop search; colours are interpolated straight, then premultiplied, then multiplied by coverage. Anything else keeps the `_tinted` path (layer + white coverage + srcIn gradient rect), so every YAML gradient still renders. Each stage keeps its own `FragmentShader`.

  Target: visually indistinguishable, ≤2 LSB per channel. Known differences: Impeller dithers its gradients (±1 LSB, 8×8 pattern), the shader does not; the old path stored coverage in an 8-bit layer, the new path multiplies in float; a pixel whose centre lies exactly on a discontinuity (t exactly 0 or 1 under `repeated` / `decal`, or on a hard stop) may take either side, as it may between renderers. The linear `t` uses Impeller's form `dot(p - begin, end - begin) × (1 / dot(end - begin, end - begin))`. A sweep with `endAngle == startAngle` already fails `Gradient.sweep`'s debug assert today; the shader declines it, so that behaviour is unchanged.
- **H3 settled shadow cache (P3).** On the shader path with blur > 0, the shadow key is the resolved boxes, the common smooth, the resolved shadow (colour, blur, offset), the size and the device pixel ratio (`MediaQuery.maybeDevicePixelRatioOf`, else 1).
  - Key differs from the previous paint: paint live exactly as before (`saveLayer(blur)` + coverage), drop any cached image, and schedule one post-frame repaint.
  - Key equals the previous paint: record the same live commands into a picture at device pixel ratio over the live layer bounds `(Offset.zero & size).inflate(3σ)` snapped outward to the 1/dpr grid, `toImageSync`, and draw that image (`drawImageRect`, `FilterQuality.low`); later paints with the same key reuse it.
  - The image is disposed on key change, on shadow off (absent, blur 0, no shader), on program change and on dispose. Ancestor transforms apply on top.

  Target: ≤3 LSB in the halo, 0 elsewhere. The hard path (no shader) and blur 0 are unchanged.
- **H4 shape repaint boundary (A4): kept.** The premise "animated bindings are isolated elsewhere" holds for spring and repeating morphs and interval scopes, but a one-shot tween `_morph` builds its child without a boundary (`node_builder.dart`, `MorphScope`), so a shape bound to a tween would repaint its siblings every frame. The boundary costs no render pass, and it keeps the H3 settle repaint local.

`ShapeGeometry.coverageBounds` is not added: the cache uses the live layer bounds, which already contain everything the live path shows.

### Tests

Levels: widget = `testWidgets` with the engine shader loaded (`ShaderRegistry.warmUp`) unless noted. Mechanism via the `paints` matcher; pixels via the shape's own repaint boundary layer.

| id | req | input | preconditions | expected | level |
|---|---|---|---|---|---|
| E1 | H1 | `fill: '#00000000'`, no rim | shader | no draw at all | widget |
| E2 | H1 | `fill: '#00000000'`, no rim | no shader | no path drawn | widget |
| E3 | H1 | transparent fill + rim; gradient fill whose colours are transparent | shader | rim draw only; the gradient fill still draws | widget |
| G1 | H2 | linear, radial, sweep gradient fill | shader | one shader rect, no `saveLayer`, no srcIn rect | widget |
| G2 | H2 | linear gradient rim + solid fill | shader | two shader rects, no `saveLayer` | widget |
| G3 | H2 | 9 colours; linear `begin == end`; radial radius 0 | shader | `saveLayer` + coverage + srcIn gradient rect (fallback) | widget |
| G4 | H2 | {linear, radial, sweep} × {clamp, repeated, mirror, decal}; colour counts 2 (implicit), 3, 5 (one duplicate stop), 8 (implicit); translucent colours; fill and rim gradients together over a smooth subtract | shader | pixels equal the same gradients padded to 9 colours with extra stops at 1.0 (fallback path), ≤2 LSB per channel | widget (pixels) |
| C1 | H3 | shadow changed since the previous paint (layout-only pump, then paint) | shader | live `saveLayer(imageFilter)` + coverage | widget |
| C2 | H3 | shadow shape mounted | shader | a frame is scheduled; after it, `drawImageRect` and no blur `saveLayer`; repaint reuses the same image | widget |
| C3 | H3 | settled, then shadow colour / shapes / size change | shader | live paint again; the old image is disposed | widget |
| C4 | H3 | settled, then unmount; settled, then shader program reset | shader | image disposed | widget |
| C5 | H3 | settled image vs live (first frame) pixels, σ 8 with offset | shader | ≤3 LSB per channel | widget (pixels) |
| C6 | H3 | blur 0; no shader | — | unchanged (no image) | widget |
| R3 | all | existing shape, parity and stage-isolation tests; full suite on 3.50.0 | — | green; `analyze` no new issues | — |

New cases live in `shape_widget_test.dart` (E, G1–G3, C1–C4, C6) and `shape_shader_parity_test.dart` (G4, C5).

### Existing test edits (stage 3)

- `gradient fill은 셰이더 coverage 위에 srcIn으로 칠한다`, `투명 fill + gradient rim`, `gradient fill + 불투명 rim`: they asserted the srcIn layer for linear gradients that H2 now paints in the shader (and, for the second, the transparent fill draw H1 removes). They now assert the one-draw mechanism; the layer mechanism moved to G3 with gradients the shader does not take.
- `shadow는 fill보다 먼저 blur layer에…`: the `paints` matcher paints again after the frame, which is a settled paint under H3. The case now changes the shadow with a layout-only pump before matching, which is the "inputs changing" state it describes.
