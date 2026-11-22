"""Shot Review Bridge — Blender 4.2+/5.2 extension.

Runs a local 127.0.0.1 HTTP server inside an interactive Blender session so the
Shot Review app (and Claude via shotreview-mcp) can inspect the live scene,
apply undoable Python edits, grab viewport looks, save snapshot copies, and
detect shots without blocking Blender or corrupting unsaved work.

Stdlib + bpy/mathutils only. Never starts in background (`bpy.app.background`)
mode so headless preview/final renders never conflict with the live GUI bridge.
"""

from __future__ import annotations

import atexit
import contextlib
import datetime
import hmac
import http.server
import io
import json
import os
from pathlib import Path
import queue
import re
import socketserver
import subprocess
import threading
import time
import traceback
from typing import Any, Callable
import urllib.parse

import bpy
import mathutils


# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

BRIDGE_HOST = "127.0.0.1"
BRIDGE_PORT_RANGE = range(9520, 9530)  # 9520..9529 inclusive
PUMP_INTERVAL_SECONDS = 0.05
DIRTY_SYNC_INTERVAL_SECONDS = 3.0
DEFAULT_TIMEOUT_SECONDS = 30.0
EXEC_TIMEOUT_SECONDS = 120.0
SNAPSHOT_TIMEOUT_SECONDS = 120.0
LOOK_TIMEOUT_SECONDS = 120.0
MAX_SUMMARY_OBJECTS = 200

FORBIDDEN_CALLS: tuple[str, ...] = (
    "open_mainfile",
    "read_homefile",
    "read_factory_settings",
    "revert_mainfile",
    "quit_blender",
)


# ---------------------------------------------------------------------------
# Bridge State
# ---------------------------------------------------------------------------


class _BridgeState:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.server: _BridgeHTTPServer | None = None
        self.server_thread: threading.Thread | None = None
        self.port: int | None = None
        self.started_at: str = ""
        self.job_queue: queue.Queue[
            tuple[
                Callable[[dict[str, Any]], tuple[int, dict[str, Any]]],
                dict[str, Any],
                threading.Event,
                dict[str, Any],
            ]
        ] = queue.Queue()
        self.cached_token: str | None = None
        self.cached_hub_stat: tuple[int, int, int] | None = None
        self.hub_connected: bool = False
        self.running: bool = False
        self.last_written_registration: dict[str, Any] | None = None
        self.last_dirty_sync: float = 0.0
        self.active_label: str | None = None
        self.last_command_label: str = ""
        self.last_command_time: str = ""
        self.last_command_ok: bool | None = None
        self.atexit_registered: bool = False


_STATE = _BridgeState()


# ---------------------------------------------------------------------------
# Discovery, Registration & Auth
# ---------------------------------------------------------------------------


def _utc_iso8601_now() -> str:
    return (
        datetime.datetime.now(datetime.timezone.utc)
        .replace(microsecond=0)
        .isoformat()
        .replace("+00:00", "Z")
    )


def _data_dir() -> Path:
    env_dir = os.environ.get("SHOTREVIEW_DATA_DIR", "").strip()
    if env_dir:
        return Path(env_dir).expanduser()
    return Path.home() / "Library" / "Application Support" / "Shot Review"


def _hub_json_path() -> Path:
    return _data_dir() / "hub.json"


def _bridge_json_path() -> Path:
    return _data_dir() / "bridges" / f"{os.getpid()}.json"


def _read_hub_token() -> str | None:
    hub_path = _hub_json_path()
    try:
        st = hub_path.stat()
        stat_sig = (st.st_mtime_ns, st.st_ino, st.st_size)
        raw = hub_path.read_text(encoding="utf-8")
        data = json.loads(raw)
        token = data.get("token") if isinstance(data, dict) else None
        if isinstance(token, str) and token.strip():
            cleaned = token.strip()
            with _STATE.lock:
                _STATE.cached_token = cleaned
                _STATE.cached_hub_stat = stat_sig
                _STATE.hub_connected = True
            return cleaned
    except (OSError, ValueError, TypeError):
        pass

    with _STATE.lock:
        _STATE.cached_token = None
        _STATE.cached_hub_stat = None
        _STATE.hub_connected = False
    return None


def _verify_auth(auth_header: str | None) -> bool:
    if not auth_header or not isinstance(auth_header, str):
        return False
    parts = auth_header.strip().split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return False
    presented = parts[1].strip()
    if not presented:
        return False

    hub_path = _hub_json_path()
    try:
        st = hub_path.stat()
        current_stat: tuple[int, int, int] | None = (st.st_mtime_ns, st.st_ino, st.st_size)
    except OSError:
        current_stat = None

    with _STATE.lock:
        cached = _STATE.cached_token
        cached_stat = _STATE.cached_hub_stat

    if (
        cached is not None
        and current_stat is not None
        and cached_stat == current_stat
        and hmac.compare_digest(presented, cached)
    ):
        return True

    # Re-read hub.json dynamically (Shot Review may have launched, restarted, or rotated token).
    fresh = _read_hub_token()
    if fresh and hmac.compare_digest(presented, fresh):
        return True
    return False


def _current_filepath() -> str:
    raw = getattr(bpy.data, "filepath", "") or ""
    if not raw:
        return ""
    return os.path.abspath(raw)


def _build_registration_payload() -> dict[str, Any]:
    with _STATE.lock:
        port = _STATE.port
        started_at = _STATE.started_at
    return {
        "port": port,
        "pid": os.getpid(),
        "blender": str(getattr(bpy.app, "version_string", "unknown")),
        "filepath": _current_filepath(),
        "dirty": bool(getattr(bpy.data, "is_dirty", False)),
        "startedAt": started_at,
    }


def _write_bridge_registration(force: bool = False) -> None:
    if getattr(bpy.app, "background", False):
        return
    with _STATE.lock:
        if not _STATE.running or _STATE.port is None:
            return
    payload = _build_registration_payload()
    with _STATE.lock:
        if not force and _STATE.last_written_registration == payload:
            return

    reg_path = _bridge_json_path()
    try:
        reg_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = reg_path.with_suffix(".json.tmp")
        encoded = json.dumps(payload, indent=2, sort_keys=True) + "\n"
        tmp_path.write_text(encoded, encoding="utf-8")
        os.replace(tmp_path, reg_path)
        with _STATE.lock:
            _STATE.last_written_registration = payload
    except OSError:
        pass


def _remove_bridge_registration() -> None:
    reg_path = _bridge_json_path()
    try:
        reg_path.unlink()
    except FileNotFoundError:
        pass
    except OSError:
        pass
    with _STATE.lock:
        _STATE.last_written_registration = None


# ---------------------------------------------------------------------------
# Safety Guard & Blender Context Helpers
# ---------------------------------------------------------------------------


def _find_forbidden_call(code: str) -> str | None:
    lowered = code.lower()
    for call in FORBIDDEN_CALLS:
        if call in lowered:
            return call
    return None


def _iter_view3d_areas() -> list[tuple[Any, Any, Any]]:
    """Return list of (window, screen, area) tuples for all VIEW_3D areas."""
    results: list[tuple[Any, Any, Any]] = []
    wm = getattr(bpy.context, "window_manager", None)
    windows = getattr(wm, "windows", None) or []
    for win in windows:
        screen = getattr(win, "screen", None)
        areas = getattr(screen, "areas", None) or []
        for area in areas:
            if getattr(area, "type", None) == "VIEW_3D":
                results.append((win, screen, area))
    return results


def _find_override_kwargs(prefer_view3d: bool = True) -> dict[str, Any]:
    wm = getattr(bpy.context, "window_manager", None)
    windows = getattr(wm, "windows", None) or []
    fallback: dict[str, Any] = {}

    for win in windows:
        screen = getattr(win, "screen", None)
        areas = getattr(screen, "areas", None) or []
        if not fallback:
            fallback = {"window": win}
            if screen is not None:
                fallback["screen"] = screen
        for area in areas:
            regions = getattr(area, "regions", None) or []
            win_region = next(
                (r for r in regions if getattr(r, "type", None) == "WINDOW"),
                regions[0] if regions else None,
            )
            candidate: dict[str, Any] = {"window": win, "area": area}
            if screen is not None:
                candidate["screen"] = screen
            if win_region is not None:
                candidate["region"] = win_region

            if prefer_view3d and getattr(area, "type", None) == "VIEW_3D":
                return candidate
            if "area" not in fallback:
                fallback = candidate

    return fallback


def _set_view3d_header_text(text: str | None) -> None:
    for _win, _screen, area in _iter_view3d_areas():
        setter = getattr(area, "header_text_set", None)
        if callable(setter):
            try:
                setter(text)
            except Exception:
                pass


def _push_undo(message: str) -> None:
    ed_ops = getattr(getattr(bpy, "ops", None), "ed", None)
    undo_push = getattr(ed_ops, "undo_push", None)
    if not callable(undo_push):
        return

    override_kwargs = _find_override_kwargs(prefer_view3d=True)
    temp_override = getattr(bpy.context, "temp_override", None)
    if override_kwargs and callable(temp_override):
        try:
            with temp_override(**override_kwargs):
                undo_push(message=message)
            return
        except Exception:
            pass

    try:
        undo_push(message=message)
    except Exception:
        pass


def _format_datablock_label(id_obj: Any) -> str | None:
    if id_obj is None:
        return None
    name = getattr(id_obj, "name", None)
    if not name or not isinstance(name, str):
        return None

    raw_id_type = getattr(id_obj, "id_type", None)
    obj_sub_type = getattr(id_obj, "type", None)

    if raw_id_type == "OBJECT" and obj_sub_type == "CAMERA":
        type_label = "Camera"
    elif raw_id_type == "OBJECT" and obj_sub_type == "LIGHT":
        type_label = "Light"
    elif isinstance(raw_id_type, str) and raw_id_type:
        type_map = {
            "ACTION": "Action",
            "ARMATURE": "Armature",
            "CAMERA": "Camera",
            "COLLECTION": "Collection",
            "CURVE": "Curve",
            "IMAGE": "Image",
            "LIGHT": "Light",
            "MATERIAL": "Material",
            "MESH": "Mesh",
            "NODETREE": "NodeTree",
            "OBJECT": "Object",
            "SCENE": "Scene",
            "TEXTURE": "Texture",
            "WORLD": "World",
        }
        type_label = type_map.get(raw_id_type.upper(), raw_id_type.title())
    else:
        cls_name = type(id_obj).__name__
        if cls_name == "Object" and obj_sub_type == "CAMERA":
            type_label = "Camera"
        elif cls_name == "Object" and obj_sub_type == "LIGHT":
            type_label = "Light"
        else:
            type_label = cls_name

    return f'{type_label} "{name}"'


def _to_float_list(vec: Any) -> list[float] | None:
    if vec is None:
        return None
    try:
        return [round(float(x), 6) for x in vec]
    except TypeError:
        return None


def _format_exec_result(val: Any) -> str | None:
    if val is None:
        return None
    if isinstance(val, str):
        return val
    try:
        return json.dumps(val, default=str)
    except Exception:
        return repr(val)


# ---------------------------------------------------------------------------
# Shot Detection (matches Tools/detect_shots.py 5 strategies per SPEC §8)
# ---------------------------------------------------------------------------


def _natural_sort_key(text: str) -> list[Any]:
    return [int(tok) if tok.isdigit() else tok.lower() for tok in re.split(r"(\d+)", text)]


def _get_sequencer_strips(scene: Any) -> list[Any]:
    se = getattr(scene, "sequence_editor", None)
    if se is None:
        return []
    strips = getattr(se, "strips", None)
    if strips is None:
        strips = getattr(se, "sequences", None)
    return list(strips) if strips is not None else []


def _detect_edit_scene_shots(active_scene: Any) -> list[dict[str, Any]] | None:
    all_scenes = list(getattr(bpy.data, "scenes", []))
    ordered_scenes = [active_scene] + [s for s in all_scenes if s != active_scene]
    for scene in ordered_scenes:
        strips = [
            st
            for st in _get_sequencer_strips(scene)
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


def _detect_camera_marker_shots(scene: Any) -> list[dict[str, Any]] | None:
    markers = list(getattr(scene, "timeline_markers", []))
    bound = [m for m in markers if getattr(m, "camera", None) is not None]
    if not bound:
        return None

    bound.sort(key=lambda m: (int(m.frame), m.name))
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
        end = int(deduped[i + 1].frame) - 1 if i + 1 < len(deduped) else scene_end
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


def _detect_multi_scene_shots() -> list[dict[str, Any]] | None:
    scenes_with_cam = [
        s for s in getattr(bpy.data, "scenes", []) if getattr(s, "camera", None) is not None
    ]
    if len(scenes_with_cam) < 2:
        return None

    scenes_with_cam.sort(key=lambda s: _natural_sort_key(s.name))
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


def _detect_plain_marker_shots(scene: Any) -> list[dict[str, Any]] | None:
    if getattr(scene, "camera", None) is None:
        return None

    scene_start = int(scene.frame_start)
    scene_end = int(scene.frame_end)
    markers = [
        m
        for m in getattr(scene, "timeline_markers", [])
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


def _detect_fallback_shot(scene: Any) -> list[dict[str, Any]]:
    start = int(scene.frame_start)
    end = max(start, int(scene.frame_end))
    cam = getattr(scene, "camera", None)
    return [
        {
            "name": (scene.name or "Scene").strip() or "Scene",
            "scene": scene.name,
            "camera": cam.name if cam is not None else None,
            "frameStart": start,
            "frameEnd": end,
        }
    ]


def detect_live_shots() -> dict[str, Any]:
    active_scene = getattr(bpy.context, "scene", None)
    if active_scene is None:
        scenes = list(getattr(bpy.data, "scenes", []))
        if not scenes:
            return {
                "blendFile": _current_filepath(),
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
    shots = _detect_edit_scene_shots(active_scene)
    if shots is not None:
        strategy = "edit_scene"
    else:
        shots = _detect_camera_marker_shots(active_scene)
        if shots is not None:
            strategy = "camera_markers"
        else:
            shots = _detect_multi_scene_shots()
            if shots is not None:
                strategy = "multi_scene"
            else:
                shots = _detect_plain_marker_shots(active_scene)
                if shots is not None:
                    strategy = "plain_markers"
                else:
                    shots = _detect_fallback_shot(active_scene)
                    strategy = "single_scene"

    ref_scene = active_scene
    if shots:
        scenes_coll = getattr(bpy.data, "scenes", None)
        if scenes_coll is not None and hasattr(scenes_coll, "get"):
            first_scene = scenes_coll.get(shots[0]["scene"])
            if first_scene is not None:
                ref_scene = first_scene

    render = getattr(ref_scene, "render", None)
    return {
        "blendFile": _current_filepath(),
        "fps": int(getattr(render, "fps", 24)),
        "fpsBase": float(getattr(render, "fps_base", 1.0)),
        "resolutionWidth": int(getattr(render, "resolution_x", 1920)),
        "resolutionHeight": int(getattr(render, "resolution_y", 1080)),
        "strategy": strategy,
        "blenderVersion": str(getattr(bpy.app, "version_string", "unknown")),
        "shots": shots,
    }


# ---------------------------------------------------------------------------
# Endpoint Handlers (Main Thread)
# ---------------------------------------------------------------------------


def _handle_ping(_payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    return 200, {
        "ok": True,
        "blender": str(getattr(bpy.app, "version_string", "unknown")),
        "pid": os.getpid(),
        "filepath": _current_filepath(),
        "dirty": bool(getattr(bpy.data, "is_dirty", False)),
    }


def _describe_scene_item(scene: Any, full: bool) -> dict[str, Any]:
    render = getattr(scene, "render", None)
    cam = getattr(scene, "camera", None)
    markers = [
        {
            "name": getattr(m, "name", ""),
            "frame": int(getattr(m, "frame", 0)),
            "camera": m.camera.name if getattr(m, "camera", None) is not None else None,
        }
        for m in sorted(
            getattr(scene, "timeline_markers", []),
            key=lambda m: (int(getattr(m, "frame", 0)), getattr(m, "name", "")),
        )
    ]
    info: dict[str, Any] = {
        "name": scene.name,
        "frameStart": int(getattr(scene, "frame_start", 1)),
        "frameEnd": int(getattr(scene, "frame_end", 250)),
        "frameCurrent": int(getattr(scene, "frame_current", 1)),
        "fps": int(getattr(render, "fps", 24)),
        "fpsBase": float(getattr(render, "fps_base", 1.0)),
        "resolution": [
            int(getattr(render, "resolution_x", 1920)),
            int(getattr(render, "resolution_y", 1080)),
        ],
        "resolutionPercentage": int(getattr(render, "resolution_percentage", 100)),
        "engine": str(getattr(render, "engine", "")),
        "camera": cam.name if cam is not None else None,
        "markers": markers,
        "objectCount": len(getattr(scene, "objects", [])),
    }
    if full:
        world = getattr(scene, "world", None)
        info["world"] = world.name if world is not None else None
        view_settings = getattr(scene, "view_settings", None)
        if view_settings is not None:
            info["colorManagement"] = {
                "viewTransform": str(getattr(view_settings, "view_transform", "")),
                "look": str(getattr(view_settings, "look", "")),
                "exposure": float(getattr(view_settings, "exposure", 0.0)),
                "gamma": float(getattr(view_settings, "gamma", 1.0)),
            }
        cycles = getattr(scene, "cycles", None)
        if cycles is not None:
            info["cyclesSamples"] = int(getattr(cycles, "samples", 0))
        eevee = getattr(scene, "eevee", None)
        if eevee is not None:
            info["eeveeSamples"] = int(getattr(eevee, "taa_render_samples", 0))
    return info


def _describe_object(obj: Any, detailed: bool) -> dict[str, Any]:
    info: dict[str, Any] = {
        "name": obj.name,
        "type": str(getattr(obj, "type", "")),
        "location": _to_float_list(getattr(obj, "location", None)),
        "hideViewport": bool(getattr(obj, "hide_viewport", False)),
        "hideRender": bool(getattr(obj, "hide_render", False)),
    }
    if not detailed:
        return info

    info["rotationEuler"] = _to_float_list(getattr(obj, "rotation_euler", None))
    info["rotationMode"] = str(getattr(obj, "rotation_mode", "XYZ"))
    info["scale"] = _to_float_list(getattr(obj, "scale", None))
    info["dimensions"] = _to_float_list(getattr(obj, "dimensions", None))
    parent = getattr(obj, "parent", None)
    info["parent"] = parent.name if parent is not None else None
    children = getattr(obj, "children", None) or []
    info["children"] = [c.name for c in children]
    users_col = getattr(obj, "users_collection", None) or []
    info["collections"] = [c.name for c in users_col]

    # Materials
    mat_slots = getattr(obj, "material_slots", None) or []
    materials_info: list[dict[str, Any]] = []
    for idx, slot in enumerate(mat_slots):
        mat = getattr(slot, "material", None)
        if mat is None:
            materials_info.append({"slot": idx, "name": None})
            continue
        materials_info.append(
            {
                "slot": idx,
                "name": mat.name,
                "useNodes": bool(getattr(mat, "use_nodes", False)),
            }
        )
    info["materials"] = materials_info

    # Modifiers
    mods = getattr(obj, "modifiers", None) or []
    info["modifiers"] = [
        {
            "name": getattr(m, "name", ""),
            "type": str(getattr(m, "type", "")),
            "showViewport": bool(getattr(m, "show_viewport", True)),
            "showRender": bool(getattr(m, "show_render", True)),
        }
        for m in mods
    ]

    # Constraints
    constraints = getattr(obj, "constraints", None) or []
    info["constraints"] = [
        {
            "name": getattr(c, "name", ""),
            "type": str(getattr(c, "type", "")),
            "target": c.target.name if getattr(c, "target", None) is not None else None,
            "mute": bool(getattr(c, "mute", False)),
            "influence": float(getattr(c, "influence", 1.0)),
        }
        for c in constraints
    ]

    # Animation
    anim = getattr(obj, "animation_data", None)
    action = getattr(anim, "action", None) if anim is not None else None
    if action is not None:
        fcurves = getattr(action, "fcurves", None) or []
        key_frames: set[int] = set()
        for fc in fcurves:
            for kp in getattr(fc, "keyframe_points", None) or []:
                co = getattr(kp, "co", None)
                if co is not None and len(co) >= 1:
                    key_frames.add(int(round(co[0])))
        info["animation"] = {
            "hasAction": True,
            "actionName": action.name,
            "fcurvesCount": len(fcurves),
            "keyframes": sorted(key_frames)[:100],
        }
    else:
        info["animation"] = {"hasAction": False}

    # Type-specific datablock info
    data = getattr(obj, "data", None)
    if data is not None:
        obj_type = getattr(obj, "type", "")
        if obj_type == "CAMERA":
            dof = getattr(data, "dof", None)
            info["camera"] = {
                "lens": float(getattr(data, "lens", 50.0)),
                "sensorWidth": float(getattr(data, "sensor_width", 36.0)),
                "clipStart": float(getattr(data, "clip_start", 0.1)),
                "clipEnd": float(getattr(data, "clip_end", 1000.0)),
                "dofUse": bool(getattr(dof, "use_dof", False)) if dof else False,
                "dofFocusDistance": float(getattr(dof, "focus_distance", 10.0)) if dof else None,
                "dofFstop": float(getattr(dof, "aperture_fstop", 2.8)) if dof else None,
            }
        elif obj_type == "LIGHT":
            light_info: dict[str, Any] = {
                "lightType": str(getattr(data, "type", "")),
                "energy": float(getattr(data, "energy", 0.0)),
                "color": _to_float_list(getattr(data, "color", None)),
            }
            if hasattr(data, "shadow_soft_size"):
                light_info["shadowSoftSize"] = float(getattr(data, "shadow_soft_size", 0.0))
            if hasattr(data, "size"):
                light_info["size"] = float(getattr(data, "size", 0.0))
            info["light"] = light_info
        elif obj_type == "MESH":
            info["mesh"] = {
                "vertices": len(getattr(data, "vertices", [])),
                "edges": len(getattr(data, "edges", [])),
                "polygons": len(getattr(data, "polygons", [])),
            }

    return info


def _handle_scene(payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    detail = str(payload.get("detail") or "summary").strip() or "summary"

    if detail.startswith("object:"):
        obj_name = detail[len("object:") :].strip()
        objects_coll = getattr(bpy.data, "objects", None)
        obj = objects_coll.get(obj_name) if objects_coll is not None and hasattr(objects_coll, "get") else None
        if obj is None:
            return 404, {"ok": False, "error": f"Object '{obj_name}' not found."}
        return 200, {
            "ok": True,
            "detail": detail,
            "object": _describe_object(obj, detailed=True),
        }

    is_full = detail.lower() == "full"
    active_scene = getattr(bpy.context, "scene", None)
    all_scenes = list(getattr(bpy.data, "scenes", []))
    all_objects = list(getattr(bpy.data, "objects", []))

    cameras = [o.name for o in all_objects if getattr(o, "type", None) == "CAMERA"]
    lights = []
    for o in all_objects:
        if getattr(o, "type", None) == "LIGHT":
            ld = getattr(o, "data", None)
            light_entry: dict[str, Any] = {
                "name": o.name,
                "type": str(getattr(ld, "type", "")) if ld else "",
                "energy": float(getattr(ld, "energy", 0.0)) if ld else 0.0,
                "location": _to_float_list(getattr(o, "location", None)),
            }
            if is_full and ld is not None:
                light_entry["color"] = _to_float_list(getattr(ld, "color", None))
            lights.append(light_entry)

    materials = [m.name for m in getattr(bpy.data, "materials", [])]
    worlds = [w.name for w in getattr(bpy.data, "worlds", [])]

    if is_full:
        obj_list = [_describe_object(o, detailed=True) for o in all_objects]
        truncated = False
    else:
        obj_list = [_describe_object(o, detailed=False) for o in all_objects[:MAX_SUMMARY_OBJECTS]]
        truncated = len(all_objects) > MAX_SUMMARY_OBJECTS

    return 200, {
        "ok": True,
        "detail": "full" if is_full else "summary",
        "filepath": _current_filepath(),
        "dirty": bool(getattr(bpy.data, "is_dirty", False)),
        "blender": str(getattr(bpy.app, "version_string", "unknown")),
        "activeScene": active_scene.name if active_scene is not None else None,
        "scenes": [_describe_scene_item(s, full=is_full) for s in all_scenes],
        "cameras": cameras,
        "lights": lights,
        "materials": materials,
        "worlds": worlds,
        "objectCount": len(all_objects),
        "objectsTruncated": truncated,
        "objects": obj_list,
    }


def _handle_exec(payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    code = payload.get("code")
    if not isinstance(code, str) or not code.strip():
        return 400, {
            "ok": False,
            "stdout": "",
            "stderr": "",
            "result": None,
            "changedDatablocks": [],
            "error": "Missing or empty 'code' field.",
        }

    forbidden = _find_forbidden_call(code)
    if forbidden is not None:
        return 400, {
            "ok": False,
            "stdout": "",
            "stderr": "",
            "result": None,
            "changedDatablocks": [],
            "error": f"Refused unsafe Blender call '{forbidden}' to protect the open session.",
        }

    raw_label = payload.get("label")
    label = raw_label.strip() if isinstance(raw_label, str) and raw_label.strip() else "Edit"

    changed_blocks: set[str] = set()

    def _on_depsgraph_update(scene: Any, depsgraph: Any = None) -> None:
        if depsgraph is None:
            return
        updates = getattr(depsgraph, "updates", None) or []
        for upd in updates:
            id_obj = getattr(upd, "id", None)
            if id_obj is None:
                continue
            orig = getattr(id_obj, "original", id_obj)
            formatted = _format_datablock_label(orig)
            if formatted:
                changed_blocks.add(formatted)

    stdout_buf = io.StringIO()
    stderr_buf = io.StringIO()
    ok = True
    error_msg: str | None = None
    exec_result: Any = None

    with _STATE.lock:
        _STATE.active_label = label

    _set_view3d_header_text(f"Claude is editing: {label}…")
    _push_undo(f"Claude: {label}")

    handlers = getattr(bpy.app, "handlers", None)
    deps_handlers = getattr(handlers, "depsgraph_update_post", None)
    listener_attached = False
    if deps_handlers is not None and hasattr(deps_handlers, "append"):
        deps_handlers.append(_on_depsgraph_update)
        listener_attached = True

    try:
        ns: dict[str, Any] = {
            "bpy": bpy,
            "mathutils": mathutils,
            "C": bpy.context,
            "D": bpy.data,
            "result": None,
        }
        with contextlib.redirect_stdout(stdout_buf), contextlib.redirect_stderr(stderr_buf):
            compiled = compile(code, f"<shot_review:{label}>", "exec")
            exec(compiled, ns, ns)
        exec_result = ns.get("result")

        # Flush depsgraph updates so changed datablocks are captured before detaching listener.
        view_layer = getattr(bpy.context, "view_layer", None)
        if view_layer is not None and callable(getattr(view_layer, "update", None)):
            try:
                view_layer.update()
            except Exception:
                pass
    except Exception as exc:
        ok = False
        error_msg = str(exc)
        stderr_buf.write(traceback.format_exc())
    finally:
        if listener_attached and deps_handlers is not None:
            try:
                deps_handlers.remove(_on_depsgraph_update)
            except ValueError:
                pass
        _push_undo(f"Claude: {label}")
        _set_view3d_header_text(None)
        with _STATE.lock:
            _STATE.active_label = None
            _STATE.last_command_label = label
            _STATE.last_command_time = _utc_iso8601_now()
            _STATE.last_command_ok = ok
        _write_bridge_registration(force=False)

    return 200, {
        "ok": ok,
        "stdout": stdout_buf.getvalue(),
        "stderr": stderr_buf.getvalue(),
        "result": _format_exec_result(exec_result),
        "changedDatablocks": sorted(changed_blocks),
        "error": error_msg,
    }


def _handle_snapshot(payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    raw_path = payload.get("path")
    if not isinstance(raw_path, str) or not raw_path.strip():
        return 400, {"ok": False, "path": "", "error": "Missing or empty 'path' field."}

    target = os.path.abspath(os.path.expanduser(raw_path.strip()))
    try:
        Path(target).parent.mkdir(parents=True, exist_ok=True)
        bpy.ops.wm.save_as_mainfile(filepath=target, copy=True, relative_remap=True)
    except Exception as exc:
        return 500, {"ok": False, "path": target, "error": f"Snapshot failed: {exc}"}

    return 200, {"ok": True, "path": target}


def _handle_look(payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    raw_path = payload.get("path")
    if not isinstance(raw_path, str) or not raw_path.strip():
        return 400, {"ok": False, "path": "", "error": "Missing or empty 'path' field."}

    target = os.path.abspath(os.path.expanduser(raw_path.strip()))
    scene = getattr(bpy.context, "scene", None)
    if scene is None:
        return 500, {"ok": False, "path": target, "error": "No active Blender scene."}

    render = scene.render
    img_settings = render.image_settings

    # Save original scene state so everything is restored in finally.
    orig_frame = int(scene.frame_current)
    orig_camera = getattr(scene, "camera", None)
    orig_filepath = render.filepath
    orig_file_format = img_settings.file_format
    orig_res_x = int(render.resolution_x)
    orig_res_y = int(render.resolution_y)
    orig_res_pct = int(render.resolution_percentage)
    orig_use_ext = getattr(render, "use_file_extension", True)

    target_camera_name = payload.get("camera")
    target_frame = payload.get("frame")
    raw_width = payload.get("width")
    width = int(raw_width) if isinstance(raw_width, (int, float)) else 1280
    width = max(160, min(3840, width))

    resolved_frame = int(target_frame) if isinstance(target_frame, (int, float)) else orig_frame
    resolved_camera_name = orig_camera.name if orig_camera is not None else None

    override_kwargs = _find_override_kwargs(prefer_view3d=True)
    view3d_region3d = None
    orig_view_perspective = None

    try:
        Path(target).parent.mkdir(parents=True, exist_ok=True)

        if isinstance(target_camera_name, str) and target_camera_name.strip():
            cam_obj = bpy.data.objects.get(target_camera_name.strip())
            if cam_obj is None:
                return 404, {
                    "ok": False,
                    "path": target,
                    "frame": resolved_frame,
                    "width": width,
                    "source": "bridge",
                    "error": f"Camera '{target_camera_name}' not found.",
                }
            scene.camera = cam_obj
            resolved_camera_name = cam_obj.name

        if isinstance(target_frame, (int, float)):
            if callable(getattr(scene, "frame_set", None)):
                scene.frame_set(resolved_frame)
            else:
                scene.frame_current = resolved_frame

        aspect = orig_res_y / max(1, orig_res_x)
        height = max(1, int(round(width * aspect)))

        render.resolution_x = width
        render.resolution_y = height
        render.resolution_percentage = 100
        img_settings.file_format = "PNG"
        if hasattr(render, "use_file_extension"):
            render.use_file_extension = False
        render.filepath = target

        area = override_kwargs.get("area")
        if area is not None and getattr(area, "type", None) == "VIEW_3D":
            spaces = getattr(area, "spaces", None)
            active_space = getattr(spaces, "active", None) if spaces is not None else None
            r3d = getattr(active_space, "region_3d", None) if active_space is not None else None
            if r3d is not None and hasattr(r3d, "view_perspective"):
                view3d_region3d = r3d
                orig_view_perspective = r3d.view_perspective
                r3d.view_perspective = "CAMERA"

        temp_override = getattr(bpy.context, "temp_override", None)
        if override_kwargs and callable(temp_override):
            with temp_override(**override_kwargs):
                bpy.ops.render.opengl(write_still=True)
        else:
            bpy.ops.render.opengl(write_still=True)

        # Handle case where Blender appended .png even if use_file_extension was False
        if not os.path.exists(target) and os.path.exists(target + ".png"):
            os.replace(target + ".png", target)

        if not os.path.exists(target):
            return 500, {
                "ok": False,
                "path": target,
                "camera": resolved_camera_name,
                "frame": resolved_frame,
                "width": width,
                "source": "bridge",
                "error": "Viewport render completed without writing output image.",
            }

        return 200, {
            "ok": True,
            "path": target,
            "camera": resolved_camera_name,
            "frame": resolved_frame,
            "width": width,
            "source": "bridge",
        }
    except Exception as exc:
        return 500, {
            "ok": False,
            "path": target,
            "camera": resolved_camera_name,
            "frame": resolved_frame,
            "width": width,
            "source": "bridge",
            "error": f"Viewport look render failed: {exc}",
        }
    finally:
        try:
            if view3d_region3d is not None and orig_view_perspective is not None:
                view3d_region3d.view_perspective = orig_view_perspective
        except Exception:
            pass
        try:
            scene.camera = orig_camera
        except Exception:
            pass
        try:
            if callable(getattr(scene, "frame_set", None)):
                scene.frame_set(orig_frame)
            else:
                scene.frame_current = orig_frame
        except Exception:
            pass
        try:
            render.resolution_x = orig_res_x
            render.resolution_y = orig_res_y
            render.resolution_percentage = orig_res_pct
            img_settings.file_format = orig_file_format
            if hasattr(render, "use_file_extension"):
                render.use_file_extension = orig_use_ext
            render.filepath = orig_filepath
        except Exception:
            pass


def _handle_save(_payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    filepath = _current_filepath()
    if not filepath:
        return 400, {
            "ok": False,
            "filepath": "",
            "dirty": bool(getattr(bpy.data, "is_dirty", False)),
            "error": "File has not been saved yet; save it in Blender first.",
        }

    try:
        bpy.ops.wm.save_mainfile()
    except Exception as exc:
        return 500, {
            "ok": False,
            "filepath": filepath,
            "dirty": bool(getattr(bpy.data, "is_dirty", False)),
            "error": f"Save failed: {exc}",
        }

    _write_bridge_registration(force=True)
    return 200, {
        "ok": True,
        "filepath": _current_filepath(),
        "dirty": bool(getattr(bpy.data, "is_dirty", False)),
    }


def _handle_shots(_payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    return 200, detect_live_shots()


# ---------------------------------------------------------------------------
# Main-Thread Queue Pump & HTTP Server
# ---------------------------------------------------------------------------


def _enqueue_main_thread(
    handler_fn: Callable[[dict[str, Any]], tuple[int, dict[str, Any]]],
    payload: dict[str, Any],
    timeout: float,
) -> tuple[int, dict[str, Any]]:
    done = threading.Event()
    result_box: dict[str, Any] = {}
    _STATE.job_queue.put((handler_fn, payload, done, result_box))
    if not done.wait(timeout=timeout):
        return 504, {
            "ok": False,
            "error": f"Blender main-thread operation timed out after {int(timeout)}s.",
        }
    return result_box.get("status", 500), result_box.get(
        "body", {"ok": False, "error": "Missing bridge handler result."}
    )


def _pump_queue() -> float | None:
    with _STATE.lock:
        if not _STATE.running:
            return None

    while True:
        try:
            handler_fn, payload, done, result_box = _STATE.job_queue.get_nowait()
        except queue.Empty:
            break

        try:
            status, body = handler_fn(payload)
            result_box["status"] = status
            result_box["body"] = body
        except Exception as exc:
            result_box["status"] = 500
            result_box["body"] = {
                "ok": False,
                "error": f"Unhandled bridge error: {exc}",
                "traceback": traceback.format_exc(),
            }
        finally:
            done.set()

    now = time.monotonic()
    with _STATE.lock:
        should_sync = (now - _STATE.last_dirty_sync) >= DIRTY_SYNC_INTERVAL_SECONDS
        if should_sync:
            _STATE.last_dirty_sync = now

    if should_sync:
        _write_bridge_registration(force=False)
        _read_hub_token()

    return PUMP_INTERVAL_SECONDS


def dispatch_http_request(
    method: str,
    raw_path: str,
    auth_header: str | None,
    body_bytes: bytes | None = None,
) -> tuple[int, dict[str, Any]]:
    """Core HTTP request router (also directly testable in-process without loopback TCP)."""
    if not _verify_auth(auth_header):
        return 401, {
            "ok": False,
            "error": "Unauthorized: invalid or missing bearer token.",
        }

    parsed = urllib.parse.urlsplit(raw_path)
    path = parsed.path
    query = urllib.parse.parse_qs(parsed.query)

    payload: dict[str, Any] = {}
    if method == "POST" and body_bytes:
        try:
            decoded = json.loads(body_bytes.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as exc:
            return 400, {"ok": False, "error": f"Invalid JSON body: {exc}"}
        if not isinstance(decoded, dict):
            return 400, {"ok": False, "error": "JSON request body must be an object."}
        payload = decoded

    if method == "GET":
        if path == "/ping":
            return _enqueue_main_thread(_handle_ping, {}, DEFAULT_TIMEOUT_SECONDS)
        if path == "/scene":
            detail = (query.get("detail") or ["summary"])[0]
            return _enqueue_main_thread(_handle_scene, {"detail": detail}, DEFAULT_TIMEOUT_SECONDS)
        if path == "/shots":
            return _enqueue_main_thread(_handle_shots, {}, DEFAULT_TIMEOUT_SECONDS)
        return 404, {"ok": False, "error": f"Unknown GET endpoint: {path}"}

    if method == "POST":
        if path == "/exec":
            code = payload.get("code")
            if isinstance(code, str):
                forbidden = _find_forbidden_call(code)
                if forbidden is not None:
                    return 400, {
                        "ok": False,
                        "stdout": "",
                        "stderr": "",
                        "result": None,
                        "changedDatablocks": [],
                        "error": f"Refused unsafe Blender call '{forbidden}' to protect the open session.",
                    }
            return _enqueue_main_thread(_handle_exec, payload, EXEC_TIMEOUT_SECONDS)
        if path == "/snapshot":
            return _enqueue_main_thread(_handle_snapshot, payload, SNAPSHOT_TIMEOUT_SECONDS)
        if path == "/look":
            return _enqueue_main_thread(_handle_look, payload, LOOK_TIMEOUT_SECONDS)
        if path == "/save":
            return _enqueue_main_thread(_handle_save, payload, DEFAULT_TIMEOUT_SECONDS)
        return 404, {"ok": False, "error": f"Unknown POST endpoint: {path}"}

    return 405, {"ok": False, "error": f"Method not allowed: {method}"}


class _BridgeHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class _BridgeRequestHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: Any) -> None:
        # Keep Blender's console clean.
        pass

    def _send_json(self, status: int, body: dict[str, Any]) -> None:
        encoded = json.dumps(body, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(encoded)

    def _handle_request(self, method: str) -> None:
        body_bytes = b""
        if method == "POST":
            length_header = self.headers.get("Content-Length")
            if length_header:
                try:
                    length = int(length_header)
                except ValueError:
                    self._send_json(400, {"ok": False, "error": "Invalid Content-Length header."})
                    return
                if length > 0:
                    body_bytes = self.rfile.read(length)

        status, body = dispatch_http_request(
            method=method,
            raw_path=self.path,
            auth_header=self.headers.get("Authorization"),
            body_bytes=body_bytes,
        )
        self._send_json(status, body)

    def do_GET(self) -> None:
        self._handle_request("GET")

    def do_POST(self) -> None:
        self._handle_request("POST")


# ---------------------------------------------------------------------------
# Blender File Handlers
# ---------------------------------------------------------------------------


def _make_persistent(fn: Callable[..., Any]) -> Callable[..., Any]:
    handlers = getattr(bpy.app, "handlers", None)
    persistent = getattr(handlers, "persistent", None)
    if callable(persistent):
        return persistent(fn)
    return fn


@_make_persistent
def _on_load_post(_dummy: Any = None) -> None:
    _write_bridge_registration(force=True)


@_make_persistent
def _on_save_post(_dummy: Any = None) -> None:
    _write_bridge_registration(force=True)


# ---------------------------------------------------------------------------
# Server Lifecycle
# ---------------------------------------------------------------------------


def _start_bridge() -> bool:
    if getattr(bpy.app, "background", False):
        return False

    with _STATE.lock:
        if _STATE.running:
            return True

    server: _BridgeHTTPServer | None = None
    bound_port: int | None = None
    for port in BRIDGE_PORT_RANGE:
        try:
            server = _BridgeHTTPServer((BRIDGE_HOST, port), _BridgeRequestHandler)
            bound_port = int(server.server_address[1])
            break
        except OSError:
            continue

    if server is None or bound_port is None:
        return False

    _read_hub_token()

    thread = threading.Thread(
        target=server.serve_forever,
        kwargs={"poll_interval": 0.2},
        name="ShotReviewBridgeHTTP",
        daemon=True,
    )

    with _STATE.lock:
        _STATE.server = server
        _STATE.server_thread = thread
        _STATE.port = bound_port
        _STATE.started_at = _utc_iso8601_now()
        _STATE.running = True
        _STATE.last_dirty_sync = time.monotonic()

    thread.start()
    _write_bridge_registration(force=True)

    timers = getattr(bpy.app, "timers", None)
    if timers is not None and callable(getattr(timers, "register", None)):
        if not (callable(getattr(timers, "is_registered", None)) and timers.is_registered(_pump_queue)):
            timers.register(_pump_queue, first_interval=PUMP_INTERVAL_SECONDS, persistent=True)

    handlers = getattr(bpy.app, "handlers", None)
    if handlers is not None:
        load_post = getattr(handlers, "load_post", None)
        if load_post is not None and _on_load_post not in load_post:
            load_post.append(_on_load_post)
        save_post = getattr(handlers, "save_post", None)
        if save_post is not None and _on_save_post not in save_post:
            save_post.append(_on_save_post)

    with _STATE.lock:
        need_atexit = not _STATE.atexit_registered
        if need_atexit:
            _STATE.atexit_registered = True
    if need_atexit:
        atexit.register(_remove_bridge_registration)

    return True


def _stop_bridge() -> None:
    with _STATE.lock:
        was_running = _STATE.running
        _STATE.running = False
        server = _STATE.server
        thread = _STATE.server_thread
        _STATE.server = None
        _STATE.server_thread = None
        _STATE.port = None
        _STATE.active_label = None

    timers = getattr(bpy.app, "timers", None)
    if timers is not None and callable(getattr(timers, "unregister", None)):
        try:
            if not callable(getattr(timers, "is_registered", None)) or timers.is_registered(_pump_queue):
                timers.unregister(_pump_queue)
        except Exception:
            pass

    handlers = getattr(bpy.app, "handlers", None)
    if handlers is not None:
        load_post = getattr(handlers, "load_post", None)
        if load_post is not None and _on_load_post in load_post:
            try:
                load_post.remove(_on_load_post)
            except ValueError:
                pass
        save_post = getattr(handlers, "save_post", None)
        if save_post is not None and _on_save_post in save_post:
            try:
                save_post.remove(_on_save_post)
            except ValueError:
                pass

    if server is not None:
        try:
            server.shutdown()
        except Exception:
            pass
        try:
            server.server_close()
        except Exception:
            pass

    if thread is not None and thread.is_alive():
        thread.join(timeout=2.0)

    # Wake any queued callers if stopping while requests are pending.
    while True:
        try:
            _fn, _payload, done, result_box = _STATE.job_queue.get_nowait()
            result_box["status"] = 503
            result_box["body"] = {"ok": False, "error": "Shot Review Bridge is shutting down."}
            done.set()
        except queue.Empty:
            break

    if was_running:
        _remove_bridge_registration()


# ---------------------------------------------------------------------------
# 3D View N-Panel & Operator
# ---------------------------------------------------------------------------


class SHOTREVIEW_OT_open_in_app(bpy.types.Operator):
    bl_idname = "shot_review.open_in_app"
    bl_label = "Open in Shot Review"
    bl_description = "Open the current .blend file in the Shot Review app"

    def execute(self, context: Any) -> set[str]:
        filepath = _current_filepath()
        if not filepath:
            self.report({"WARNING"}, "Save this .blend file first before opening in Shot Review.")
            return {"CANCELLED"}

        encoded = urllib.parse.quote(filepath, safe="")
        url = f"shotreview://open?path={encoded}"
        try:
            subprocess.Popen(["open", url])
        except OSError as exc:
            self.report({"ERROR"}, f"Could not launch Shot Review: {exc}")
            return {"CANCELLED"}
        return {"FINISHED"}


class VIEW3D_PT_shot_review(bpy.types.Panel):
    bl_label = "Shot Review"
    bl_idname = "VIEW3D_PT_shot_review"
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Shot Review"

    def draw(self, context: Any) -> None:
        layout = self.layout
        with _STATE.lock:
            running = _STATE.running
            port = _STATE.port
            hub_connected = _STATE.hub_connected
            active_label = _STATE.active_label
            last_label = _STATE.last_command_label
            last_time = _STATE.last_command_time
            last_ok = _STATE.last_command_ok

        box = layout.box()
        if running and port is not None:
            box.label(text=f"Bridge: 127.0.0.1:{port}", icon="LINKED")
            if hub_connected:
                box.label(text="Hub: Connected", icon="CHECKMARK")
            else:
                box.label(text="Hub: Waiting for Shot Review", icon="TIME")
        else:
            box.label(text="Bridge: Inactive", icon="UNLINKED")

        filepath = _current_filepath()
        if not filepath:
            box.label(text="File: Unsaved (.blend not saved)", icon="ERROR")
        elif getattr(bpy.data, "is_dirty", False):
            box.label(text="File: Unsaved changes", icon="DOT")
        else:
            box.label(text="File: Saved", icon="FILE_TICK")

        if active_label:
            row = layout.row()
            row.label(text=f"Editing: {active_label}…", icon="SORTTIME")

        if last_label:
            cmd_box = layout.box()
            status_icon = "CHECKMARK" if last_ok else "CANCEL"
            cmd_box.label(text=f"Last: {last_label}", icon=status_icon)
            if last_time:
                cmd_box.label(text=last_time)

        layout.separator()
        layout.operator("shot_review.open_in_app", icon="PLAY")


_CLASSES = (
    SHOTREVIEW_OT_open_in_app,
    VIEW3D_PT_shot_review,
)


def register() -> None:
    for cls in _CLASSES:
        bpy.utils.register_class(cls)

    # Critical guard: NEVER start the server, timers, or bridge registration in -b mode.
    if getattr(bpy.app, "background", False):
        return

    _start_bridge()


def unregister() -> None:
    _stop_bridge()
    for cls in reversed(_CLASSES):
        try:
            bpy.utils.unregister_class(cls)
        except Exception:
            pass
