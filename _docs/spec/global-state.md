# Global state — design v7 (0.33.0, approved scope)

## 01. Document control
Global-state part and release entry point for 0.33.0. The user chose prefix-based `set` routing on 2026-12-09. The user approved the implementation scope on 2026-12-09.

## 02. Problem and goals
Share reactive state across mounted screens, modals and overlays. Keep wallet field subscriptions independent, handle large host-written lists per key, and let the host clear state at the account boundary.

## 03. Scope and exclusions
Global state is in-memory by default with no key/schema declarations. Hosts may own persistence through a custom implementation. This revision includes [state paths](state-paths.md) and [per-key storage](state-store.md). App and API-server template changes are consumer work, as are persistence and per-key access policies. The engine trusts templates using this capability.

## 04. Users and scenarios
- Wallet GraphQL `_then` and host resume write `tukMoney`, `referralTukMoney`, `tukPoint`, `pendingTukMoney`, `pendingTukPoint`, `referralTotal` and `todayAffiliateTotal` under `wallet`. Independent consumers of `wallet.tukMoney` skip a `wallet.tukPoint` update.
- Offerwall SDK keys hold long lists. The app's boot prefetch, login and refresh write them through Dart. Templates only read those keys by convention.
- A template queries partners when `${global.partners == null}`, then stores the result. This is cache-first, with no built-in single flight or expiry. Concurrent first mounts may query twice.
- LuckyTuk consumers share `luckytuks`. An apply mutation or deadline triggers a replacement; mounted consumers observe it.
- Logout/account switch awaits atomic clear. Mounted surfaces then observe empty state. An old GraphQL action that resumes after clear cannot repopulate the store.

## 05. Evidence and constraints
Verified at **0.32.1 (8979742)**. Paths below are relative to `lib/src/`.

- Verified 0.32.1: `runtime/interpreter/expression_evaluator.dart:63–88` looks up a root at the nearest owner and evaluates members/indexes on its value. `ir/expression.dart:347–349,715–728` allows underscores in identifier lexing but rejects a leading underscore for expression roots.
- Verified 0.32.1: `runtime/wrapper/scope/scope.dart:93,119–122,168–171` uses inherited environment or no parent, with empty fallback in retention. The four observers use their own empty fallback and root subscriptions ([P baseline](state-paths.md#05-evidence-and-constraints)). `runtime/environment/scope/scope_environment.dart:27–30,42–65` caches ownership routing and clears combined entries on reparent. `runtime/wrapper/presence.dart:676–690` memoizes reads by root and gates notification from the inner environment.
- Verified 0.32.1: `compile/compile.dart:13–17,52–59` returns directive, count and transition. `compile/compiler/template_compiler.dart:147–185,275–303` consumes root `_requires`; it includes the animated_text gate and a wait scanner that descends into `_dismiss`. `compile/template_validator.dart:52–62,665–676` declares rootData writable and validates then/error/always but skips dismiss flows.
- Verified 0.32.1: `runtime/driver/modal/modal_driver.dart:57–65` inserts in the captured opener overlay; `runtime/driver/modal/modal_frame.dart:286–291` mounts a subtree with modal data and `engine_runner.dart:137–145` provides its separate runner. Anchored overlay uses OverlayPortal (`runtime/widget/catalog/custom/anchored_overlay_widget.dart:124`). Anchor flight items compile separately through `Compile.build` and its registry fallback and swallow exceptions (`runtime/widget/catalog/custom/anchor_scope_widget.dart:182–185,211–225`, `compile/compile.dart:42`); bare runner uses `Engine.snapshotCatalog()` (`engine_runner.dart:198–203`).
- Verified 0.32.1: `engine_runner.dart:264–284` merges rootData over root scope state or mounts it in a plain state layer. URL query flows via `shell/sdui_screen_page_builder.dart:127` and `shell/screen_page.dart:182–187`. Modal params become data by the preceding route.
- Verified 0.32.1: `runtime/driver/set_driver.dart:12–14` already returns a future and commits resolved parameters synchronously through `StateWriter`. `runtime/driver/external_driver.dart:37–39` maps an external `CommandFailure`. `runtime/wrapper/scope/action_host.dart:334–382,445–465` routes `DriverError` and catch-all failures. `action_host.dart:201–211,295–303,407–415` runs same-batch commands concurrently and resolves ordinary params separately in foreground and background, preserving watched expressions.
- Verified 0.32.1: architecture policy in `test/architecture_boundary_test.dart:266–310` allows runtime to import impl and compile, root to import runtime/contract/compile but not impl, and compile to import IR only. Tests reset the boot catalog via `lib/testing.dart:49–50` and `engine.dart:159`.
- Server compiler impact is an inference from the stated composition-only role of `@oddquestlabs/sdui-template-compiler`. Expression paths keep existing syntax, and `set` keys and feature flags are ordinary template data. Pass-through composition therefore needs no package change. Any downstream allowlists or lint rules would need separate confirmation. No external repository or package was inspected.

## 06. Requirements index
G1–G3 backend and host API, G4 reads, G5 writes, G6–G10 compilation, G11–G14a runtime and reset, G15 release. G7b is retired in favor of [P15](state-paths.md#07-functional-specification). Acceptance follows matching IDs in §08.

## 07. Functional specification

- **G1.** Export `GlobalState` as a contract in `lib/src/contract/global_state.dart`. Its public members are synchronous `Object? read(String key)`, `Iterable<String> get keys`, asynchronous `Future<void> write(Map<String, Object?> values)` and `Future<void> clear()`, and `Stream<Set<String>> get changes`. Reads return committed immutable JSON; missing keys return null. Host write keys are literal strings and top-level null removes a key. Clear removes all keys in one transaction. Writes and clears commit atomically in call order. Successful completion means reads see the committed operation. Failed operations leave the previous state intact and emit no change. A custom backend may throw `CommandFailure(code, message, data)`. Publish one broadcast event with the actual changed keys after each real commit, synchronously or asynchronously, never an empty or structurally equal update. `keys` enumerates current present keys without building a values snapshot. Return stable value identities until that key changes.
- **G2.** Export `MemoryGlobalState` in `lib/src/impl/memory_global_state.dart`, with optional initial key map (default empty). Validate finite JSON with string map keys and existing supported depth, copy untrusted input into immutable values, stage all values before publishing, and reject invalid input with `ArgumentError`. Skip structurally equal updates and absent removals. Keep top-level storage mutable and update per key. Clear may enumerate current keys once to produce its one removal event. Boot stays in memory by default.
- **G3.** `Engine.initialize` and `Sdui.initialize` accept `GlobalState? globalState` and `String globalStateRoot = 'global'`. Validate on both boot paths before configuration side effects. The root matches `^[A-Za-z][A-Za-z0-9_]*$`, excluding expression keywords (`true false null and or not in for if else`) and handler temporaries (`event data error`). Share the keyword inventory with IR. Reject a non-broadcast source. Expose `Engine.globalState` as the active coordinated `GlobalState` handle; hosts read, write and clear through it even with a supplied backend. Before boot, the accessor can lazily obtain the bare-mount default; initialize without an override retains that default instance. Install the override before mounting app templates. After installation, consumers obtain the active handle and the app routes its asynchronous producers through it, including custom sources. Standalone `MemoryGlobalState` also works directly. A configured backend must not commit independent writes around the coordinator, as that would invalidate atomic read-modify-write ordering. Feed externally sourced application data through the active handle.
- **G4.** `${<root>.key}` (e.g. `${global.wallet.tukPoint}`) and `<root>[k]` read one top-level key, then normal expression rules apply to its value. A bare root is a read-only live map supporting `in` and `len()`. Enumeration is lazy. A string literal index can address a key containing a dot; a non-String index returns null. Comprehensions keep the engine's existing list-source rule. Subscription semantics live in P1–P5 and P15.
- **G5.** Templates write shared state with `set` using the configured root prefix. [P11](state-paths.md#07-functional-specification) defines routing and patch rules. For a `set` containing global writes, resolve values at dispatch and validate and normalize both portions before submitting the global portion to the host handle's FIFO. Await the global commit, then synchronously commit any staged local portion before completing the command. This gives the template an all-or-nothing result and lets `_then` read both commits. If the global portion fails, the local portion stays unchanged and the command enters `_error`. Map `CommandFailure` to `DriverError` for the existing `_error[code]` and fallback behavior. Uncoded failures select `_error._`. Account-boundary rejection uses `GLOBAL_STATE_CLEARED` (G5a). A failed entry leaves the queue available for subsequent entries. Parallel `coins + 1` expressions still evaluate outside the FIFO and can lose updates. A local-only `set` keeps the 0.32.1 synchronous commit timing with no FIFO step or failure for valid inputs. Every successful `set` returns null as `data`.

  Replace the whole wallet with the global feature gate:

  ```yaml
  - _type: set
    global.wallet: '${data.me}'
  ```

  Patch one wallet field and update the declared local `loading` key with both gates:

  ```yaml
  - _type: set
    global.wallet.tukPoint: '${data.p}'
    loading: false
  ```
- **G5a.** The handle's clear marks an account generation boundary at submission. Let an already-started write finish, reject older pending writes and subsequent global writes from older action invocations with `GLOBAL_STATE_CLEARED`, then clear the backend in the FIFO. Capture generation at action invocation, propagate through awaits, nested handlers and background work, and keep it independent of current widget mount state. Reject additional writes while a clear is pending or has failed, until a clear succeeds. After success, direct reads see empty state before the handle completes and mounted observers update through the normal scheduler. On failure, report to the host, retain backend state and keep older writes invalidated. The host can retry clear before activating the next account. The host must cancel or discard results of its own pre-clear asynchronous jobs before submitting further writes. Values already copied into unrelated local scope or request payloads are outside the global store; replace account-specific screens/flows at the account boundary.
- **G6.** `global_state_v1` enables global access per compile root. A modal and an anchor flight item declare their own gates. Pass the declared features through the existing root compile result to mount. Without the gate, the configured name remains an ordinary identifier and a missing declaration can add a feature hint. See [P11–P12](state-paths.md#07-functional-specification) for `set` target validation. Reject unknown gates through existing handling.
- **G7.** In global-enabled templates the configured root is an outer declared read-only binding. Reject introducing the name in `_state`, effective loop aliases (including default `item` and `index`), morph aliases, press aliases, `_provides`/widget-provided declarations, or comprehension variables. Reject literal `bind` and literal or inferred loop write-back targets whose first segment is the configured root. The list-only loop cannot use the bare root as its source. Apply this validation only to global-enabled templates.
- **G8.** Carry the configured name in `LanguageCatalog` (default `global`) through constructor, boot and registry snapshots. Keep the compile-side setting with the existing schema registries. Boot and reset keep the compile-side configuration and runtime handle aligned.
- **G9.** For newly gated templates, validate `_dismiss` recursively using the same lexical declarations as its runtime branch. Scan all flows, including nested `_then`, `_error`, `_dismiss`, `_always`, lifecycle and background commands, for gated syntax even when the root omits its gate. In a legacy template enforce only detection of new gated forms in previously unchecked branches; keep other legacy dismiss behavior. Treat nested independently compiled templates as distinct roots.
- **G10.** When G6 is enabled, omit any colliding rootData key from compile declarations and from both runner seed branches, and log the omission. Apply to URL query and modal data. With no gate preserve rootData exactly.
- **G11.** `GlobalEnvironment` owns the global root and returns a lightweight read-only map view. Each keyed read consults committed `GlobalState.read(key)` directly and reuses normalized content by raw identity, so delayed events cannot leave `_then` or an immediate host read stale. A changed raw value is normalized at most once per cached identity. Invalid backend JSON reads as null and logs once per cached identity. Membership and lazy key enumeration report backend presence without normalizing values. For malformed backend data the present key therefore reads as null, while valid top-level null writes remove a key. Key enumeration by itself never reads or traverses large lists. Source events invalidate only affected read-cache entries whose identity changed and feed P15 through the Flutter scheduler. Retain the map identity until a real event is processed, then create a fresh view. Retained old views stay live. Keep one broadcast listener per installed backend, log stream errors/close without throwing into build, and never couple cache refresh to delivery history.
- **G11a.** After resolution and before dispatch/telemetry, both action-host command paths replace any live global view in resolved parameters with a normalized immutable snapshot, including views nested in maps or lists. Walk only when the template can supply a global view, and do not reinterpret watched expressions. This covers `set` values such as `local: '${global}'`, network, app storage, custom commands and modal params. A driver that echoes parameter values in `data` thus cannot leak a live view. Host functions and widget props may receive the live map and must treat it as read-only.
- **G12.** Mount the opted-in environment at each compile boundary through the existing scope layer (ahead of inherited owners for the configured root and forwarding all other names), before mounting root state/actions. Mount the same boundary for anchor flight items. Featureless compile roots preserve the inherited lexical chain while excluding engine-owned global projections. Use the same boundary routing for reads and subscriptions, so inherited ordinary roots with the same spelling and unrelated anchors remain visible. Scope-less observers inside an enabled root can read the binding without a widget above the Navigator. Presence continues freezing local values, but its already-read global root view stays live and its exiting notifications are held as today. Document this difference.
- **G13.** Use the EngineLog `global` tag for dropped collisions, malformed backend JSON and stream failures. Log paths/keys without value payloads. Keep the current `SduiErrorScope` set.
- **G14.** Reset via `Engine.resetForTest` (and thus `resetEngineForTest`), cancelling the backend subscription and pending delivery, invalidating old handles/queued operations and resetting the compile root setting. In-flight old completion must never affect a new handle.
- **G14a.** Preserve anchor flight's no-op behavior for an invalid/missing item. Log compile errors for opted-in or attempted global usage so missing item gates are diagnosable.
- **G15.** In the implementation/release phase update state, expressions, [`docs/commands/set.md`](../../docs/commands/set.md), concept docs, README contract list, spec index, pubspec and CHANGELOG for 0.33.0. Roll out gated templates only to capable clients. Publishing requires separate user approval.

## 08. Acceptance criteria

| AC / requirement | Boundary and test case | Observable result |
|---|---|---|
| AC-G1a / G1 | Standalone backend write/read/keys/stream with multiple keys and two listeners | One atomic successful event, both listeners read the complete commit, both see removal. |
| AC-G1b / G1 | Inject backend failure in a multi-key write | Old snapshot remains and no change event fires. |
| AC-G2 / G2 | Default backend seeded, equal write, non-JSON patch, recreate instance | Equal write is silent; invalid patch changes nothing; fresh default is empty and caller mutation cannot mutate stored JSON. |
| AC-G3a / G3 | Both boot entry points with invalid roots or non-broadcast backend | ArgumentError before config changes; retry with valid settings works. |
| AC-G3b / G3 | Access default and injected handles from Dart and write/read offerwall list | Handle addresses active backend and mounted reader refreshes on host write. |
| AC-G4-cache / G4, G5 | Mount a partner cache-first template twice, then replace LuckyTuks after apply and after a deadline | First completed query supplies a shared cache for the later mount; independent LuckyTuk readers observe both replacements. |
| AC-G4 / G4 | Template reads missing key, literal dot-bearing key, dynamic index, membership, length and list comprehension | Expected values; single-key reads do not enumerate keys. |
| AC-G5a / G5, P11 | After a network command, use `set` to replace a whole global key and remove another with null, under delayed and synchronous change events | `_then` immediately reads the replacement and observes the removal. `data` is null. |
| AC-G5b / G5 | Run coded then uncoded failures, followed by valid write | Correct handlers, no failed patch applied, queue recovers. |
| AC-G5-mixed-success / G5 | Dispatch a mixed `set` against a controllable backend and hold the global write pending | Local value stays old while pending. After success both values are visible in `_then` with null `data`. |
| AC-G5-mixed-failure / G5, G5a | Reject the global portion of a mixed `set` with a backend failure or the clear barrier | Local value stays old. Only the applicable error flow runs, including `_error.GLOBAL_STATE_CLEARED` for the barrier. |
| AC-G5-mixed-invalid / G5 | Dispatch a mixed `set` with valid global values and an invalid resolved local patch | The command fails before global submission. Neither portion commits. |
| AC-G5a-clear / G5a | Queue host clear behind in-flight write and pending old patch, then resume old GraphQL handler | In-flight write settles before removal; pending and resumed writes cannot refill state. Writes attempted while clear is pending are rejected. Clear emits one removal with no partial visibility. New account writes work after success. |
| AC-G5a-failure / G5a | Backend rejects clear | Host sees failure, old commit remains, prior generation cannot write, retry clears successfully. |
| AC-G6 / G6 | Separately compile modal/flight with and without gate | Each root checks its own features. |
| AC-G7 / G7 | Compile all shadow introductions, bare root loops and literal protected binding targets, including custom root `item` and default alias | Protected declarations and targets are rejected with the gate. Without it, the existing lexical and flat binding rules apply. |
| AC-G8 / G8 | Custom configured root on runner, modal and anchor flight | Boot and registry snapshot resolve the same name; bare mount defaults to `global`. |
| AC-G9 / G9 | Put new syntax and invalid dotted targets inside nested dismiss and lifecycle flows | Missing gates or invalid gated targets rejected before dispatch; unrelated legacy dismiss stays compatible. |
| AC-G10 / G10 | Colliding query and modal keys, root scope and plain root | Opted-in read reaches backend with a collision log; featureless mount keeps the original rootData. |
| AC-G11a-read / G11 | Independent wallet, whole-root and offerwall list observers with host edits, delayed changes and builds | Observers follow P15, list key change avoids unrelated reads, and build-time notifications defer safely. |
| AC-G11b / G11 | Backend emits invalid JSON, stream error and then valid recovery | Null and log for malformed key, no build failure, and recovered value becomes reactive. |
| AC-G11a-snapshot / G11a | Pass a live global view as a local `set` value and nested in foreground/background params to network, storage, custom driver and modal, then change global state | Stored local value and captured payload stay fixed. Watched expressions retain their evaluation protocol. |
| AC-G12a / G12 | Write on one route with a second route, modal and anchored overlay mounted | Independent enabled readers update; a legacy shadow in the opener cannot mask an opted-in root. |
| AC-G12b / G12 | Bare enabled roots, featureless nested mount, and a retained presence subtree | Bare mounts share default; nested root obeys its own gate; retained global view can read current values without exit-time notification. |
| AC-G13 / G13 | Produce a rootData collision and a bad source event | Existing tagged logging with no state values. |
| AC-G14 / G14 | Reset with pending old source notification and in-flight write, then reinitialize | New handle and compile root are isolated; old listener is cancelled. |
| AC-G14a / G14a | Try to fly a global item with invalid feature use | Flight stays a no-op and logs the compile error. |
| AC-G15 / G15 | Release docs and compatibility review | Public names, examples, package version and rollout gates agree. Existing engine and tuk app suites pass before publishing. |

## 09. Performance and observability
A fresh list of length N costs O(N) for validation, immutable normalization and worst-case equality. The default backend copies it once, and the adapter may create one normalized copy on its first read or observed event. Repeat reads and same-identity writes of a stored value avoid another traversal. Lists are atomic for path diff. Updating one offerwall SDK may rebuild its readers and whole-root readers. It must not enumerate state or read other SDK lists. Updating a wallet member copies shallow map ancestors and normally rebuilds only overlapping independent observers, with the capped conservative behavior in P4. Profile independent observers on a mounted fixture with multiple long SDK lists and roughly ten wallet consumers. Check normalization counts, affected reads/observer rebuilds and allocation growth as unrelated keys scale. Measure actual timings on-device in profile mode before selecting a millisecond target.

## 10. Implementation plan

| Landing | Gate and observable boundary | Verification before next landing |
|---|---|---|
| 1. Per-key store and normalized identity | Internal, no new gate | AC-S1–S5; existing scope and architecture checks. |
| 2. Segment-based dependency routing and diff | Local observation opts into `state_path_v1`. Other templates still use root subscriptions. Dotted writes remain rejected until landing 3. | AC-P1–P7; widget and scheduler regressions. |
| 3. Local dotted paths in `set` | Extend the same `state_path_v1` within this unreleased sequence. Keep exact legacy flat keys. | Local AC-P8 and AC-P12–P14. |
| 4. Global state and account boundary | Add `global_state_v1` and prefix routing to `set` through `set_driver.dart`, `state_writer.dart` and `template_validator.dart`. Use the existing contract/impl, template compiler, IR and environment/scope layers. | AC-G suite, AC-P11/P15, global AC-P12/P14, AC-S5-set and AC-S6; full engine and tuk app suites with a temporary path override. |

This is a single release sequence. Earlier landings may merge independently with tests green. Publish neither a partial capability nor templates targeting an intermediate build.

## 11. Verification and release
Source and architecture policy inspected at 0.32.1. The checks above are acceptance designs. This is a Markdown-only delivery within the requested write scope. Runtime tests, app tests and profiling belong to implementation.

## 12. Open decisions and history
### Changes since 2026-12-09
The approved dotted-write scope is limited to `set`. Input binding and loop write-back retain flat-key behavior under the existing rules and G7.

### Changes since 2026-12-08
On 2026-12-09 the user chose `set` for all template writes, routed by the configured global prefix (G5, P11). The same revision records mixed-write sequencing and null success data. The coordinated Dart handle and account clear barrier carry forward.

### Changes since 2026-11-23
Retargeted from the original 0.30.0 draft. Path writes are now in scope. Replaced synthetic member roots with P15, added coordinated Dart access and an atomic clear barrier, and kept default memory storage with host-owned persistence. Prior drafts' declared schemas, engine persistence and whole-state snapshots remain superseded.
No product question blocks this design. Implementation verification is the next milestone. Consumer rollout must coordinate host-owned async producers and take account-specific templates out of service during account transition.

## 13. References
[State paths](state-paths.md), [State store](state-store.md), [engine boot](../../lib/src/engine.dart), [runner](../../lib/src/engine_runner.dart), [architecture checks](../../test/architecture_boundary_test.dart).
