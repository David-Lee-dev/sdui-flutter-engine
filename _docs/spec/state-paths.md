# State paths — design v3 (0.33.0, approved scope)

## 01. Document control
State-path part of the 2026-12-08 revision. Path reactivity and writes are both in scope by user decision.

## 02. Problem and goals
Independent observers of sibling fields should update independently. Templates should be able to patch a section or wallet field using a dotted key.

## 03. Scope and exclusions
Scope and global JSON map paths for expression reads and `set` writes. Input binds and loop write-back keep their 0.32.1 flat-key behavior, including rejection of dotted literal input binds. [G7](global-state.md#07-functional-specification) defines additional protection for the global root. Lists are atomic. The [global contract](global-state.md) owns host API and command behavior.

## 04. Users and scenarios
A section writes `sections.payback` and a wallet updates `wallet.tukPoint`.

## 05. Evidence and constraints
Verified at **0.32.1 (8979742)**. Paths below are relative to `lib/src/`.

- Verified 0.32.1: `ir/expression.dart:14,154–333` collects root identifiers. `ir/model/directive/plain_directive.dart:41`, `ir/model/directive/condition_directive.dart:32`, `ir/model/directive/switch_directive.dart:26`, `ir/model/directive/loop_directive.dart:50` and `ir/model/directive/morph_directive.dart:92` carry root sets or unions.
- Verified 0.32.1: observers in `runtime/interpreter/building/observer/` subscribe via `env.listen(directive.roots)`: plain:28, condition:32, switch:34, loop:301. `runtime/wrapper/scope/morph_scope.dart:112,324` has two subscriptions (to/trigger) after the frame-clock change. Press frames forward unowned dependencies (`press_scope.dart:74–77`), presence wraps an existing subscription (`runtime/wrapper/presence.dart:689–690`), and `wait` watches expression roots (`action_host.dart:232–248`).
- Verified 0.32.1: store commit, equality, normalization and key-only delivery are documented in [the store baseline](state-store.md#05-evidence-and-constraints). Scope, map, press and morph frames own roots and forward unowned ones (`scope_environment.dart:42–65`, `map_environment.dart:25–27`, `press_scope.dart:74–77`, `morph_scope.dart:487–490`). Presence delegates to its inner environment rather than routing owned paths itself (`presence.dart:676–690`).
- Verified 0.32.1: `set` writes to the defining scope (`template_validator.dart:243–248,633–642`, `runtime/driver/set_driver.dart:12–14`). Bound reads use the nearest claiming environment, but writes search for the nearest `ScopeEnvironment` (`scope_binding.dart:11–32`). Bound inputs resolve `bind` through props, while loop write-back reads raw literal `wrapParams['bind']` or infers a bare source (`compile/template_validator.dart:404–407`, `runtime/interpreter/building/observer/loop_observer.dart:250–286`). The loop validator checks the wrap name but currently does not check its binding (180–211); the inline wrap map is compiled by `template_compiler.dart:1410–1438`.
- Verified 0.32.1: state declarations require `^[A-Za-z][A-Za-z0-9_]*$` (`compile/compiler/template_compiler.dart:545` and 824–834). EngineRunner accepts raw rootData keys ([G10 baseline](global-state.md#05-evidence-and-constraints)). Loop frames and widget-provided variables can be backed by `Scope.ofState` (`loop_observer.dart:46–48`, `runtime/interpreter/building/node_builder.dart:278)); the frame's Flutter type alone does not identify a writable declaration.

## 06. Requirements index
P1–P3a dependency collection/routing, P4–P5 diff/delivery, P6–P7 semantics, P8 and P11–P14 writes/gates, P15 global baseline. Details in §07, acceptance by matching IDs in §08.

## 07. Functional specification

### Dependency paths

- **P1.** Record immutable segment-list dependency paths alongside existing declaration roots. Static member chains and string-literal indexes extend a bare binding: `a.b.c` and `a['b'].c` yield the same path. `a['x.y']` and `a.x.y` remain distinct. A dynamic or numeric index stops extension at its target prefix and adds its index expression's dependencies, if any (`a.b[k].c` reads `a.b` and `k`). Later dynamic index expressions contribute their own dependencies even after extension stopped. For member/index on a computed target (`(a ?? b).c`, function result, ternary, slice), retain the target expression's full dependencies and any index operands without pushing suffixes into operands. Bare operands depend on the full path they read. Comprehension sources use the outer lexical scope. Filter alias reads from the body and predicate only. Keep existing declaration checks. Deduplicate and prune descendants when their prefix is already present.
- **P2.** Directives expose the unions needed by their observers. Preserve each directive's existing dependency ownership and alias filtering by first segment, including loop source/key/wrap roles, press props, and the distinction between morph initialization and its to/trigger subscriptions. Project paths to roots per P12 before subscribing.
- **P3.** Route paths through the existing environment chain by first-segment ownership. Owned aliases mask parents even if their own listenable is null. Cache by a canonical segment-safe path-set key, precomputed for fixed compiled dependency sets. Preserve the existing cache invalidation on scope reparenting. Keep a root-name convenience for internal callers where only a whole key is meant.
- **P3a.** Migrate plain/condition/switch/loop observers, both morph subscriptions, and the action-host `wait` expression. Update forwarding in map, scope, press, morph and presence environments. Preserve the existing exposure of action parameters to watchers through the action host.
- **P4.** At commit, compare old/new normalized values per touched key, combining equality and map diff. Identical subtrees short circuit. A map member add/remove marks its path (including absent versus explicit null), and list/scalar/type changes mark the path atomically. Stop descent at the deepest active subscription under the key, at eight map levels below the stored key, or fold more than 32 changed siblings at a level into their parent path. Emit the parent conservatively when capped. Equality must still distinguish changed from equal at a cutoff. A new subscription initializes from current state so it cannot miss a prior commit before a deferred flush.
- **P5.** A changed path and a dependency overlap when either is a segment prefix of the other. Route only through affected key buckets (and whole-global listeners as applicable), coalesce path sets with the existing build-time scheduler, and notify each affected subscription once per delivery. An observer with a parent-path dependency receives child changes. A change to a whole list notifies readers indexed into it.
- **P6.** Preserve presence freezing for local paths and the existing semantics of press/morph frames, wait and handler shadows. Loop item frame reseeds use their own scope paths. Non-reactive aliases remain correct through the enclosing rebuild and lexical shadowing. Rebuilding an enclosing observer may still build descendants; isolation applies to independent observations.
- **P7.** Pure bindings must see every relevant committed change. Legacy templates retain root-level incidental refresh behavior. For opted-in paths, application functions must declare dependencies through expression arguments. The compiler’s existing root sets provide the compatibility projection and a baseline for regression checks.

### Writes and feature gates

- **P8.** In opted-in `set`, parse a dotted local key as an identifier root and identifier members. The first segment must be writable in the defining action scope under the existing `set` rules. Keep the distinction between root-data writable bindings and explicit scope actions, whose writable set currently comes from their own `_state`. Validate path grammar, ownership and overlapping entries at compile time. A pair overlaps if either path is a prefix of the other. At runtime stage one atomic update for the local patch using current stored values. Copy only modified map ancestors, grouping updates that share an ancestor. Create absent intermediate members. Existing null, scalars and lists at an intermediate segment fail with `DriverError('STATE_PATH_CONFLICT')`. A null leaf is assigned explicitly. An untouched adjacent member retains its value. A rootData override wins at runtime, so a scalar override conflicts even if the original `_state` default was a map.
- **P11. Global routing in `set`.** With `global_state_v1`, route a key to the global store when its first dot segment equals the configured root. All other keys follow scope-state validation and writes. Global keys require no `_state` declaration. Reject the bare configured root at compile time. The segment grammar in P13–P14 applies to both forms:
  - `global.wallet` replaces a top-level global key. Null removes it under [G1](global-state.md#07-functional-specification).
  - `global.wallet.tukPoint` patches a member and requires `state_path_v1` (P12). Create an absent top-level key as a map and apply P8's intermediate and null-leaf rules. Assemble top-level replacements at FIFO dequeue against current committed values, then pass only top-level keys to the backend. Reject a malformed patch before calling the backend.

  Apply P8's overlap check to global targets at compile time, including whole-key and descendant pairs. Without `global_state_v1`, the configured root follows ordinary scope-state validation for flat and dotted targets, including P12's legacy exact-key behavior. See [G5](global-state.md#07-functional-specification) for command sequencing and results.
- **P12.** Declare `state_path_v1` at the template root for local path-granular observation and dotted writes. `global_state_v1` alone enables dependency paths rooted at the configured global name, since this also promises per-field wallet observation. Global dotted writes require both gates. Without `state_path_v1`, local observations project to roots. Preserve exact flat dotted keys already writable through rootData in legacy local `set`. Undeclared dotted `set` targets receive a gate or ownership diagnostic. Gate-specific validation must not re-interpret a legacy flat key or make previously accepted non-feature actions fail.
- **P13.** Write segments cannot encode list indexes, numeric keys, index expressions, escapes or empty segments. Replace lists as values. Reject invalid path syntax before dispatch, with the offending key in the diagnostic.
- **P14.** For dotted writes use `^[A-Za-z][A-Za-z0-9_]*$` for the root and `^[A-Za-z_][A-Za-z0-9_]*$` for subsequent segments. A rootData key that is not a valid identifier is ineligible as a dotted-path root, and a literal dotted rootData key cannot shadow a parsed path. Reads retain literal string index access to arbitrary member names. [G1](global-state.md#07-functional-specification) defines how host writes address literal top-level keys.

### Global dependency baseline

- **P15.** Global observation uses P1–P5, with the first stored key at segment two, and one delivered baseline per observed key. Initialize a key's baseline from the current value when its first observer attaches. Fetch and normalize changed keys on source events, compare to that baseline, advance it before publication, and release it when observation ends. An early direct read only updates the read cache. For delayed or coalesced events, compare the last delivered value with the latest committed value available at processing time. Unchanged latest values need no keyed delivery. Bare-root observation relies on real-change events and needs no enumeration or baseline per key. This replaces former G7b synthetic member roots.

## 08. Acceptance criteria

| AC / requirement | Boundary and test case | Observable result |
|---|---|---|
| AC-P1a / P1 | Expression compilation, static chain, literal dot-bearing key, dynamic/numeric index, computed target | Segment sets follow P1, including a second dynamic index after the first and distinct string key spelling. |
| AC-P1b / P1 | Compile a comprehension with an alias that shadows an outer root also used by its source | Alias dependencies disappear only from the body/predicate. |
| AC-P2 / P2 | Mount independent condition, switch, plain and loop observers using nested fields | Each observes only its own inputs; a frame alias does not subscribe to unrelated outer data. |
| AC-P3 / P3 | Reparent a mounted scope with a same-named root in both parents | Subscription rebinds to the current lexical owner; old parent writes no longer trigger it. |
| AC-P3a / P3a | Drive a nested `wait.until` and both morph variants through sibling then target updates | Wait settles only on its predicate, morph transitions on its target/trigger, and matching press aliases stay reactive. |
| AC-P4a / P4 | Commit sibling map edits, an equal replacement, a present-null add, and a list replacement | Sibling and whole-map reads follow prefix overlap, equal commit is silent, null addition reaches membership reads, list-index readers refresh. |
| AC-P4b / P4 | Independently cross the depth cap and breadth cap; attach a listener before a scheduled flush | Deep applicable readers see current data and no change is lost when a parent path is used. |
| AC-P5 / P5 | Commit disjoint sibling patches during build to a subscriber of both | One coalesced publication, unrelated subscribers unchanged. |
| AC-P6 / P6 | Reseed one loop frame and update local state during presence exit | Active content gets the relevant changes; exiting local content retains its values. |
| AC-P7 / P7 | Mount the same local template with and without the path gate | Evaluated values agree; legacy sibling writes can cause the same incidental reevaluation as on 0.32.1. |
| AC-P8a / P8 | Run one `set` with two disjoint dotted paths, missing ancestors and a null leaf | Both changes publish atomically, maps are created, and the null member exists. |
| AC-P8b / P8 | Compile an overlapping patch and an undeclared or ancestor-only `set` | Compile rejects each on the offending command. |
| AC-P8c / P8 | Run against a rootData scalar, explicit null or list intermediate along with another valid write | `_error.STATE_PATH_CONFLICT` runs and neither change is committed. |
| AC-P11 / P11 | Dispatch two sibling global `set` writes to an undeclared wallet while the first backend call is pending | FIFO preserves both sibling values. Backend receives only top-level keys. |
| AC-P11-bare / P11 | Compile a global-enabled `set` with the bare configured root as a key | Compile rejects a whole-root write. |
| AC-P11-overlap / P8, P11 | Compile one `set` with both `global.wallet` and `global.wallet.tukPoint` and both gates enabled | Compile rejects the overlapping targets. |
| AC-P11-featureless / P11 | Run a featureless template with `global` declared as scope state, then compile the same write without the declaration | The declared key updates locally with no backend write. The undeclared target fails ordinary validation. |
| AC-P11-custom / P11 | Enable global state with a custom root `shared`, then `set` `shared.wallet` and a declared local `global` key | Only `shared.wallet` reaches the backend. |
| AC-P12 / P12 | Compile local dotted writes without the path gate and a global member write with the global gate alone | New member syntax fails. Legacy exact flat local rootData keys remain writable without the path gate. |
| AC-P13 / P13 | Compile numeric/index/empty segments and replace a complete list at a valid leaf | Invalid forms fail compile; valid replacement succeeds. |
| AC-P14 / P14 | Supply a literal dotted rootData key and a writable identifier root with the same dotted spelling | With opt-in, patch reaches the identifier root's member, not the flat key. Literal bracket reads preserve arbitrary map keys. |
| AC-P15 / P15 | Read new wallet in `_then` before a delayed source event, with mounted wallet sibling and whole-root observers | Changed field and whole-root readers refresh; untouched sibling does not rebuild. |

## 09. Performance and observability
A path patch allocates shallow copies of the modified map ancestors plus normalization for new input. Reuse validated unchanged descendants and skip them by identity during diff. The cost includes the widths of the copied maps and the number of affected observers. Whole replacement can require a structural equality walk. Conflict reports name the path and source location without serializing the state payload.

## 10. Implementation plan
Add segment paths in existing IR/directives, compiler collection and runtime environment/wrapper routing. Use existing scope storage and a shared map patch operation in runtime environment/scope for `set`. Land path observation with `state_path_v1` before enabling dotted local mutations. [Release sequence](global-state.md#10-implementation-plan).

## 11. Verification and release
Baseline source inspected. Acceptance cases are planned. No implementation or test code is part of this draft.

## 12. Open decisions and history
### Changes since 2026-11-23
Local and global dotted `set` writes move into scope. Explicit null blocks intermediate traversal and is valid at a leaf. Local path reactivity becomes opt-in to preserve exact legacy refresh behavior. P15 replaces the global-only synthetic roots mechanism. No unresolved path-write policy.

## 13. References
[State storage](state-store.md), [Global state](global-state.md), [expression IR](../../lib/src/ir/expression.dart), [template validator](../../lib/src/compile/template_validator.dart).
