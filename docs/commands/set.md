# `set`

The `set` command atomically commits all resolved bare parameters to the state of the scope that defines the action.

Every bare parameter name is a target state key, every value is recursively expression-bindable, and there are no driver-specific metadata fields beyond the common command metadata.

```yaml
_type: set
loading: true
page: '${page + 1}'
filters: '${set_path(filters, ["active"], true)}'
```

Validation rejects a target not declared in that defining scope's `_state`. Unlike `bind`, `set` does not walk to an outer declaring scope. The driver returns null. See [state](../state.md) and [actions](../actions.md).

## Dotted targets

With `_requires: [state_path_v1]`, use dotted targets to patch maps in the defining scope. Separate fields can be changed in one command.

```yaml
_type: set
sections.payback.total: 12
sections.payback.optional: null
```

A missing intermediate member is created as a map. Existing null, scalar, or list intermediates fail with `STATE_PATH_CONFLICT` and the entire update is rejected. A null leaf remains a present member. A target cannot overlap an ancestor target in the same command. Dotted targets accept identifier segments only. Replace lists as whole values. Featureless templates retain exact flat-key semantics.

## Shared targets

With `global_state_v1`, a target prefixed by the configured global root writes to shared state. For example, `global.wallet` replaces a full global key and a null value removes it. The bare global root cannot be assigned. Declare both `global_state_v1` and `state_path_v1` to patch a global member.

```yaml
_type: set
global.wallet.coins: '${data.coins}'
loading: false
```

Global commits are serialized in submission order. Expressions resolve at dispatch, so separate increments that read the same previous value can still overwrite one another. A mixed command validates both portions before submitting the global write. It commits its local changes after global success, then runs `_then` with null `data`. On global failure the staged local changes are discarded and `_error` handles the failure. An account boundary rejection uses `GLOBAL_STATE_CLEARED`.
