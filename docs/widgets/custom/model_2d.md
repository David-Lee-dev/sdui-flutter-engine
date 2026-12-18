# model_2d

Plays a data-driven 2D sprite from an external JSON asset. Since 0.34.0;
templates declare `model_2d_sprite_v1` in `_requires`.

One timeline drives everything a clip animates: atlas frame switches, layer
opacity and visibility, and weighted skeletal deformation of textured meshes.
The engine draws with Flutter's canvas (`drawImageRect`, `drawVertices`); no
renderer is injected. Game rules stay in the template and the host — the
widget only plays what the asset defines.

## Properties

| Name | Type | Allowed values | Default | Bindable (`${}`) | Description |
| --- | --- | --- | --- | --- | --- |
| `format` | `text` | sprite | — (required) | Yes | asset format. `sprite` is the only one. |
| `src` | `text` | absolute asset path | — (required) | Yes | the sprite JSON, read through the installed `AssetSource`. |
| `animation` | `text` | a clip name in the JSON | `null` | Yes | the clip to play. Without one, or with an unknown name, the rest pose shows. Changing it restarts from the new clip's start without reloading. |
| `animation_trigger` | any | — | `null` | Yes | restarts `animation` from its start whenever this value changes (bind a tap counter to replay the same clip). |
| `playing` | `flag` | — | `true` | Yes | `false` holds the playhead; `true` continues from it. |
| `width` | `size` (scaled by EngineMetrics) | — | `null` | Yes | box width. |
| `height` | `size` (scaled by EngineMetrics) | — | `null` | Yes | box height. |
| `aspect_ratio` | `number` | — | `1` | Yes | width-to-height ratio used unless both `width` and `height` are set. |
| `on_ready` | `text` | — | `null` | Yes | action dispatched once the sprite for the current `src` is loaded. |
| `on_error` | `text` | — | `null` | Yes | action dispatched when the props are invalid, no `AssetSource` is installed, or reading or validating the sprite fails. |
| `on_end` | `text` | — | `null` | Yes | action dispatched, with `{animation}`, when a non-looping clip reaches its end. Never dispatched on failure. |

The sprite definition never lives in the template: a `model_2d` node with
`images`, `frames`, `bones`, `joints`, `layers`, `mesh` or `animations` fails
compilation, alone or next to `src`, and is rejected at runtime when bound.

## Protocol

This widget produces the **box** layout protocol and takes no children.

## Example

```yaml
_requires: [model_2d_sprite_v1]
_type: model_2d
format: sprite
src: /assets/3f9a12c4.json
animation: '${clip}'
animation_trigger: '${touch_count}'
width: 211
height: 211
on_end: harvest
on_error: show_fallback
```

## Asset source

The app installs an `AssetSource` at boot
(`Sdui.initialize(assetSource: ...)` or `Engine.initialize(assetSource: ...)`).
`load(src)` returns the bytes for an absolute asset path; where they come
from — a bundled copy, a cache, the network — is the app's policy. The widget
reads the JSON once, then each image the JSON names once, in declaration
order. Apps that do not use `model_2d` install nothing.

## Loading, failure and lifecycle

- Before any read, `format` must be `sprite`, the node must carry no inline
  definition and `src` must be a pure absolute asset path: a leading single
  `/`, non-empty segments other than `.` and `..`, and no scheme, `//` host,
  query, fragment, `%` escape, backslash or whitespace. Anything else reads
  nothing and dispatches `on_error`.
- Invalid JSON, a limit exceeded, an unknown reference, a bone listed before
  its parent, invalid weights or triangles, misordered keys, an image that
  cannot be read or decoded, or a frame rectangle or UV outside its image all
  reject the whole sprite: images already decoded are released and `on_error`
  is dispatched.
- On failure the box keeps its size and stays empty; `on_ready` and `on_end`
  are not dispatched. Use `on_error` to switch the template to a fallback.
- Changing `src` releases the current sprite and loads the new one; a load
  still in flight for an older `src`, or for a disposed widget, is dropped
  and its images released.
- Unrelated rebuilds do not restart or reload. A hidden widget (`TickerMode`)
  or one scrolled out of view stops ticking; when shown, the playhead is where
  the elapsed time puts it, and a clip that ended meanwhile dispatches
  `on_end` once.
- Each widget owns its sprite and its ticker; two widgets on the same `src`
  load, play and dispose independently.

## Sprite JSON (version 1)

Positions are in **model space** (`width` × `height`, y down), fitted into the
widget box (contain, centred). Image coordinates (frame rectangles, UVs) are
in image pixels. Times are milliseconds. Unknown keys are ignored.

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `version` | `1` | yes | schema version. |
| `width`, `height` | number | yes | model space, above 0 and at most 4096. |
| `images` | map name → path | yes | 1–8 images. Every path is an absolute asset path (same rule as `src`); a relative or bare path is rejected, never resolved against the JSON's location. |
| `frames` | map name → frame | no | up to 1024 source rectangles. |
| `bones` | list of bones | no | up to 64 joints, parents before children. |
| `layers` | list of layers | yes | 1–64 layers, drawn back to front. Names are unique. |
| `animations` | map name → clip | no | up to 64 clips. |

**Frame** — `{ "image": name, "rect": [x, y, w, h] }`; `w` and `h` above 0,
the rectangle inside the image. Leave transparent guard pixels (3 px works)
between packed frames: filtering samples neighbouring pixels at frame edges.

**Bone** — `{ "name", "parent"?, "x", "y" }`. `x`, `y` is the pivot in model
space at rest. The rest pose is the identity; a clip moves a bone by scale,
then rotation (degrees, clockwise on screen) about its pivot, then
translation, and a child's motion composes onto its parent's.

**Layer** — exactly one of:

- frame layer `{ "name", "frame", "x"?, "y"?, "bone"?, "opacity"?, "visible"? }`:
  draws the frame at its own size with its top-left at `x`, `y`; with `bone`
  it follows that joint rigidly.
- mesh layer `{ "name", "image", "mesh", "bone"?, "opacity"?, "visible"? }`
  where `mesh` is:
  - `vertices`: `[[x, y, u, v], ...]`, 3–1024 vertices; `x`, `y` rest position
    in model space, `u`, `v` texture position in image pixels.
  - `triangles`: flat vertex indices, three per triangle, at most 6144.
  - `weights` (optional): one entry per vertex, `[[bone, weight], ...]` with
    1–4 influences, weights at least 0 and adding up above 0; they are
    normalized. Without `weights`, every vertex follows `bone` rigidly, or
    stays put when the layer has none.

`opacity` is 0–1 (default 1), `visible` a flag (default true).

**Clip** — `{ "duration", "loop"?, "layers"?, "bones"? }`. `duration` is
1–60000 ms; a looping clip wraps, a non-looping one holds its last pose and
ends. Tracks are lists of `[time, value]` keys, 1–1024 per track, times
strictly increasing within `0..duration`. Before the first key a track holds
its first value, after the last its last.

| Track | Under | Value | Sampling |
| --- | --- | --- | --- |
| `frame` | `layers.<frame layer>` | frame name | steps at each key |
| `visible` | `layers.<layer>` | flag | steps at each key |
| `opacity` | `layers.<layer>` | 0–1 | linear |
| `rotate` | `bones.<bone>` | degrees | linear |
| `translate` | `bones.<bone>` | `[dx, dy]` | linear |
| `scale` | `bones.<bone>` | `[sx, sy]` | linear |

A layer or bone a clip does not mention keeps its rest values. Pose
transitions are authored as keys: a pull, a hug and a return are one clip
or separate clips the template switches between.

### Sample

A body that swaps atlas frames while an arm mesh, weighted between two
joints, swings forward and back:

```json
{
  "version": 1,
  "width": 211,
  "height": 211,
  "images": {
    "atlas": "/assets/7c1e90ab.webp",
    "arm": "/assets/b2d4f001.webp"
  },
  "frames": {
    "idle": { "image": "atlas", "rect": [3, 3, 110, 111] },
    "pull": { "image": "atlas", "rect": [119, 3, 110, 111] },
    "hug": { "image": "atlas", "rect": [235, 3, 110, 111] }
  },
  "bones": [
    { "name": "root", "x": 105, "y": 160 },
    { "name": "shoulder", "parent": "root", "x": 80, "y": 100 },
    { "name": "hand", "parent": "shoulder", "x": 50, "y": 120 }
  ],
  "layers": [
    { "name": "body", "frame": "idle", "x": 50, "y": 50, "bone": "root" },
    {
      "name": "arm",
      "image": "arm",
      "mesh": {
        "vertices": [
          [70, 95, 0, 0], [90, 95, 20, 0],
          [70, 110, 0, 15], [90, 110, 20, 15],
          [70, 125, 0, 30], [90, 125, 20, 30]
        ],
        "triangles": [0, 1, 3, 0, 3, 2, 2, 3, 5, 2, 5, 4],
        "weights": [
          [["shoulder", 1]], [["shoulder", 1]],
          [["shoulder", 0.5], ["hand", 0.5]], [["shoulder", 0.5], ["hand", 0.5]],
          [["hand", 1]], [["hand", 1]]
        ]
      }
    }
  ],
  "animations": {
    "idle": {
      "duration": 1200,
      "loop": true,
      "bones": {
        "root": { "scale": [[0, [1, 1]], [600, [1.02, 0.98]], [1200, [1, 1]]] }
      }
    },
    "pull": {
      "duration": 600,
      "layers": {
        "body": { "frame": [[0, "pull"], [450, "hug"]] }
      },
      "bones": {
        "shoulder": { "rotate": [[0, 0], [300, -25], [600, 0]] },
        "hand": { "rotate": [[0, 0], [300, -15], [600, 0]] }
      }
    }
  }
}
```

## Limits

| Item | Limit |
| --- | --- |
| JSON size | 1 MiB |
| image size | 4096 × 4096 px each |
| images / frames / bones / layers / clips | 8 / 1024 / 64 / 64 / 64 |
| vertices / triangle indices per mesh | 1024 / 6144 |
| influences per vertex | 4 |
| keys per track | 1024 |
| clip duration | 60 s |
