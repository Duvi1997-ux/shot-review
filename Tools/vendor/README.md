# Vendored: Blender Asset Tracer (BAT)

**Do not edit these files.** Replace a wheel only with the one shipped by the
render PC's Flamenco Manager, and update this file when you do.

| File | Version | Licence | SHA-256 |
|---|---|---|---|
| `blender_asset_tracer-2.1.0-py3-none-any.whl` | 2.1.0 | GPL-3.0-or-later | `22617dba6a3d19e20449713a6ef1715076ed623636c5e4bd027ea5c6a5c0ad16` |

- **Source:** the Flamenco 3.9.3 Blender add-on, `flamenco/wheels/` inside
  `http://render-pc:8080/flamenco-addon.zip` (fetched 2026-11-25).
- **Used by:** `Tools/pack_for_render_pc.py`, which runs inside headless Blender
  and puts the wheel on `sys.path` (`--bat-wheel`). Nothing is installed.
- **Needs:** Blender 5.1 or newer with its bundled Python 3.13; `cattrs` comes
  with Blender. BAT rewrites paths in a child Blender and keeps the rewritten
  copies in Blender's cache folder (`<cachedir>/bat/path_rewrite_files`).

## Why 2.1.0 and not 1.23 (spike, 2026-11-25, Blender 5.3.0)

The add-on ships both. A test scene saved by Blender 5.3 had a texture by
relative path, a texture by absolute path outside the project, and an object
linked from `lib/asset.blend` whose material uses its own texture.

- **BAT 1.23** (reads `.blend` files itself) found the two textures and the
  library, but not the texture used inside the library: on 5.3 files its
  material expander yields nothing, so the library's material never reaches its
  image. The packed scene opened with `tex dir/c dots.png` missing.
- **BAT 2.1.0** (asks Blender itself) found all five files, and the packed
  scene opened in Blender 5.3 with nothing missing. Rendered on the render PC,
  both frames matched local renders of the same frames.

So the helper uses 2.1.0 and the 1.23 wheel was not kept. 1.23's SHA-256, for
reference: `dd176f58ceac43621d7ae1e539604e9859b102cbb6b5106b666953f8b3683998`
(GPL-2.0-or-later).
