"""Shot detection for Shot Review (SPEC §8), shared by the bridge and the CLI.

One copy of the five strategies, used by:
  - the Shot Review Bridge add-on (`GET /shots`, `/exec` shot marking), and
  - `Tools/detect_shots.py`, which runs inside background Blender
    (`Blender -b --factory-startup file.blend --python Tools/detect_shots.py -- out.json`)
    and loads this file by path.

Stdlib + bpy only. Every function reads `bpy` at call time, so the module can be
loaded once and used against whatever file Blender has open.

Strategies, in order (first match wins):
  1. edit_scene      an edit scene whose sequencer holds SCENE strips
  2. camera_markers  camera-bound timeline markers in the active scene
  3. multi_scene     two or more scenes with a camera each (natural name order)
  4. plain_markers   one camera with plain markers splitting the active scene
  5. single_scene    the whole active scene is one shot
"""

from __future__ import annotations

import os
import re
from typing import Any

import bpy


def natural_sort_key(text: str) -> list[Any]:
    return [int(tok) if tok.isdigit() else tok.lower() for tok in re.split(r"(\d+)", text)]


def _blend_path() -> str:
    raw = getattr(bpy.data, "filepath", "") or ""
    return os.path.abspath(raw) if raw else ""


def _dedupe_by_frame(markers: list[Any]) -> list[Any]:
    """Sort markers by frame and keep the last one on each frame."""
    markers = sorted(markers, key=lambda m: (int(m.frame), m.name))
    deduped: list[Any] = []
    for m in markers:
        if deduped and int(deduped[-1].frame) == int(m.frame):
            deduped[-1] = m
        else:
            deduped.append(m)
    return deduped


def get_sequencer_strips(scene: Any) -> list[Any]:
    se = getattr(scene, "sequence_editor", None)
    if se is None:
        return []
    strips = getattr(se, "strips", None)
    if strips is None:
        strips = getattr(se, "sequences", None)
    return list(strips) if strips is not None else []


def detect_edit_scene_shots(active_scene: Any) -> list[dict[str, Any]] | None:
    """Strategy 1: an edit scene whose sequencer holds SCENE strips."""
    all_scenes = list(getattr(bpy.data, "scenes", []))
    ordered_scenes = [active_scene] + [s for s in all_scenes if s != active_scene]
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


def detect_camera_marker_shots(scene: Any) -> list[dict[str, Any]] | None:
    """Strategy 2: camera-bound timeline markers in the active scene."""
    bound = [m for m in getattr(scene, "timeline_markers", []) if getattr(m, "camera", None) is not None]
    if not bound:
        return None

    deduped = _dedupe_by_frame(bound)
    scene_end = int(scene.frame_end)
    shots: list[dict[str, Any]] = []
    for i, marker in enumerate(deduped):
        start = int(marker.frame)
        end = int(deduped[i + 1].frame) - 1 if i + 1 < len(deduped) else scene_end
        shots.append(
            {
                "name": (marker.name or marker.camera.name).strip(),
                "scene": scene.name,
                "camera": marker.camera.name,
                "frameStart": start,
                "frameEnd": max(start, end),
            }
        )
    return shots


def detect_multi_scene_shots() -> list[dict[str, Any]] | None:
    """Strategy 3: several scenes with a camera each, sorted naturally by scene name."""
    scenes_with_cam = [s for s in getattr(bpy.data, "scenes", []) if getattr(s, "camera", None) is not None]
    if len(scenes_with_cam) < 2:
        return None

    scenes_with_cam.sort(key=lambda s: natural_sort_key(s.name))
    shots: list[dict[str, Any]] = []
    for s in scenes_with_cam:
        start = int(s.frame_start)
        shots.append(
            {
                "name": s.name.strip(),
                "scene": s.name,
                "camera": s.camera.name,
                "frameStart": start,
                "frameEnd": max(start, int(s.frame_end)),
            }
        )
    return shots


def detect_plain_marker_shots(scene: Any) -> list[dict[str, Any]] | None:
    """Strategy 4: one camera with plain timeline markers splitting the active scene."""
    if getattr(scene, "camera", None) is None:
        return None

    scene_start = int(scene.frame_start)
    scene_end = int(scene.frame_end)
    markers = [m for m in getattr(scene, "timeline_markers", []) if scene_start <= int(m.frame) <= scene_end]
    if not markers:
        return None

    deduped = _dedupe_by_frame(markers)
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
        shots.append(
            {
                "name": (marker.name or f"Section_{i + 1:02d}").strip(),
                "scene": scene.name,
                "camera": cam_name,
                "frameStart": start,
                "frameEnd": max(start, end),
            }
        )
    return shots


def detect_fallback_shot(scene: Any) -> list[dict[str, Any]]:
    """Strategy 5: the whole active scene is one shot."""
    start = int(scene.frame_start)
    cam = getattr(scene, "camera", None)
    return [
        {
            "name": (scene.name or "Scene").strip() or "Scene",
            "scene": scene.name,
            "camera": cam.name if cam is not None else None,
            "frameStart": start,
            "frameEnd": max(start, int(scene.frame_end)),
        }
    ]


def detect_film_shots() -> dict[str, Any]:
    """Shots of the open file, in the DetectedFilmInfo JSON shape the app decodes."""
    active_scene = getattr(bpy.context, "scene", None)
    if active_scene is None:
        scenes = list(getattr(bpy.data, "scenes", []))
        if not scenes:
            return {
                "blendFile": _blend_path(),
                "fps": 24,
                "fpsBase": 1.0,
                "resolutionWidth": 1920,
                "resolutionHeight": 1080,
                "strategy": "single_scene",
                "blenderVersion": str(getattr(bpy.app, "version_string", "unknown")),
                "shots": [],
            }
        active_scene = scenes[0]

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

    # Render settings come from the first shot's scene when there is one.
    ref_scene = active_scene
    if shots:
        scenes_coll = getattr(bpy.data, "scenes", None)
        if scenes_coll is not None and hasattr(scenes_coll, "get"):
            first_scene = scenes_coll.get(shots[0]["scene"])
            if first_scene is not None:
                ref_scene = first_scene

    render = getattr(ref_scene, "render", None)
    return {
        "blendFile": _blend_path(),
        "fps": int(getattr(render, "fps", 24)),
        "fpsBase": float(getattr(render, "fps_base", 1.0)),
        "resolutionWidth": int(getattr(render, "resolution_x", 1920)),
        "resolutionHeight": int(getattr(render, "resolution_y", 1080)),
        "strategy": strategy,
        "blenderVersion": str(getattr(bpy.app, "version_string", "unknown")),
        "shots": shots,
    }
