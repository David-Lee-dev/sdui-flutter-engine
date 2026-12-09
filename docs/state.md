# State and reactivity

`_scope` introduces a lexical, reactive state/action boundary whose declared keys define what descendants may read and write.

## Declaring state

```yaml
_type: column
_scope:
  _state:
    name: Ada
    enabled: true
  _action:
    disable:
      _type: set
      enabled: false
_children:
  - _type: text
    value: 'Hello ${name}'
  - _type: toggle
    bind: enabled
```

State names must match `[A-Za-z][A-Za-z0-9_]*`. Initial values are preserved as literal JSON-like values; `_state` itself does not compile `${…}`. State values are normalized to immutable JSON and committed atomically. By default, observers subscribe to the root names recorded during compilation.

## Path observation

Declare `_requires: [state_path_v1]` to observe local map fields independently. A reader of `${wallet.coins}` refreshes when `coins` or the whole `wallet` changes. A change confined to `wallet.points` leaves an independent coins reader alone. Replacing a list refreshes all readers of that list. For dynamic indexes, an observer follows the indexed collection and the dependencies of the index. Pass all reactive inputs explicitly as arguments to application functions. Without the gate, sibling changes can still cause a root-level refresh.

Use [`set`](commands/set.md) to change individual fields. Bound inputs and loop write-back retain flat keys.

## Nesting and shadowing

Reads walk from the nearest environment outward. A nested scope may shadow an outer key. Loop variables, morph variables, `$event`, `$data`, and `$error` are temporary read-only frames and may shadow state for their lifetime.

`set` is intentionally narrower than reads: a named action may write only keys declared by the scope that defines that action. A `bind` lookup walks outward and writes the nearest scope that declares its literal key. Loop/morph/handler frames are never writable.

## Bound widgets

The bound inputs are [`toggle`](widgets/input/toggle.md), [`cupertino_switch`](widgets/input/cupertino_switch.md), [`checkbox`](widgets/input/checkbox.md), [`dropdown`](widgets/input/dropdown.md), [`radio`](widgets/input/radio.md), [`slider`](widgets/input/slider.md), and [`text_field`](widgets/input/text_field.md). `bind` reads the live value, writes changes before dispatching a `change` action, and must be a literal declared writable key when statically checkable. `_on.submit` dispatches without an automatic write beyond the widget's normal change path.

## Root data and query parameters

`EngineRunner.rootData` supplies the outermost declarations used during validation. Route/query parameters arrive through this map and are read as ordinary `${key}` bindings. If the template root has `_scope`, root data is merged into that root scope and wins over a same-named `_state` default; otherwise the engine creates a plain root state layer.

Changing root-data values without changing the key set updates the root scope without recompiling. Changing the template identity or declared root key set triggers compilation. A mounted scope can reseed values only when its state key set is unchanged; schema changes require remounting/keying by revision.

See [expressions](expressions.md), [actions](actions.md), and [loops](loops.md).


## Global state

Declare `_requires: [global_state_v1]` at each template root that reads or writes shared state. Screens, modal templates, and anchor flight items declare their gates independently. Reads such as `${global.wallet.coins}` observe their field without needing the local path gate. The root is a read-only live map. A template cannot shadow it or bind an input to it. Colliding query and modal data keys are ignored and logged. Within retained presence content, already-read global views still read current values. Exit-time notifications are held while local values remain frozen.

The host can use the default store or supply a `GlobalState` implementation through `Sdui.initialize` or `Engine.initialize`. Set `globalStateRoot` to change the binding name from `global`. Route host writes through the active handle even when supplying a custom backend.

```dart
final state = Engine.globalState;
await state.write({
  'wallet': {'coins': 120, 'points': 4},
  'offerwall': cachedOffers,
});
final wallet = state.read('wallet');
```

Host keys are literal strings. A top-level null removes a key. Each successful change publishes one broadcast event with the changed keys. Reads return immutable values, and structurally equal writes are silent.

At logout or account switch, await `Engine.globalState.clear()`. The handle waits for an already-started write, invalidates queued writes and rejects subsequent global writes from older template invocations. Cancel or discard results of host-owned jobs started before the clear. Data already copied to local state or request payloads remains there. Replace account-specific screens at that boundary.
