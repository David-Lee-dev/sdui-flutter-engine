# animated_text

Draws `text` / `rich_text` content with a per-unit effect — grapheme, word, line or Hangul jamo. Requires `animated_text_v1` in the root `_requires`; without it the template fails to compile.

The text is laid out once, exactly like [`text`](../display/text.md) (or [`rich_text`](../display/rich_text.md) when `spans` is a list), and only painting differs: line breaks, size, baseline, selection and the accessibility label are those of the plain text throughout the effect. When the effect ends the widget looks exactly like `text` with the same properties — except `highlight`, whose band stays.

## Properties

| Name | Type | Allowed values | Default | Bindable (`${}`) | Description |
| --- | --- | --- | --- | --- | --- |
| `value` | `dynamic` | — | `null` | Yes | displayed text value, stringified leniently (like `text`). |
| `spans` | `list` | — | `null` | Yes | inline span maps containing `value` and optional `style` (like `rich_text`); wins over `value` when it is a list. Malformed entries are ignored. |
| `style` | `textStyle` | — | `null` | Yes | text style applied to the content. |
| `text_align` | `textAlign` | left, right, center, justify, start, end | `null` | Yes | horizontal alignment of text within each line. |
| `max_lines` | `integer` | — | `null` | Yes | maximum number of displayed lines. |
| `overflow` | `textOverflow` | clip, fade, ellipsis, visible | `null` | Yes | handling used when text exceeds its bounds. |
| `soft_wrap` | `flag` | — | `null` | Yes | allows text to wrap at soft line breaks. |
| `text_direction` | `textDirection` | ltr, rtl | `null` | Yes | resolves start/end ordering and alignment. |
| `semantics_label` | `text` | — | `null` | Yes | accessibility label (otherwise the full text). |
| `effect` | `map` | see below | `null` | Yes | the effect: `type`, its own keys and the schedule keys. Without `effect` the text is drawn plainly. |
| `_on` | event map | tap, double_tap, long_press | `{}` | Payload only | Maps supported events to action names. |

### `effect`

Schedule keys, shared with [`_motion`](../../motion.md#common-scheduling-parameters): `delay`, `curve`, `trigger`, `on` (`enter` \| `exit` \| `both`), `start`, `repeat`, `repeat_delay`, `exit_delay`. The run length is derived from the content (units, keystrokes or lines), not from one `duration`; `curve` shapes each unit's own movement, and a spring curve name sets the per-unit duration.

| `type` | What it does | Own keys (default) |
| --- | --- | --- |
| `rise` | each unit fades in while moving up | `unit` (grapheme), `stagger` (30 ms), `duration` per unit (500), `distance` (14) |
| `fade` | each unit fades in | `unit`, `stagger` (30), `duration` (400) |
| `blur` | each unit goes blurred → sharp while fading in | `unit`, `stagger` (30), `duration` (500), `blur` sigma (8) |
| `pop` | each unit scales 0.4 → overshoot → 1 while fading in | `unit`, `stagger` (30), `duration` (450) |
| `typewriter` | one keystroke at a time, optional caret | `unit` (`grapheme` \| `jamo`), `speed` ms per keystroke (50), `caret` (false), `caret_color` (text colour) |
| `scramble` | cells show random glyphs and lock left → right | `speed` ms per frame (40), `cycles` frames before lock (8) |
| `split_flap` | cells flip through random glyphs on a flap tile, then stop | `speed` (60), `cycles` (10), `flap_color` (`#1F000000`) |
| `wave` | per-glyph vertical sine offset, phase-shifted; repeats by default | `amplitude` (4), `stagger` phase (60 ms), `duration` period (1200) |
| `highlight` | a marker band sweeps left → right behind each line; the band stays | `color` (`#66FFD54F`), `height` fraction of the line (0.4), `duration` per line (600) |
| `mask` | each line slides up from under its own clip | `stagger` (120), `duration` per line (600) |

`unit`: `grapheme` = each non-whitespace grapheme (emoji and combining sequences stay whole), `word` = each run of non-whitespace, `line` = each explicit `\n` line. Soft-wrapped visual lines of one hard line move together. `mask` and `highlight` always work by line. `unit: jamo` types Hangul like a Korean IME: 쇼핑 → ㅅ, 쇼, 숖, 쇼피, 쇼핑.

Total run length: `duration + stagger × (units − 1)` for rise/fade/blur/pop/mask, `keystrokes × speed` for typewriter, `(cells − 1 + cycles) × speed` for scramble/split_flap, `duration × lines` for highlight.

### When the text is drawn without the effect

- `effect` missing, or a bound `type` that is not one of the ten (a literal unknown type is a validation error).
- Empty or whitespace-only content, more than 200 graphemes, or a run longer than 10 seconds.
- Reduced motion (`MediaQuery.disableAnimations`): the end state from the first frame.
- Right-to-left content or `text_direction: rtl`, ellipsized lines, or inside a selection area.
- Any failure while measuring or painting the effect (debug-logged, never thrown).
- The content changes while the effect runs: the new content appears at once; use `trigger` to replay. Content that arrives before the effect starts (for example after an empty placeholder) plays normally.

## Protocol

This widget produces the **box** layout protocol and takes no children. See [Concepts](../../concepts.md#box-and-sliver-protocols).

## Examples

```yaml
_requires: [animated_text_v1]
_type: animated_text
value: "툭머니와 툭포인트,\n어떻게 다를까요?"
style: { font_size: 22, font_weight: w700 }
effect: { type: rise, unit: grapheme, stagger: 30 }
```

```yaml
_type: animated_text
value: Welcome back
effect: { type: fade, unit: word, stagger: 80, duration: 400 }
```

```yaml
_type: animated_text
value: Sharp focus
effect: { type: blur, blur: 10, curve: spatial_default }
```

```yaml
_type: animated_text
value: "+500"
effect: { type: pop, stagger: 40 }
```

```yaml
_type: animated_text
value: 쇼핑몰 와 툭
effect: { type: typewriter, unit: jamo, speed: 40, caret: true, delay: 200 }
```

```yaml
_type: animated_text
value: ACCESS GRANTED
effect: { type: scramble, speed: 30, cycles: 10 }
```

```yaml
_type: animated_text
value: GATE 12
style: { font_size: 28, color: "#FFFFFF" }
effect: { type: split_flap, flap_color: "#FF222222" }
```

```yaml
_type: animated_text
value: loading
effect: { type: wave, amplitude: 3, duration: 1000 }
```

```yaml
_type: animated_text
value: "최대 5,000원\n적립"
effect: { type: highlight, color: "#80FFE066", height: 0.45, delay: 300 }
```

```yaml
_type: animated_text
value: "First line\nSecond line"
effect: { type: mask, stagger: 150 }
```

Replay on a state change and leave backwards:

```yaml
_type: animated_text
_if: ${visible}
_presence: true
value: ${label}
effect: { type: rise, trigger: '${step}', on: both }
```

## Pitfalls & related

- `_motion` on an `animated_text` node still wraps the whole node from outside, like on any node; the per-unit effect lives in `effect`.
- Painting cost grows with the number of animated cells; prefer `word` or `line` units for long paragraphs.
- See [Motion](../../motion.md) for the shared schedule keys, and return to the [widget catalog](../README.md).
