#!/usr/bin/env python3
"""Detect shots in a .blend file according to Shot Review SPEC §8.

Usage:
    Blender -b --factory-startup <file.blend> --python Tools/detect_shots.py -- <out.json>

Pass `-` (or omit the output path) to print JSON to stdout.
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path
from typing import Any

import bpy


def natural_sort_key(text: str) -> list[Any]:
    return [int(tok) if tok.isdigit() else tok.lower() for tok in re.split(r"(\d+)", text)]


def get_sequencer_strips(scene: bpy.types.Scene) -> list[Any]:
    se = getattr(scene, "sequence_editor", None)
    if se is None:
        return []
    strips = getattr(se, "strips", None)
    if strips is None:
        strips = getattr(se, "sequences", None)
    return list(strips) if strips is not None else []


def detect_edit_scene_shots(active_scene: bpy.types.Scene) -> list[dict[str, Any]] | None:
    """Strategy 1: An edit scene whose sequencer holds SCENE strips."""
    ordered_scenes = [active_scene] + [s for s in bpy.data.scenes if s != active_scene]
    for scene in ordered_scenes:
        strips = [
            st
            for st in get_sequencer_strips(scene)
            if getattr(st, "type", None) == "SCENE" and getattr(st, "scene", None) is not None
        ]
        if not strips:
            continue

        strips.sort(key=lambda st: (int(round(st.frame_final_start)), int(getattr(st, "channel", 0))))
        shots: list[dict[str, Any]] = []
        for idx, st in enumerate(strips, start=1):
            src_scene = st.scene
            cam_override = getattr(st, "scene_camera", None)
            cam = cam_override or getattr(src_scene, "camera", None)
            offset_start = int(round(getattr(st, "frame_offset_start", 0)))
            duration = max(
                1,
                int(
                    round(
                        getattr(
                            st,
                            "frame_final_duration",
                            src_scene.frame_end - src_scene.frame_start + 1,
                        )
                    )
                ),
            )
            frame_start = int(src_scene.frame_start) + offset_start
            frame_end = frame_start + duration - 1
            shots.append(
                {
                    "name": (st.name or src_scene.name or f"shot_{idx:02d}").strip(),
                    "scene": src_scene.name,
                    "camera": cam.name if cam is not None else None,
                    "frameStart": frame_start,
                    "frameEnd": max(frame_start, frame_end),
                }
            )
        return shots
    return None


def detect_camera_marker_shots(scene: bpy.types.Scene) -> list[dict[str, Any]] | None:
    """Strategy 2: Camera-bound timeline markers in the active scene."""
    bound = [m for m in scene.timeline_markers if getattr(m, "camera", None) is not None]
    if not bound:
        return None

    bound.sort(key=lambda m: (int(m.frame), m.name))
    # Deduplicate markers that land on the exact same frame (keep last)
    deduped: list[Any] = []
    for m in bound:
        if deduped and int(deduped[-1].frame) == int(m.frame):
            deduped[-1] = m
        else:
            deduped.append(m)

    scene_end = int(scene.frame_end)
    shots: list[dict[str, Any]] = []
    for i, marker in enumerate(deduped):
        start = int(marker.frame)
        if i + 1 < len(deduped):
            end = int(deduped[i + 1].frame) - 1
        else:
            end = scene_end
        if end < start:
            end = start
        shots.append(
            {
                "name": (marker.name or marker.camera.name).strip(),
                "scene": scene.name,
                "camera": marker.camera.name,
                "frameStart": start,
                "frameEnd": end,
            }
        )
    return shots


def detect_multi_scene_shots() -> list[dict[str, Any]] | None:
    """Strategy 3: Several scenes with a camera each, sorted naturally by scene name."""
    scenes_with_cam = [s for s in bpy.data.scenes if getattr(s, "camera", None) is not None]
    if len(scenes_with_cam) < 2:
        return None

    scenes_with_cam.sort(key=lambda s: natural_sort_key(s.name))
    shots: list[dict[str, Any]] = []
    for s in scenes_with_cam:
        start = int(s.frame_start)
        end = max(start, int(s.frame_end))
        shots.append(
            {
                "name": s.name.strip(),
                "scene": s.name,
                "camera": s.camera.name,
                "frameStart": start,
                "frameEnd": end,
            }
        )
    return shots


def detect_plain_marker_shots(scene: bpy.types.Scene) -> list[dict[str, Any]] | None:
    """Strategy 4: One camera with plain timeline markers splitting the active scene."""
    if getattr(scene, "camera", None) is None:
        return None

    scene_start = int(scene.frame_start)
    scene_end = int(scene.frame_end)
    markers = [
        m
        for m in scene.timeline_markers
        if scene_start <= int(m.frame) <= scene_end
    ]
    if not markers:
        return None

    markers.sort(key=lambda m: (int(m.frame), m.name))
    deduped: list[Any] = []
    for m in markers:
        if deduped and int(deduped[-1].frame) == int(m.frame):
            deduped[-1] = m
        else:
            deduped.append(m)

    cam_name = scene.camera.name
    shots: list[dict[str, Any]] = []

    if int(deduped[0].frame) > scene_start:
        shots.append(
            {
                "name": "Opening",
                "scene": scene.name,
                "camera": cam_name,
                "frameStart": scene_start,
                "frameEnd": int(deduped[0].frame) - 1,
            }
        )

    for i, marker in enumerate(deduped):
        start = int(marker.frame)
        end = int(deduped[i + 1].frame) - 1 if i + 1 < len(deduped) else scene_end
        if end < start:
            end = start
        shots.append(
            {
                "name": (marker.name or f"Section_{i + 1:02d}").strip(),
                "scene": scene.name,
                "camera": cam_name,
                "frameStart": start,
                "frameEnd": end,
            }
        )
    return shots


def detect_fallback_shot(scene: bpy.types.Scene) -> list[dict[str, Any]]:
    """Strategy 5: Fallback — the whole active scene is one shot."""
    start = int(scene.frame_start)
    end = max(start, int(scene.frame_end))
    cam = getattr(scene, "camera", None)
    return [
        {
            "name": scene.name.strip() or "Scene",
            "scene": scene.name,
            "camera": cam.name if cam is not None else None,
            "frameStart": start,
            "frameEnd": end,
        }
    ]


def detect_film_shots() -> dict[str, Any]:
    active_scene = bpy.context.scene
    if active_scene is None:
        active_scene = bpy.data.scenes[0]

    strategy = "single_scene"
    shots = detect_edit_scene_shots(active_scene)
    if shots is not None:
        strategy = "edit_scene"
    else:
        shots = detect_camera_marker_shots(active_scene)
        if shots is not None:
            strategy = "camera_markers"
        else:
            shots = detect_multi_scene_shots()
            if shots is not None:
                strategy = "multi_scene"
            else:
                shots = detect_plain_marker_shots(active_scene)
                if shots is not None:
                    strategy = "plain_markers"
                else:
                    shots = detect_fallback_shot(active_scene)
                    strategy = "single_scene"

    # Use render settings from the first shot's scene if available, else active scene
    ref_scene = active_scene
    if shots:
        first_scene = bpy.data.scenes.get(shots[0]["scene"])
        if first_scene is not None:
            ref_scene = first_scene

    blend_path = bpy.data.filepath
    if blend_path:
        blend_path = os.path.abspath(blend_path)

    return {
        "blendFile": blend_path,
        "fps": int(ref_scene.render.fps),
        "fpsBase": float(ref_scene.render.fps_base),
        "resolutionWidth": int(ref_scene.render.resolution_x),
        "resolutionHeight": int(ref_scene.render.resolution_y),
        "strategy": strategy,
        "blenderVersion": bpy.app.version_string,
        "shots": shots,
    }


def main() -> None:
    out_arg = "-"
    if "--" in sys.argv:
        extra = sys.argv[sys.argv.index("--") + 1 :]
        if extra:
            out_arg = extra[0]

    payload = detect_film_shots()
    encoded = json.dumps(payload, indent=2) + "\n"

    if out_arg == "-":
        sys.stdout.write(encoded)
        sys.stdout.flush()
    else:
        out_path = Path(out_arg)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = out_path.with_suffix(out_path.suffix + ".tmp")
        tmp_path.write_text(encoded, encoding="utf-8")
        os.replace(tmp_path, out_path)


if __name__ == "__main__":
    main()
