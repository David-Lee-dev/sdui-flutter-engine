# `modal`

The `modal` command opens or closes engine-rendered modal templates on the host overlay.

| Parameter | Type | Allowed values | Default | Bindable (`${}`) | Description |
| --- | --- | --- | --- | --- | --- |
| `method` | string | `open`, `close` | `open` | Yes | Modal operation. |
| `modal` | string | non-empty registered modal id | required for `open` | Yes | Selects a template from the host's modal template map. |
| `params` | map | — | `null` | Yes | Becomes the modal runner's root data. |
| `variant` | string | `dialog`, `bottom_sheet` | `dialog` | Yes | Any value other than `bottom_sheet` selects dialog. |
| `align` | string | resolved by modal frame | `null` | Yes | Dialog alignment hint. |
| `motion` | string | motion atom/preset, `none`, `fade` | native entrance | Yes | Replaces a bottom sheet's native slide; dialogs already fade. |
| `dismissible` | bool | — | `true` | Yes | Whether a backdrop tap or an Android system back dismisses. |
| `background` | color string | engine color syntax, `none` | theme `colorScheme.surface` | Yes | Body background for `open`; `none` makes it transparent. |
| `return` | any | — | `null` | Yes | `close` result returned to the pending `open` command. |

Modal bodies are opaque by default, using the theme's `colorScheme.surface`. Set `background` on each `open` command to override the body color, or use `background: 'none'` when the template paints a fully custom transparent body.

The app owns the surrounding chrome through `SduiPresentation.modal`, installed by `Sdui.initialize` or `Engine.initialize`:

```dart
Sdui.initialize(
  // Required dependencies omitted.
  presentation: const SduiPresentation(
    modal: ModalStyle(
      barrierColor: Color(0x99000000),
      borderRadius: 24,
      sheetMaxHeightFactor: 0.85,
      dialogMaxHeightFactor: 0.88,
      dialogWidthFactor: 0.92,
    ),
  ),
);
```

| Field | Default | Purpose |
| --- | --- | --- |
| `barrierColor` | `Color(0x8A000000)` | Backdrop color. |
| `borderRadius` | `16` | Body radius: top corners for sheets, all corners for dialogs. |
| `sheetMaxHeightFactor` | `0.8` | Sheet height cap as a fraction of keyboard-adjusted height, including the bottom inset area. |
| `dialogMaxHeightFactor` | `0.9` | Dialog height cap as a fraction of keyboard-adjusted height. |
| `dialogWidthFactor` | `0.9` | Dialog width as a fraction of viewport width. |

Dialogs scroll their content within their configured height cap; bottom sheets let their template own scrolling. The command-level `background` still controls the body surface independently of the injected chrome. Missing template throws `MODAL_NOT_FOUND`; missing host/overlay throws `NO_OVERLAY`. Dismissal by the backdrop or a system back emits reserved `DISMISSED` and routes to `_dismiss`. `close` affects the top modal and is a no-op for an empty stack.

```yaml
_type: modal
modal: confirm_delete
variant: bottom_sheet
background: '#FFF8F0'
params: { id: '${item.id}' }
_then: { _type: set, deleted: '${data}' }
_dismiss: { _type: toast, message: Cancelled }
```

```yaml
_type: modal
modal: image_preview
background: 'none'
```

```yaml
_type: modal
method: close
return: { confirmed: true }
```

## System back

Since 0.34.1 an Android system back closes the topmost visible modal exactly
like a backdrop tap, and nothing beneath it reacts: no page pops, no tab
switches, no `exit_back` hook runs.

- `dismissible: false` consumes the back and keeps the modal open, so give the
  template its own way to close it, after a failure too.
- Nested modals close one per back, top first. A back during the exit animation
  is consumed and does nothing.
- What the user sees on top goes first. A modal in a hidden tab, or under a page
  or dialog of an outer navigator, takes no back. A page pushed on the modal's
  own navigator lies beneath the modal, so the modal closes first. An
  `anchored_overlay` in the modal body closes before the modal, and so does an
  app's `BackButtonListener` mounted after the modal opened.
- Under a plain `Navigator` without a `Router` the back also closes the modal,
  but Flutter tells every `PopScope` of the page beneath about the blocked pop.

While a modal is open on Android the route beneath cannot be popped by a
predictive back gesture or `Navigator.maybePop`: both close the modal.
`Navigator.pop` and the `navigate` command are unaffected.

## Bottom-sheet insets

Since 0.25.0 a bottom sheet's surface (its `background` and top radius) reaches
the bottom edge of the screen, behind the home indicator, and the frame lifts the
template body above the bottom inset inside that surface. Templates need no
bottom `safe_area`: the inset is already consumed, so a `safe_area` or a vertical
scroll view inside the sheet adds nothing. Left/right safe areas are still
applied, and dialogs keep their surrounding `SafeArea`.

A `background: none` sheet paints its own card, so the frame leaves the bottom
inset to the template: the transparent body reaches the bottom edge and the
template receives `MediaQuery.padding.bottom` like a scaffold body. Put the
`safe_area` (`top: false`) inside the card so the card color runs behind the
home indicator while its controls stay above it.

The sheet sits above the keyboard when it is open. Flutter then reports bottom
padding 0, so no inset is added. The height cap stays
`sheetMaxHeightFactor × (screen height − keyboard height)` and includes the
inset area.
