# Layer lightening, stages 1–3 (0.32.0)

Owner approval 2026-12-03 ("1 ~ 3단계 먼저 진행해"); this file covers stages 1 and 2 and, in its last section, stage 3 (the `shape` render path). Part of stages 1–2 was reverted the same day; see «Reverted items». Source: two independent reviews of the tuk home layer census (239 layers: OpacityLayer 56 of which 50 at alpha 255, OffsetLayer 65, PictureLayer 91).

Goal: fewer compositing layers and picture splits with pixel-identical output. No YAML contract change, no feature loss, engine structure kept, no experimental API, Flutter 3.38.9 and 3.50.0.

## Reverted items (owner decision 2026-12-03)

A1/A2 (L1, L2), A3 (L5) and A5 (L6) shipped in 0.32.0-dev.1 and were reverted before 0.32.0; those areas behave exactly as in 0.31.0. Measured on device (Impeller Vulkan, profile build, tuk home):

- Removing repaint boundaries (L5, L6) raised UI-thread paint per frame from 0.87 ms to 3.29 ms and CPU by 18 %p. The non-scrolling partner grid lost its per-item boundaries, so any change inside one tile repainted the whole grid.
- Removing settled opacity/fade layers (L1, L2) cut the layer count from 239 to 162 but showed no measurable CPU gain, while it also removed the repaint isolation those layers gave.

Kept in 0.32.0: L3, L4, L7 and stage 3 (shape).

## Requirements

- **L1 settled opacity (A1). Reverted.** The catalog `opacity` widget and the `fade` motion composite only while `0 < alpha < 255`; at 255 no `OpacityLayer` and no repaint boundary.
- **L2 settled fade transition (A2). Reverted.** The same policy for the loading image switcher, `fadeInImageFrame`, the fades in `transition_factory.dart` and `modal_frame.dart`.
- **L3 stable no-op filters (A6).** `blur` motion keeps one `ImageFiltered` and disables it at σ < 0.01 (before, it swapped to the bare child, remounting the subtree when a blur-in ended — bug B1). `tint` adds no `ColorFilterLayer` when the tint is a no-op (alpha 0 with any blend but `modulate`, which zeroes the child); `saturate` adds none at saturation exactly 1. Same widget type at every value.
- **L4 shared element (B2).** `shared_element` always builds `SharedVideoScope` around its child and passes whether sharing is enabled; `SharedVideoScope.of` returns the scope only when enabled. A TickerMode/route flip no longer remounts the subtree. Videos still switch between a shared lease and their own controller on that flip (dependency notification).
- **L5 non-scrolling loops (A3). Reverted.** Loop `list` / `grid` with `physics: never` built without per-item repaint boundaries.
- **L6 lifecycle scope isolation (A5). Reverted.** A `_scope` was isolated only when it had an `interval` hook; again any lifecycle hook isolates it.
- **L7 loop telemetry notification (A8).** `LoopTelemetryScope.updateShouldNotify` compares entries by content (index, key, entity), not list identity.

Out of scope: shape's repaint boundary (A4, stage 3), any template change, app changes.

## Structure

- New `lib/src/runtime/widget/util/settled_color_filtered.dart`: `SettledColorFiltered extends ColorFiltered` with `enabled`; its render object pushes a `ColorFilterLayer` only when enabled.
- Modified: `motion/atom/{blur,tint,saturate}.dart`, `media/shared_video_session.dart`, `widget/catalog/custom/shared_element_widget.dart`, `interpreter/building/observer/loop_observer.dart` (`LoopTelemetryScope` only).
- Removed with the revert: `settled_opacity.dart` and its uses; the `addRepaintBoundaries` and `interval`-only changes.

## Tests

Levels: widget = `testWidgets`; layers read through `tester.layers` (the real layer tree).

| id | req | input | preconditions | expected | level |
|---|---|---|---|---|---|
| B1 | L3 | `_motion: blur` (8 → 0) around a stateful child | run to end | same child `State` (no remount); no `ImageFilterLayer` at rest | widget |
| B2 | L3 | `tint` frame at end `#00000000` (src_atop) | pumped | no `ColorFilterLayer`; at t 0 one layer; same widget type | widget |
| B3 | L3 | `tint` with `blend: modulate` at alpha 0 | pumped | `ColorFilterLayer` kept (modulate is not a no-op) | widget |
| B4 | L3 | `saturate` at 1 and at 0.5 | pumped | none at 1, one at 0.5; same widget type | widget |
| S1 | L4 | `shared_element` around a stateful child, `TickerMode` toggled | in a route | same child `State` | widget |
| S2 | L4 | existing shared video suite | — | unchanged | widget |
| N1 | L7 | `LoopTelemetryScope` rebuilt with equal new list | dependent | dependent not rebuilt; changed entry → rebuilt | widget |
| R | all | full engine suite on 3.50.0 | — | green; `analyze` no new issues | — |

The cases for L1, L2, L5 and L6 (O1–O4, F1–F2, T1–T5, L1a–L1c, C1–C2) were removed with the revert. Kept cases live in `test/src/runtime/layer_lightening_test.dart` (S1 in `shared_element_test.dart`).

### Existing test edits

- `blur_test`: the two cases asserting "σ < 0.01 returns the bare child" encoded bug B1; they now assert a disabled `ImageFiltered` around the same child.
- The finder (`find.byWidgetPredicate`) and lifecycle-hook (`interval`) edits made for L1, L2 and L6 were reverted to their 0.31.0 form.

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
