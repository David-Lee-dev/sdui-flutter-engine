# State store — design v3 (0.33.0, approved scope)

## 01. Document control
State-store part of the 2026-12-08 revision. Existing v2 draft updated in place.

## 02. Problem and goals
A write to one scope key currently copies the whole storage map. Make incremental writes per-key while preserving scope state and reseed behavior.

## 03. Scope and exclusions
Scope storage, JSON normalization and targeted subscriptions. [State paths](state-paths.md) owns path semantics. [Global state](global-state.md) owns the host contract.

## 04. Users and scenarios
A section updates one key on a large screen. A mount reseeds a screen from changed route data while preserving the current rules for resetting local edits.

## 05. Evidence and constraints
Verified at **0.32.1 (8979742)**. Paths below are relative to `lib/src/`.

- Verified 0.32.1: `runtime/environment/scope/scope_store.dart:12–24,91–109` stores an immutable `ScopeSnapshot`, with per-key reads/contains. A successful non-empty commit builds a full map. Empty/equal or invalid updates never reach that copy (36–55).
- Verified 0.32.1: `runtime/environment/scope/json_value.dart:16–81` copies container inputs to immutable JSON and compares with an identity fast path. `scope_store.dart:45–48` already bypasses normalization for its scalar fast path. State-origin containers currently carry no reusable marker.
- Verified 0.32.1: `runtime/wrapper/scope/scope.dart:140–142,218–238` normalizes the initial seed and changed reseeds separately from the store. It compares the raw incoming seed with an immutable accepted seed, checks the fixed key set, and commits the whole new seed on a real change. `scope_environment.dart:33,72–73` uses snapshot keys and requests immediate reseed delivery.
- Verified 0.32.1: `scope_store.dart:26–29,55–68,80–88` scans all stored subscriptions on delivery; each filters by changed-key intersection. `commit_scheduler.dart:26–60` coalesces ordinary commits and defers build-time delivery.

## 06. Requirements index
S1 atomic store, S2 normalized identity, S3 equality, S4 reseed, S4a subscription index, S5 compatibility, S6 global cost. Details in §07 and acceptance in §08, indexed by matching IDs.

## 07. Functional specification

- **S1.** Store normalized values in a private mutable map with a fixed seed key set. A synchronous commit stages and validates the entire patch, then assigns changed keys only, then publishes notifications. Any invalid key or invalid input leaves every key unchanged. Expose an unmodifiable keys view for declared keys and remove `ScopeSnapshot`. The keys view is independent of value commits.
- **S2.** Mark only engine-produced immutable JSON containers with their normalization height, using a weak identity marker in `JsonValue`. Reuse marked values after checking destination depth plus height against the existing limit. For new host or template containers, keep existing depth, cycle, key and scalar handling and make an immutable copy. A foreign unmodifiable wrapper earns no trust because its backing input may change. Preserve existing legacy scalar behavior at the scope commit boundary.
- **S3.** Retain structural equality and its identity short circuit. Equal commits produce no value replacement or notification. Rebuilt path ancestors use the same normalization rules, reusing validated immutable descendants.
- **S4.** Normalize each seed value once at mount. On reseed, compare each incoming value against its accepted immutable normalized value, even if caller-owned container identity is unchanged. If no seed value changed, retain local edits. With a real valid seed change, reuse unchanged seed values, normalize changed values, and commit the entire accepted seed immediately as today. Publish the new accepted seed only after validation succeeds. Preserve key-set rejection, presence settling, and reset of other locally changed keys. A runner changing the fixed state schema still uses the existing remount behavior.
- **S4a.** Index active subscriptions by owned first key in the scope store and by top-level key in the global adapter. Deliver once per matching subscription per flush, using a deduplicated snapshot of matching subscriptions, with disposal/removal honored during delivery. Cached inactive listenables stay out of the delivery index and release any per-path observation bookkeeping. Whole-global subscribers use a separate bucket.
- **S5.** Preserve observable values, errors, immediate reseeds, disposal and scheduling for legacy templates. Keep the existing undeclared-key error and the order of validation before publication. The path phase owns any opt-in change to notification granularity.
- **S6.** The global adapter's normalized values and delivery baselines are per key. Apply [P15](state-paths.md#07-functional-specification) and [G11](global-state.md#07-functional-specification) for cache and source semantics.

## 08. Acceptance criteria

| AC / requirement | Boundary and test case | Observable result |
|---|---|---|
| AC-S1a / S1 | ScopeStore public commit/read, one key out of N, listener reads another simultaneously committed key | Both new values are visible to the listener and unrelated values keep their identities. Allocation profiling shows no full state-map copy. |
| AC-S1b / S1 | ScopeStore patch with valid first entry and undeclared or malformed second entry | Existing error; neither entry changes and no listener fires. |
| AC-S2a / S2 | ScopeStore write back a stored container, then supply a foreign unmodifiable wrapper over a mutable map | Stored identity is reused for the former. Changing the wrapper's backing map cannot mutate the latter stored value. |
| AC-S2b / S2 | Template repeatedly wraps a stored subtree and writes it through `set` | Existing depth limit still rejects the overflowing write atomically. |
| AC-S3 / S3 | ScopeStore writes structurally equal fresh map with different entry order | Stored object is retained and no notification occurs. |
| AC-S4a / S4 | Scope widget reseed with same values, then mutate one caller-owned input entry in place | First reseed preserves local edits. Second reseed immediately resets all local edits and preserves unchanged seed subtree identities. |
| AC-S4b / S4 | Scope widget reseed with different keys | Existing reseed error and old scope values. |
| AC-S4c / S4 | New seed has an invalid value, followed by a valid retry | Rejected seed never advances accepted state; retry commits and remains eligible for normal reseeding. |
| AC-S4a-index / S4a | Scope/global subscription boundary, overlapping subscriptions and listener removal during two-key delivery | One delivery per active affected subscription, no callback after removal, no unrelated listener delivery. |
| AC-S5 / S5 | Legacy Scope widget with commits during build and after disposal | Existing coalescing and error behavior; disposed scope delivers nothing. |
| AC-S5-set / S5, [G5](global-state.md#07-functional-specification) | Run a local-only `set` in legacy and global-enabled templates while a host write holds the global FIFO | The local value commits synchronously in the same frame, `_then` sees the new value with null `data`, and the backend receives no new write. |
| AC-S6 / S6 | Global state with many unchanged keys; update one instrumented key | No reads, normalizations or enumeration of unrelated keys for that write. |

## 09. Performance and observability
For an ordinary patch, touch O(patch keys) entries plus work in their changed values and matching subscriptions. A real reseed still scans the seed. An unrelated large unchanged value is outside the patch's normalization/equality work. In profile verification, vary the number of unrelated store keys and listeners independently of the patch and confirm allocations and dispatch work do not scale with those counts. Value identity alone cannot prove the absence of a full map copy.

## 10. Implementation plan
First landing, internal change with no template gate. Update `ScopeStore`, `JsonValue`, `ScopeEnvironment` and `ScopeState`, and preserve the scheduler's contract. Inventory AC-S1 through AC-S5 and run existing engine tests and architecture checks. AC-S6 and the global portion of AC-S4a-index land with global state.

## 11. Verification and release
Baseline source inspected. Acceptance criteria and profiling are planned. Implementation verification is pending.

## 12. Open decisions and history
### Changes since 2026-11-23
Retargeted to 0.33.0, clarified normalization, publication and subscription lifetime, and aligned delivery with the now in-scope path design. No unresolved store policy.

## 13. References
[0.32.1 package version](../../pubspec.yaml), [architecture checks](../../test/architecture_boundary_test.dart), [release sequence](global-state.md#10-implementation-plan).
