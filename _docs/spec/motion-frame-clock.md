# Motion frame clock (0.31.0)

Owner decisions 2026-12-03 (tuk heat investigation): one shared clock; each node paces itself; frame limits 10 | 12 | 15 | 20 | 30 | 60 | 120 set per motion in the template; default is the display rate except for endless repeats, which default to 20 fps (R3); GIFs advance at their own rate on the same clock; offscreen endless animations pause. Two independent design reviews (codex, claude) approved with changes; their changes are folded in below.

Evidence (Galaxy Z Flip6, profile): any running vsync `Ticker` composites the whole scene at display rate. tuk home with 3 endless `_motion`s and a GIF: ~200 % CPU (Vulkan), ~138 % (OpenGL ES). A minimal Flutter app: ~90 % with two endless animations at vsync, ~30 % when both step on one shared 24 fps timer. Independent per-node timers do not coalesce (56 fps measured).

## Requirements

- R1 Frame limit values are 10, 12, 15, 20, 30, 60, 120 — the divisors of 60 (and so of 120) that make sense for animation, so every step lands on an even vsync interval on 60 Hz and 120 Hz panels. Mixed values (e.g. 15 with 20) still coalesce on the finest active grid; the slower node's spacing is then uneven but averages its rate. 120 means the display rate (stock vsync ticker, no clock). Any other value, including values above 120, is unsupported: it falls back to the run's default (R3) with a debug log (the compiler's "only typos fail" rule).
- R2 Template keys: `_motion` item `fps`; `_morph` `_fps`. `_fps` under `_spring` is ignored with a debug log (the spring is not disabled). Templates that use either key ship as a new template version mapped only to app versions whose engine is >= 0.31.0 (0.30.0 throws on an unknown `_morph` key). The engine declares the feature `motion_fps_v1` for `_requires`.
- R3 Default (owner decision 2026-12-03, superseding "기본은 화면 주사율": "무한 반복이 감지되면 기본 값은 20fps, 단발성이면 프레임 제한 해제. 단 임의로 값을 추가하면 fps는 오버라이딩"): the entrance run of an endless repeat (`_motion`: `repeat: true` with no count, with or without `repeat_delay`; `_morph`: `_repeat: true`) without a supported `fps` / `_fps` runs at 20 fps; every other run (one-shot, counted repeat) without one runs at the display rate. A supported explicit value overrides the default (120 = display rate). `MotionPlan` / `MorphDirective` carry the explicit value or null (`animated_text` copies it); the default is resolved where the rate is applied (`MotionWrapper`, `MorphScope`), so `animated_text` effects and presets (`float` etc., which pass `fps` to the motions they expand to) follow it. Exits stay at the display rate (R7).
- R4 One shared clock is a subscription hub only: it never requests frames. Each node decides on each pulse whether its own interval is due and only then requests the next frame. When a live ticker's limit becomes faster than the running pulse interval, the hub re-arms at once on the finer grid continuing from its latest pulse (review finding 5). Nodes due on the same pulse share one frame, so the scene composites at most at the highest active node rate (10+20 -> 20 frames/s, not 30).
- R5 Elapsed time keeps vsync timestamps, so speeds, durations, curves, `repeat_count`, `repeat_delay`, exit, reduced motion and the start gate are unchanged. A counted or delayed repeat is one elapsed-time timeline (re-review 2026-12-03 findings 1–2, superseding the overshoot carry of finding 7): leg `i` starts at `i × (duration + repeat_delay)` from the run's first tick, odd legs backwards when reversing, resting at the leg's end through the delay; the run ends at `(count − 1) × period + duration`. A paced repeat therefore keeps the display-rate period and end time (± one pulse) however late the observing tick is and whether or not other tickers keep the hub busy; it never stalls and never restarts the controller from a status notification. A tick landing in a delay holds the ticker (muted, elapsed time kept) until the delay ends, so the delay requests no frames. A `duration` change from a template update applies from the next run (it used to apply from the next leg). A template update that changes `repeat`, `repeat_count`, `repeat_delay` or `reverse` of a running entrance restarts the run so the new settings and their rate/pause policy apply (final review finding 1).
- R6 Offscreen pause applies to endless repeats and GIFs only: a node not visible in every ancestor viewport stops requesting frames; visible again it continues (a `repeat()` loop at its elapsed-time phase, a GIF from its paused frame) and never restarts. A sliver node must be laid out visible by its own viewport and its painted area must overlap every ancestor viewport (review finding 9). Nested viewports intersect progressively, nearest first: each outer viewport is tested only against the area the inner ones left visible (final review finding 4). Visibility is checked after frames the app draws anyway (no frame of its own), so scroll and layout-only moves both count. One-shots run to completion offscreen.
- R7 Rate and pause policy are applied on every run entry: run, template update, `playExit`, `cancelExit`. An `on: both` exit does not inherit its endless entrance's policy. Exit and cancel-exit runs ignore the frame limit and run at the display rate (review finding 1): Presence removes the child on its own display-rate deadline (`playExit`'s nominal duration), which a paced last step could miss; they are short one-shots.
- R8 Unchanged (display rate): `_spring` morphs, scroll, gestures, page transitions, `modal_frame`'s own frame animation (a modal's entrance preset expands to `_motion` layers and follows the same `_motion` rules, R3: an endless preset such as `float`/`pulse` defaults to 20 fps; final review finding 3, no modal template uses one), presence's own controller, skeleton, `swipe_pane` page animation, `model_3d` (its own `Model3dFrameClock`, a different clock that drives the renderer without Flutter frames).
- R9 Background: when frames are disabled the hub hands every waiter to Flutter and stops its timer; Flutter's frame on resume restarts it. Missed pulses are not replayed. A clock woken while frames are disabled waits for its first pulse instead of pulsing at once, so a ticker the host lets force frames (3.50 `forceFrames`) is paced at the finest live interval and cannot spin release → forced frame → wake (review finding 4).
- R10 App GIF (tuk): advances on the hub at its own frame durations, rounded up to the next limit value for its pace (24 fps GIF -> 30), requesting a frame only when a decoded next frame is due; stops on completion or error. Sizing, tint, fit, alignment, repeat, error widget, file fade-in and replay-from-start on remount match today's `Image` + `ReplayableImage`.
- R11 TickerMode is a required host contract (owner decision 2026-12-03). The engine compiles with the host's Flutter SDK; reading `TickerMode` differs between 3.38.9 (`TickerMode.getNotifier` -> `ValueListenable<bool>`) and 3.50 (`TickerModeData`, `getValuesNotifier`, `Ticker.forceFrames`, old API deprecated), and naming a 3.50-only symbol breaks 3.38 hosts at compile time. So the engine ships no implementation: `Sdui.initialize` / `Engine.initialize` take `required TickerModeSource tickerMode` (exported contract: `notifierOf(context)` returns the governing listenable, looked up without registering a dependency like Flutter's own providers — it must be callable from `initState` (review finding 3); `apply(mode, ticker)` applies a value, e.g. `forceFrames`, and returns whether ticking is enabled). `ClockedTickerProviderStateMixin` reads `TickerMode` only through it, re-subscribing on activate (as Flutter's `SingleTickerProviderStateMixin` does), and sets `muted = !enabled || (pauseOffscreen && offscreen) || held` (`tickerHeld`, R5). The contract file uses only API present in both SDKs. A bare mount without the contract (tests without `Engine.initialize`) does not observe `TickerMode` for these tickers.

## Structure

- `lib/src/runtime/motion/frame_clock.dart` (new): private `FrameClock` hub (`Timer.periodic` at the finest interval among live, unmuted, paced tickers; tick count is the slot index so fake-async drives it; grid origin kept across rate changes; stops at zero demand), private `ClockedTicker extends Ticker` (overrides `scheduled`, `scheduleTick`, `unscheduleTick`; pulse hand-off clears waiting then calls `super.scheduleTick()` with `rescheduling: false`; half-pulse tolerance on due slots; live rate change without restarting the controller), and the exported `ClockedTickerProviderStateMixin` (close copy of Flutter 3.38.9 `SingleTickerProviderStateMixin`, TickerMode muting kept; `tickerFps`, `pauseOffscreen`, and an overridable `wantsTick` admission check used by the GIF).
- `lib/src/contract/ticker_mode_source.dart` (new, exported `TickerModeSource`, R11) and `lib/src/runtime/motion/ticker_mode_source_registry.dart` (new, internal, nullable like `Model3dSourceRegistry`; installed by `Engine.initialize`, frozen by `EngineCatalog.freeze`, reset by `resetEngineForTest`). `Sdui.initialize` forwards it. The test host implementation (`test/support/test_ticker_mode_source.dart`, written against 3.50) is installed by `Engine.initialize` call sites in tests and by `pumpEngineTemplate` for bare mounts.
- `lib/src/runtime/wrapper/viewport_visibility.dart` (new, not exported): pure functions split from the private visibility helpers in `wrapper/motion.dart`.
- Modified: `motion/_base.dart` (`MotionPlan.fps`), `widget/catalog/custom/animated_text/animated_text_effects.dart` (copy `fps`), `ir/model/directive/morph_directive.dart` (`fps`), `compile/compiler/template_compiler.dart` (`_fps` key, `motion_fps_v1`), `wrapper/motion.dart` and `wrapper/scope/morph_scope.dart` (`_MorphScopeState` only: mixin swap and policy per R3/R6/R7), `lib/sdui_engine.dart` (export the mixin).
- Docs: `docs/motion.md`, `CHANGELOG.md` 0.31.0. Known limits: 40/50-like mixes are not offered; a paced run started from a Timer may begin up to one pulse late; `pumpAndSettle` returns between pulses of a paced loop; the engine's `indexed_stack` does not mute hidden children (Flutter `IndexedStack` keeps animations).

## Tests

Engine cases (the app GIF cases of R10 belong to the tuk task). Levels: unit = plain `test`, widget = `testWidgets` through the public mixin or the template (`EngineRunner`). "Frames" counts pumps that had a frame scheduled while stepping fake time 1 ms at a time; no test-only seam.

| id | req | input | preconditions | expected | level |
|---|---|---|---|---|---|
| C1 | R2 | `_morph {_to:1,_as:n,_fps:30}` | compile | `MorphDirective.fps == 30`, no error | unit |
| C2 | R3 | `_morph` without `_fps` | compile | `fps == null` | unit |
| C3 | R1 | `_fps` 24, `"x"`, 240 | compile | compiles (no throw), value carried for the runtime to reject | unit |
| C4 | R2 | `_spring: default` + `_fps: 30` | compile | spring kept (not degraded to "no animation") | unit |
| C5 | R2 | `_requires: [motion_fps_v1]` | compile | accepted; in `knownFeatures` | unit |
| C6 | R2 | `_motion {type: fade, fps: 30}` | compile | `fps` reaches the motion params | unit |
| P1 | R1 | `MotionPlan.from({fps: f})`, f in 10,12,15,20,30,60,120 | — | `plan.fps == f` | unit |
| P2 | R1/R3 | no `fps`; 24, 40, 121, 240, 0, -10, `"30"`, 30.5, true | — | `plan.fps == null` | unit |
| P3 | R3 | preset `float` + `fps: 15` | `MotionPresets.expand` → `MotionPlan.from` | every expanded atom's plan has `fps 15` | unit |
| P4 | R3 | `animated_text` motion plan with `fps: 20` | — | `plan.fps == 20` | unit |
| H1 | R4 | one paced repeat at 10 | 1 s | 10 ticks, 10 frames | widget |
| H2 | R4 | 10 + 20 | 1 s | 20 frames; 10 and 20 ticks; every 10-tick shares a frame with a 20-tick | widget |
| H3 | R1/R4 | 15 + 20 | 1 s | 20 frames; 15 ticks of the 15 node | widget |
| H4 | R4 | 20 + 30 | 1 s | 30 frames; 20 and 30 ticks | widget |
| H5 | R4 | 20 + 60 | 1 s | 60 frames; 20 and 60 ticks | widget |
| H6 | R1 | fps null and 120 | 16 ms pumps | a tick every pumped frame (stock vsync), no clock | widget |
| H7 | R5 | paced 10, linear 1 s forward | step | value at each tick = elapsed vsync time / duration | widget |
| H8 | R4 | stop a paced controller while waiting | 1 s more | no tick, no frame; dispose leaves no timer | widget |
| H9 | R4 | A's tick stops B, both due on one frame | — | B does not tick again; no exception | widget |
| H10 | R4 | leg restart inside its own tick (`forward(from: 0)` on completion) at 10 | 1 s | still 10 ticks/s | widget |
| H11 | R9 | app paused (frames disabled) for 1 s, then resumed | paced 10 | no frames while paused; ticks resume at 10/s after resume; time jump read from vsync (no replay) | widget |
| H12 | R10 API | `wantsTick` false | paced 10 | no frame on due pulses; true again → ticks on next due pulse | widget |
| H13/T1 | R11 | `TickerMode(enabled: false)` around a paced node, test contract installed | 1 s | no ticks, no frames; enabled → resumes; both values pass through the contract's `apply` | widget |
| T2 | R11 | `TickerMode(forceFrames: true)`, test contract installed | — | the contract receives the engine's ticker and its `forceFrames` is set | widget |
| T3 | R11 | `TickerMode(enabled: false)`, no contract (bare mount) | 1 s | ticker runs (TickerMode not observed) | widget |
| T4 | R11 | `Engine.initialize(tickerMode: x)`; `Sdui.initialize(tickerMode: x)` | — | registry holds `x` and is frozen; the facade forwards it. Omitting the argument is a compile error by signature (no runtime test) | unit |
| H14 | R4 | live rate change 10 → null → 10 → 30 without restarting the controller | — | rate follows each change; controller keeps its run (no restart) | widget |
| H14b | R4 | lone ticker 10 → 60 mid-interval | — | first tick within 18 ms; then 60/s | widget |
| T5 | R11 | node reparented (GlobalKey) from `TickerMode(enabled: true)` to `TickerMode(enabled: false)`, contract installed | — | no ticks after the move | widget |
| T6 | R9/R11 | `TickerMode(forceFrames: true)`, contract installed, app paused | 1 s | ≤ 11 ticks (no spin) | widget |
| H15 | R4 | start a paced 10 node from a Timer | clock idle | first tick within one pulse (100 ms); in practice on the next frame, since an idle clock pulses when it starts | widget |
| A1 | — | two tickers from one State | debug | assertion error (single ticker) | widget |
| V1 | R6 | endless `_motion` in a `ListView`, scrolled out then back | `fps: 120` (display rate) | no frames while out; back → continues from its elapsed-time phase (no restart) | widget |
| V2 | R6 | layout-only move out of view (padding change, no scroll) and back | — | pauses, then resumes | widget |
| V3 | R6 | one-shot `_motion` scrolled out mid-run | — | completes while offscreen | widget |
| V4 | R6 | no ancestor scrollable | endless | never paused | widget |
| V6 | R6 | sliver in an inner scroll view placed outside the outer viewport | — | not visible | widget |
| V7 | R6 | box at y 50–300 in an inner viewport at y 150–250, outer viewport y 0–100 | — | not visible (each viewport overlaps the box, but nothing survives both) | widget |
| V5 | R6 | node reparented (GlobalKey) from an offscreen list slot to outside the list | — | resumes ticking | widget |
| M1 | R3 | `_motion` endless without `fps` | 1 s | 20 frames | widget |
| M1b | R3 | endless with `repeat_delay`, no `fps` | 1 s | 19–21 frames | widget |
| M1c | R3 | endless `fps: 60` | 1 s | 60 frames | widget |
| M1d | R3 | endless `fps: 120` | — | a frame every pump (display rate) | widget |
| M1e | R3 | one-shot without `fps` | — | a frame every pump | widget |
| M1f | R3 | `repeat: 3` without `fps` | — | a frame every pump | widget |
| M2 | R3 | `_motion` endless `fps: 10` | 1 s | 10 frames | widget |
| M3 | R6 | `repeat: 3` scrolled out | — | keeps running offscreen (not endless) | widget |
| M4 | R7 | `on: both` endless entrance, exit while offscreen | presence exit | exit runs to completion offscreen at the display rate (not the item's `fps`) | widget |
| M4b | R7 | `_if` slot with `on: exit` fade, 250 ms, `fps: 10`, turned off | presence removal | the last frame the leaving content shows is the exit's end (opacity < 0.05) | widget |
| M5 | R7 | template update `fps` 10 → 30 | running | 30 frames/s after the update | widget |
| M5b | R5/R7 | template update `repeat: true` → `repeat: 2` (`duration: 100`, `repeat_delay: 50`) | running | the restarted run ends: no frames 1 s later, value 1 | widget |
| M6 | R5 | `fps: 10`, `duration: 250`, `repeat_delay: 100`, 4 legs | — | legs start 350 ms apart (± one pulse, no accumulating overshoot) | widget |
| M6b | R5 | `fps: 10`, `duration: 250`, `repeat_delay: 20`, 4 legs | — | legs start 270 ms apart (± 3 ms) | widget |
| M6c | R5 | `fps: 10`, `duration: 30`, `repeat_delay: 20`, 6 legs, with and without `reverse` (each tick skips legs) | 1 s | no exception; last frame at 280 ms + at most one pulse; ends at 0 with reverse, 1 without; no running animation | widget |
| M6d | R5 | same, endless with `reverse` | 1.2 s | no exception or synchronous re-entry; still 10 ticks/s | widget |
| M6e | R5 | `fps: 10`, `duration: 250`, `repeat_delay: 100`, 6 legs, beside another endless 10 fps ticker (busy hub) | — | legs start 350 ms apart (± 3 ms), first-to-last 1750 ms (± 3 ms) | widget |
| M7 | R1/R3 | endless without `fps`; with `fps: 30`; `repeat: 2, fps: 24` | debug log captured | no log; no log; one "unsupported" log and display rate | widget |
| M7b | R1/R3 | endless `fps: 24` | 1 s, debug log | 20 frames; one "unsupported" log naming fps 20 | widget |
| T1 | R3 | `animated_text` `wave` (endless); `wave` `fps: 60`; `fade`; `text` with `_motion: float` preset | mounted | ticker limit 20; 60; display rate; every expanded layer 20 | widget |
| F1 | R2 | `_morph _repeat _fps: 15` | 1 s | 15 frames | widget |
| F2 | R6 | `_morph _repeat` scrolled out; non-repeating `_morph` scrolled out | — | repeat pauses; one-shot completes | widget |
| F3 | R7 | template update changing only `_fps` | running | new rate, value not restarted | widget |
| F4 | R2/R8 | `_spring` + `_fps: 10` | — | spring ticks every frame; one "ignored" log | widget |
| F4b | R2 | template update adds `_fps` to a mounted `_spring` | debug log | one "ignored" log | widget |
| F1b | R3 | `_repeat` without `_fps` | 1 s | 19–21 frames | widget |
| F1c | R3 | `_repeat` `_fps: 120` | — | a frame every pump | widget |
| F1d | R3 | non-repeating `_morph` without `_fps` | — | a frame every pump | widget |
| F5 | R1/R3 | `_repeat` without `_fps`; `_fps: 24` | debug log, 1 s | no log; one "unsupported" log naming fps 20, 19–21 frames | widget |

Existing tests that relied on an endless loop running at the display rate without a key set `fps: 120` explicitly (listed in the implementation report).

### Implementation notes (engine, 2026-12-03)

- The "only typos fail" debug lines (unsupported value, `_fps` under `_spring`) are logged by the runtime layer that reads the value (`MotionWrapper`, `MorphScope`, `SpringMorphScope` init), once per node and note, not by the compiler: the compile stage must stay free of Flutter and the runtime (`test/architecture_boundary_test.dart`), and `EngineLog` is runtime. `MorphDirective.fps` therefore carries the `_fps` value as written (like `curve`); the runtime keeps supported values.
- The clock defers its stop to the end of the current task when demand reaches zero, so a ticker restarted from its own tick (a repeat leg) keeps its slot on the grid; a clock started from idle pulses at once, so a run starting from rest is not held back by a pulse.
- In the background the clock hands every waiter (not only due ones) to Flutter before stopping: a waiter left behind would have no timer to wake it after resume.
- Review repair (2026-12-03): the debug note for an unlimited endless repeat (review finding 10) was a runtime log; it was removed with the 20 fps default (R3), which leaves nothing to warn about. Re-arming for a faster limit (R4) cannot measure time since the latest pulse without a clock dependency, so the grid may lag wall time by up to one old interval once; slots stay relative to it.
- Re-review repair 2 (2026-12-03): counted/delayed repeats drive the controller with one `Simulation` (`_Legs` in `wrapper/motion.dart`) via `animateWith` instead of chaining `forward`/`reverse` from status notifications and timers; the status listener is gone. The run's simulation ends with status `completed` even when a reversed run ends at 0 (nothing reads that status). The delay hold uses `ClockedTickerProviderStateMixin.tickerHeld`, and a timer only wakes the ticker: its clock may differ from vsync time, which can shift when the next frame is requested but not which leg it shows.
- Known limit (final review finding 5, not fixed): on a Flutter 3.50 host that lets a ticker force frames while frames are disabled, the background hand-off releases every waiter on the finest live pulse, so a slower forced ticker can tick at a faster concurrent ticker's rate. Fixing it means redefining R9's hand-off (which waiters to keep, when the timer may stop, what happens to a waiter `wantsTick` keeps waiting); tuk (Flutter 3.38, no `forceFrames`) is unaffected.
