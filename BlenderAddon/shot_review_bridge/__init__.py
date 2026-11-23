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
import importlib
import io
import json
import math
import os
from pathlib import Path
import queue
import re
import socketserver
import subprocess
import threading
import time
import traceback
from typing import Any, Callable, NamedTuple
import urllib.parse

import bpy
import mathutils

if __package__:
    from . import shot_detection

    # Re-read it when the add-on is reloaded or upgraded in a running Blender.
    shot_detection = importlib.reload(shot_detection)
else:  # loaded as a single file (no package): load the sibling by path
    import importlib.util as _importlib_util

    _spec = _importlib_util.spec_from_file_location(
        "shot_review_bridge_shot_detection", str(Path(__file__).with_name("shot_detection.py"))
    )
    assert _spec is not None and _spec.loader is not None
    shot_detection = _importlib_util.module_from_spec(_spec)
    _spec.loader.exec_module(shot_detection)


# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

BRIDGE_VERSION = "1.3.0"  # keep in step with blender_manifest.toml and ShotReviewInfo.bridgeVersion
BRIDGE_HOST = "127.0.0.1"
BRIDGE_PORT_RANGE = range(9520, 9530)  # 9520..9529 inclusive
PUMP_INTERVAL_SECONDS = 0.05
DIRTY_SYNC_INTERVAL_SECONDS = 3.0
DEFAULT_TIMEOUT_SECONDS = 30.0
EXEC_TIMEOUT_SECONDS = 120.0
SNAPSHOT_TIMEOUT_SECONDS = 120.0
LOOK_TIMEOUT_SECONDS = 120.0
MAX_SUMMARY_OBJECTS = 200
MAX_BODY_BYTES = 8 * 1024 * 1024  # largest request body the bridge reads
SOCKET_IDLE_TIMEOUT_SECONDS = 30.0  # a client that stops sending is dropped

# Calls that would replace, reload or close Duvan's open session. The code text
# is scanned for these, and while Claude's code runs the operators themselves
# refuse (see _guard_session_ops), so an accident can't slip past the scan.
FORBIDDEN_CALLS: tuple[str, ...] = (
    "open_mainfile",
    "read_homefile",
    "read_factory_settings",
    "revert_mainfile",
    "quit_blender",
    "recover_last_session",
    "recover_auto_save",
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
        # Jobs finishing on the next pump tick (main thread only).
        self.deferred_jobs: list[Any] = []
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


def _hub_stat() -> tuple[int, int, int] | None:
    try:
        st = _hub_json_path().stat()
    except OSError:
        return None
    return (st.st_mtime_ns, st.st_ino, st.st_size)


def _cached_hub_token() -> str | None:
    """The cached token while hub.json is unchanged on disk, else None."""
    current_stat = _hub_stat()
    with _STATE.lock:
        if current_stat is not None and _STATE.cached_token is not None and _STATE.cached_hub_stat == current_stat:
            return _STATE.cached_token
    return None


def _refresh_hub_token() -> None:
    """Re-read hub.json only when it changed on disk (or went away)."""
    if _cached_hub_token() is None:
        _read_hub_token()


def _verify_auth(auth_header: str | None) -> bool:
    if not auth_header or not isinstance(auth_header, str):
        return False
    parts = auth_header.strip().split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return False
    presented = parts[1].strip()
    if not presented:
        return False

    cached = _cached_hub_token()
    if cached is not None and hmac.compare_digest(presented, cached):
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
        "bridgeVersion": BRIDGE_VERSION,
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


_SAVE_AS_CALL = re.compile(r"save_as_mainfile\s*\(")
_COPY_TRUE = re.compile(r"\bcopy\s*=\s*True\b")


def _call_arguments(code: str, open_paren: int) -> str:
    """Text between `(` at `open_paren` and its matching `)` (rough: ignores strings)."""
    depth = 0
    for idx in range(open_paren, len(code)):
        ch = code[idx]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return code[open_paren + 1 : idx]
    return code[open_paren + 1 :]


def _find_forbidden_call(code: str) -> str | None:
    lowered = code.lower()
    for call in FORBIDDEN_CALLS:
        if call in lowered:
            return call
    # Save As without copy=True repoints the open session at another file.
    for match in _SAVE_AS_CALL.finditer(code):
        if not _COPY_TRUE.search(_call_arguments(code, match.end() - 1)):
            return "save_as_mainfile without copy=True"
    return None


def _op_refusal(idname: str, kwargs: dict[str, Any]) -> str | None:
    """Why the operator `idname` (e.g. "wm.open_mainfile") must not run from Claude's code."""
    module, _, func = idname.partition(".")
    if module != "wm":
        return None
    if func in FORBIDDEN_CALLS:
        return idname
    if func == "save_as_mainfile" and not kwargs.get("copy", False):
        return "wm.save_as_mainfile without copy=True"
    if func == "save_mainfile":
        target = kwargs.get("filepath")
        current = _current_filepath()
        if isinstance(target, str) and target.strip():
            resolved = os.path.abspath(os.path.expanduser(target.strip()))
            if not current or resolved != current:
                return "wm.save_mainfile to another file"
    return None


class _GuardedOperator:
    """Stands in for a session-replacing operator while Claude's code runs."""

    __slots__ = ("_idname", "_real")

    def __init__(self, idname: str, real: Any) -> None:
        self._idname = idname
        self._real = real

    def __call__(self, *args: Any, **kwargs: Any) -> Any:
        reason = _op_refusal(self._idname, kwargs)
        if reason is not None:
            raise RuntimeError(f"Refused unsafe Blender call '{reason}' to protect the open session.")
        return self._real(*args, **kwargs)

    def __getattr__(self, name: str) -> Any:
        return getattr(self._real, name)

    def __repr__(self) -> str:
        return f"<guarded bpy.ops.{self._idname}>"


_GUARDED_WM_OPS = frozenset(FORBIDDEN_CALLS) | {"save_as_mainfile", "save_mainfile"}


@contextlib.contextmanager
def _guard_session_ops():
    """While Claude's code runs, `bpy.ops.wm.<session op>` refuses to replace the session.

    Blender builds each `bpy.ops.<module>.<op>` through `bpy.ops._op_create_function`
    (scripts/modules/bpy/ops.py), so wrapping that one function covers every way
    of reaching an operator from Python (`bpy.ops.wm.x`, `getattr`, aliases).
    The original is put back afterwards, even when the code raises.
    """
    ops_mod = getattr(bpy, "ops", None)
    original = getattr(ops_mod, "_op_create_function", None)
    if not callable(original):
        yield
        return

    def guarded_create(module: str, func: str) -> Any:
        real = original(module, func)
        if str(module).lower() == "wm" and str(func).lower() in _GUARDED_WM_OPS:
            return _GuardedOperator(f"wm.{str(func).lower()}", real)
        return real

    setattr(ops_mod, "_op_create_function", guarded_create)
    try:
        yield
    finally:
        setattr(ops_mod, "_op_create_function", original)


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
        try:
            return repr(val)
        except Exception:
            return f"<{type(val).__name__}>"


# ---------------------------------------------------------------------------
# Animation (legacy actions + Blender 4.4+/5 layered actions)
# ---------------------------------------------------------------------------


def _action_fcurves(action: Any, slot: Any = None) -> list[Any]:
    """F-curves of `action`, limited to `slot` when given.

    Blender 5 keeps keys in layers → strips → channelbags (one per slot) and no
    longer has `Action.fcurves`; files from Blender 4.3 and older only have it.
    """
    if action is None:
        return []
    layers = list(getattr(action, "layers", None) or [])
    if not layers:
        return list(getattr(action, "fcurves", None) or [])

    curves: list[Any] = []
    for layer in layers:
        for strip in getattr(layer, "strips", None) or []:
            if slot is not None and callable(getattr(strip, "channelbag", None)):
                try:
                    bag = strip.channelbag(slot)
                except Exception:
                    bag = None
                bags = [bag] if bag is not None else []
            else:
                bags = list(getattr(strip, "channelbags", None) or [])
            for bag in bags:
                curves.extend(getattr(bag, "fcurves", None) or [])
    return curves


def _animation_summary(id_obj: Any) -> dict[str, Any]:
    anim = getattr(id_obj, "animation_data", None)
    action = getattr(anim, "action", None) if anim is not None else None
    drivers = list(getattr(anim, "drivers", None) or []) if anim is not None else []
    if action is None:
        summary: dict[str, Any] = {"hasAction": False}
        if drivers:
            summary["driversCount"] = len(drivers)
        return summary

    slot = getattr(anim, "action_slot", None)
    fcurves = _action_fcurves(action, slot)
    key_frames: set[int] = set()
    channels: set[str] = set()
    for fc in fcurves:
        channels.add(f"{getattr(fc, 'data_path', '')}[{int(getattr(fc, 'array_index', 0))}]")
        for kp in getattr(fc, "keyframe_points", None) or []:
            co = getattr(kp, "co", None)
            if co is not None and len(co) >= 1:
                key_frames.add(int(round(co[0])))

    summary = {
        "hasAction": True,
        "actionName": action.name,
        "fcurvesCount": len(fcurves),
        "keyframes": sorted(key_frames)[:100],
        "channels": sorted(channels)[:50],
    }
    if slot is not None:
        summary["slot"] = getattr(slot, "name_display", None) or getattr(slot, "identifier", None)
    if drivers:
        summary["driversCount"] = len(drivers)
    return summary


# ---------------------------------------------------------------------------
# Change Tracking for /exec
#
# `depsgraph_update_post` alone misses edits: a `frame_set()` after an edit
# evaluates the pending updates as a frame change, so keyframe and transform
# edits vanish and only "Scene" is reported, and a read-only frame round trip
# looks like a Scene edit. So /exec compares cheap before/after signatures of
# objects, actions, cameras, lights and scene settings, and keeps depsgraph
# updates only for data those signatures don't cover (meshes, materials, …).
# ---------------------------------------------------------------------------

_SCALAR_PROP_TYPES = {"BOOLEAN", "INT", "FLOAT", "STRING", "ENUM"}
_FRAME_PROPS = {"frame_current", "frame_float", "frame_subframe", "frame_current_final"}
_SKIP_PROPS = {"rna_type", "users", "session_uid", "is_evaluated", "original", "tag", "is_runtime_data"}
_SCENE_STRUCT_PATHS = (
    "render",
    "render.image_settings",
    "view_settings",
    "display_settings",
    "display",
    "display.shading",
    "eevee",
    "cycles",
)
# Object properties that change what a render shows (a full RNA walk is too slow on big scenes).
# No `bound_box`: animated geometry (e.g. a Geometry Nodes frame counter) changes it between frames.
_OBJECT_FIELDS = (
    "location",
    "rotation_mode",
    "rotation_euler",
    "rotation_quaternion",
    "rotation_axis_angle",
    "scale",
    "delta_location",
    "delta_rotation_euler",
    "delta_rotation_quaternion",
    "delta_scale",
    "hide_render",
    "hide_viewport",
    "visible_camera",
    "visible_diffuse",
    "visible_glossy",
    "visible_transmission",
    "visible_volume_scatter",
    "visible_shadow",
    "is_holdout",
    "is_shadow_catcher",
    "color",
    "display_type",
    "pass_index",
    "instance_type",
    "track_axis",
    "up_axis",
    "lightgroup",
)
_SIGNATURE_KINDS = {"SCENE", "OBJECT", "COLLECTION", "ACTION", "CAMERA", "LIGHT"}
_GEOMETRY_KINDS = {"MESH", "CURVE", "CURVES", "POINTCLOUD", "VOLUME", "META", "LATTICE", "GREASEPENCIL", "GREASEPENCIL_V3"}
_FRUSTUM_TYPES = {"MESH", "CURVE", "SURFACE", "META", "FONT", "CURVES", "POINTCLOUD", "VOLUME", "GPENCIL", "GREASEPENCIL"}
_FRUSTUM_MARGIN = 0.03
# Affected-shot sampling steps Duvan's live scene with frame_set, so it is capped:
# one frame every _SAMPLE_SPACING_FRAMES (at most _MAX_SAMPLES_PER_SHOT per shot),
# at most _MAX_TOTAL_SAMPLES in all, and _SAMPLE_TIME_BUDGET_SECONDS of stepping.
_SAMPLE_SPACING_FRAMES = 12
_MAX_SAMPLES_PER_SHOT = 12
_MAX_TOTAL_SAMPLES = 60
_SAMPLE_TIME_BUDGET_SECONDS = 10.0
# View layer properties that only track UI selection.
_VIEW_LAYER_UI_PROPS = frozenset({"active_aov_index", "active_lightgroup_index"})
# Datablock types whose custom properties are compared (objects, scenes, cameras,
# lights and pose bones are part of their own signatures).
_IDPROP_COLLECTIONS = (
    "materials",
    "worlds",
    "meshes",
    "curves",
    "node_groups",
    "textures",
    "images",
    "armatures",
)


class _ObjectInfo(NamedTuple):
    name: str
    type: str
    scenes: tuple[str, ...]  # scenes the object is in
    static: bool  # nothing moves it over time
    renders: bool  # geometry or a collection instancer


def _freeze(val: Any) -> Any:
    """Hashable, address-free form of an RNA value."""
    if val is None or isinstance(val, (bool, int, str)):
        return val
    if isinstance(val, float):
        return round(val, 5)
    id_type = getattr(bpy.types, "ID", None)
    if id_type is not None and isinstance(val, id_type):
        return ("ID", getattr(val, "name_full", getattr(val, "name", "")))
    if isinstance(val, (set, frozenset)):
        return tuple(sorted(str(v) for v in val))
    if isinstance(val, dict):
        return tuple(sorted((str(k), _freeze(v)) for k, v in val.items()))
    try:
        return tuple(_freeze(v) for v in val)
    except TypeError:
        return str(type(val).__name__)


def _rna_signature(struct: Any, skip: set[str] | frozenset[str] = frozenset()) -> tuple[Any, ...]:
    """Scalar properties and ID pointers of an RNA struct (nested structs are not followed)."""
    rna = getattr(struct, "bl_rna", None)
    if rna is None:
        return ()
    # Reading bl_rna.properties is the slow part on big scenes, so list each
    # struct type's readable properties once.
    cache_key = (getattr(rna, "identifier", None) or id(rna), frozenset(skip))
    fields = _RNA_FIELDS_CACHE.get(cache_key)
    if fields is None:
        fields = []
        for prop in getattr(rna, "properties", None) or []:
            pid = getattr(prop, "identifier", "")
            ptype = getattr(prop, "type", "")
            if pid and pid not in skip and pid not in _SKIP_PROPS and (ptype in _SCALAR_PROP_TYPES or ptype == "POINTER"):
                fields.append((pid, ptype == "POINTER"))
        _RNA_FIELDS_CACHE[cache_key] = fields
    id_type = getattr(bpy.types, "ID", None)
    out: list[tuple[str, Any]] = []
    for pid, is_pointer in fields:
        try:
            val = getattr(struct, pid)
        except Exception:
            continue
        if is_pointer and not (id_type is not None and isinstance(val, id_type)):
            continue
        out.append((pid, _freeze(val)))
    return tuple(out)


_RNA_FIELDS_CACHE: dict[Any, list[tuple[str, bool]]] = {}


def _idprops_signature(struct: Any) -> tuple[Any, ...]:
    """Custom properties, e.g. Geometry Nodes modifier inputs."""
    keys = getattr(struct, "keys", None)
    if not callable(keys):
        return ()
    out: list[Any] = []
    try:
        for key in keys():
            try:
                value = struct[key]
                to_dict = getattr(value, "to_dict", None)
                out.append((key, _freeze(to_dict() if callable(to_dict) else value)))
            except Exception:
                continue
    except Exception:
        return ()
    return tuple(out)


def _resolve_path(root: Any, path: str) -> Any:
    cur = root
    for part in path.split("."):
        cur = getattr(cur, part, None)
        if cur is None:
            return None
    return cur


def _id_type(id_obj: Any) -> str | None:
    kind = getattr(id_obj, "id_type", None)
    return kind if isinstance(kind, str) else None


def _id_key(id_obj: Any) -> Any:
    uid = getattr(id_obj, "session_uid", None)
    return uid if isinstance(uid, int) else getattr(id_obj, "name_full", getattr(id_obj, "name", ""))


def _pose_signature(obj: Any) -> tuple[Any, ...]:
    """Pose bone transforms, bone constraints and bone custom properties of an armature."""
    pose = getattr(obj, "pose", None)
    if pose is None:
        return ()
    out: list[Any] = []
    for pb in getattr(pose, "bones", None) or []:
        out.append(
            (
                getattr(pb, "name", ""),
                getattr(pb, "rotation_mode", None),
                _freeze(getattr(pb, "location", None)),
                _freeze(getattr(pb, "rotation_quaternion", None)),
                _freeze(getattr(pb, "rotation_euler", None)),
                _freeze(getattr(pb, "rotation_axis_angle", None)),
                _freeze(getattr(pb, "scale", None)),
                tuple(_rna_signature(c) for c in getattr(pb, "constraints", None) or []),
                _idprops_signature(pb),
            )
        )
    return tuple(out)


def _object_signature(obj: Any) -> int:
    anim = getattr(obj, "animation_data", None)
    action = getattr(anim, "action", None) if anim is not None else None
    slot = getattr(anim, "action_slot", None) if anim is not None else None
    data = getattr(obj, "data", None)
    parent = getattr(obj, "parent", None)
    inst = getattr(obj, "instance_collection", None)
    parts = (
        getattr(obj, "type", ""),
        getattr(data, "name_full", None) if data is not None else None,
        getattr(parent, "name_full", None) if parent is not None else None,
        getattr(obj, "parent_type", None),
        getattr(obj, "parent_bone", None),
        _freeze(getattr(obj, "matrix_parent_inverse", None)),
        tuple(_freeze(getattr(obj, field, None)) for field in _OBJECT_FIELDS),
        tuple(
            (getattr(s, "link", None), _freeze(getattr(s, "material", None)))
            for s in getattr(obj, "material_slots", None) or []
        ),
        tuple((_rna_signature(m), _idprops_signature(m)) for m in getattr(obj, "modifiers", None) or []),
        tuple(_rna_signature(c) for c in getattr(obj, "constraints", None) or []),
        getattr(action, "name_full", None) if action is not None else None,
        getattr(slot, "handle", None) if slot is not None else None,
        getattr(inst, "name_full", None) if inst is not None else None,
        # Joining or leaving a collection changes what a shot shows.
        tuple(sorted(getattr(c, "name_full", getattr(c, "name", "")) for c in getattr(obj, "users_collection", None) or [])),
        _pose_signature(obj),
        _idprops_signature(obj),
    )
    return hash(parts)


def _action_signature(action: Any) -> int:
    parts: list[Any] = []
    for fc in _action_fcurves(action):
        keys = tuple(
            (
                _freeze(getattr(kp, "co", None)),
                _freeze(getattr(kp, "handle_left", None)),
                _freeze(getattr(kp, "handle_right", None)),
                getattr(kp, "interpolation", None),
                getattr(kp, "easing", None),
            )
            for kp in getattr(fc, "keyframe_points", None) or []
        )
        mods = tuple(_rna_signature(m) for m in getattr(fc, "modifiers", None) or [])
        parts.append(
            (
                getattr(fc, "data_path", ""),
                int(getattr(fc, "array_index", 0)),
                bool(getattr(fc, "mute", False)),
                keys,
                mods,
            )
        )
    return hash(tuple(parts))


def _scene_signature(scene: Any) -> int:
    parts: list[Any] = [_rna_signature(scene, skip=_FRAME_PROPS), _idprops_signature(scene)]
    for path in _SCENE_STRUCT_PATHS:
        struct = _resolve_path(scene, path)
        if struct is not None:
            parts.append((path, _rna_signature(struct)))
    parts.append(
        tuple(
            (getattr(m, "name", ""), int(getattr(m, "frame", 0)), _freeze(getattr(m, "camera", None)))
            for m in getattr(scene, "timeline_markers", None) or []
        )
    )
    # View layers: passes, samples, overrides, `use` (a disabled layer doesn't render).
    for view_layer in getattr(scene, "view_layers", None) or []:
        cycles = getattr(view_layer, "cycles", None)
        parts.append(
            (
                getattr(view_layer, "name", ""),
                _rna_signature(view_layer, skip=_VIEW_LAYER_UI_PROPS),
                _rna_signature(cycles) if cycles is not None else (),
                _idprops_signature(view_layer),
            )
        )
    return hash(tuple(parts))


def _world_corners(obj: Any, depsgraph: Any) -> list[Any] | None:
    """World-space bounding box corners of the evaluated object."""
    try:
        evaluated = obj.evaluated_get(depsgraph) if depsgraph is not None else obj
        matrix = evaluated.matrix_world
        return [matrix @ mathutils.Vector(corner) for corner in evaluated.bound_box]
    except Exception:
        return None


def _is_static(obj: Any) -> bool:
    """True when nothing moves the object over time (so one pose fits every frame)."""
    anim = getattr(obj, "animation_data", None)
    if anim is not None and (getattr(anim, "action", None) is not None or len(getattr(anim, "drivers", None) or []) > 0):
        return False
    return getattr(obj, "parent", None) is None and not list(getattr(obj, "constraints", None) or [])


def _renders(obj: Any) -> bool:
    """True for objects a camera can see (geometry or a collection instancer)."""
    return getattr(obj, "type", "") in _FRUSTUM_TYPES or getattr(obj, "instance_collection", None) is not None


def _capture_state(with_bounds: bool = True) -> dict[str, Any]:
    data = bpy.data
    state: dict[str, Any] = {
        "objects": {},
        "objectInfo": {},
        "actions": {},
        "cameras": {},
        "lights": {},
        "scenes": {},
        "collections": {},
        "idprops": {},
        "bounds": {},
    }
    scene_names: dict[Any, list[str]] = {}
    for scene in getattr(data, "scenes", None) or []:
        for obj in getattr(scene, "objects", None) or []:
            scene_names.setdefault(_id_key(obj), []).append(scene.name)
    for obj in getattr(data, "objects", None) or []:
        key = _id_key(obj)
        scenes_in = tuple(sorted(scene_names.get(key, ())))
        state["objects"][key] = hash((_object_signature(obj), scenes_in))
        state["objectInfo"][key] = _ObjectInfo(
            obj.name, getattr(obj, "type", ""), scenes_in, _is_static(obj), _renders(obj)
        )
    for action in getattr(data, "actions", None) or []:
        state["actions"][_id_key(action)] = (action.name, _action_signature(action))
    for cam in getattr(data, "cameras", None) or []:
        dof = getattr(cam, "dof", None)
        state["cameras"][_id_key(cam)] = hash(
            (_rna_signature(cam), _rna_signature(dof) if dof is not None else (), _idprops_signature(cam))
        )
    for light in getattr(data, "lights", None) or []:
        state["lights"][_id_key(light)] = hash((_rna_signature(light), _idprops_signature(light)))
    for scene in getattr(data, "scenes", None) or []:
        state["scenes"][_id_key(scene)] = (scene.name, _scene_signature(scene))
    excluded: dict[str, list[Any]] = {}
    for scene in getattr(data, "scenes", None) or []:
        for view_layer in getattr(scene, "view_layers", None) or []:
            stack = [getattr(view_layer, "layer_collection", None)]
            while stack:
                layer = stack.pop()
                if layer is None:
                    continue
                excluded.setdefault(layer.name, []).append(
                    (bool(getattr(layer, "exclude", False)), bool(getattr(layer, "holdout", False)), bool(getattr(layer, "indirect_only", False)))
                )
                stack.extend(getattr(layer, "children", None) or [])
    for coll in getattr(data, "collections", None) or []:
        visibility = (bool(getattr(coll, "hide_render", False)), tuple(excluded.get(coll.name, ())))
        members = (
            tuple(sorted(o.name for o in getattr(coll, "objects", None) or [])),
            tuple(sorted(c.name for c in getattr(coll, "children", None) or [])),
            _idprops_signature(coll),
        )
        state["collections"][_id_key(coll)] = (coll.name, visibility, members)
    # Custom properties on other datablocks (shaders and drivers can read them).
    # Setting one from Python sends no depsgraph update, so it needs its own check.
    for coll_name in _IDPROP_COLLECTIONS:
        for id_obj in getattr(data, coll_name, None) or []:
            props = _idprops_signature(id_obj)
            if props:
                state["idprops"][(coll_name, _id_key(id_obj))] = props

    if not with_bounds:
        return state

    # Pre-edit bounds of objects that never move, so a shot an object is moved out
    # of (or deleted from) still counts as changed.
    scene = getattr(bpy.context, "scene", None)
    depsgraph = None
    getter = getattr(bpy.context, "evaluated_depsgraph_get", None)
    if callable(getter):
        try:
            depsgraph = getter()
        except Exception:
            depsgraph = None
    for obj in getattr(scene, "objects", None) or []:
        if getattr(obj, "type", "") in _FRUSTUM_TYPES and _is_static(obj):
            corners = _world_corners(obj, depsgraph)
            if corners:
                state["bounds"][_id_key(obj)] = corners
    return state


def _changed_keys(before: dict[Any, Any], after: dict[Any, Any]) -> set[Any]:
    return {k for k in set(before) | set(after) if before.get(k) != after.get(k)}


def _ids_by_key(collection: Any) -> dict[Any, Any]:
    return {_id_key(item): item for item in collection or []}


def _owners_of(ids: set[Any]) -> tuple[set[Any], set[Any], set[Any]]:
    """Objects, worlds and scenes that use any of `ids`, following users up a few levels."""
    objects: set[Any] = set()
    worlds: set[Any] = set()
    scenes: set[Any] = set()
    user_map = getattr(bpy.data, "user_map", None)
    frontier = {i for i in ids if _id_type(i) not in {"WORLD", "SCENE"}}
    seen = set(ids)
    for _depth in range(5):
        if not frontier or not callable(user_map):
            break
        try:
            umap = user_map(subset=frontier)
        except Exception:
            break
        nxt: set[Any] = set()
        for users in umap.values():
            for user in users:
                if user in seen:
                    continue
                seen.add(user)
                kind = _id_type(user)
                if kind == "OBJECT":
                    objects.add(user)
                elif kind == "WORLD":
                    worlds.add(user)
                elif kind == "SCENE":
                    scenes.add(user)
                else:
                    nxt.add(user)
        frontier = nxt
    return objects, worlds, scenes


def _kind_label(obj_type: str) -> str:
    return "Camera" if obj_type == "CAMERA" else "Light" if obj_type == "LIGHT" else "Object"


def _diff_changes(
    before: dict[str, Any],
    after: dict[str, Any],
    depsgraph_ids: list[tuple[Any, bool]],
    frame_changed: bool = False,
) -> dict[str, Any]:
    """Work out what an /exec really changed.

    Returns labels for `changedDatablocks`, the changed objects (for shot
    visibility), the objects whose placement over time may have changed
    (`moved`), removed objects' old bounds, scenes whose every shot is touched
    (`sceneWide`: an animated object was deleted or left), and shared changes
    (world, lights, scene settings) that may affect every shot.

    `frame_changed` says the code moved the playhead: Blender then re-tags
    scenes and animated objects, so depsgraph updates of kinds the signatures
    cover are noise. Without a frame change they are trusted as a fallback
    when the signatures see nothing, so a real edit always gets an undo step.
    """
    data = bpy.data
    objects_now = _ids_by_key(getattr(data, "objects", None))
    info_before: dict[Any, _ObjectInfo] = before["objectInfo"]
    labels: set[str] = set()
    shared: set[str] = set()
    changed_objects: set[Any] = set()
    moved: set[Any] = set()
    removed_bounds: list[tuple[str, list[Any]]] = []
    old_bounds: list[tuple[str, list[Any]]] = []
    scene_wide: dict[str, str] = {}
    data_ids: set[Any] = set()

    def add_object(obj: Any) -> None:
        changed_objects.add(obj)
        label = _format_datablock_label(obj)
        if label:
            labels.add(label)

    context_scene = getattr(bpy.context, "scene", None)
    context_name = context_scene.name if context_scene is not None else None

    def gone_from_scenes(key: Any, info: _ObjectInfo, scenes: tuple[str, ...], label: str) -> None:
        """An object left these scenes (deleted, or unlinked from their collections).

        Old bounds only exist for static objects in the active scene; anywhere
        else its old place is unknown, so every shot in that scene counts.
        """
        if not scenes:
            return
        if info.type == "LIGHT":
            shared.add(label)
            return
        if not info.renders:
            return
        for scene_name in scenes:
            if info.static and scene_name == context_name and key in before["bounds"]:
                continue
            reason = "was in this scene (animated)" if not info.static else "was in this scene"
            scene_wide.setdefault(scene_name, f"{label} {reason}")

    # Objects: transforms, visibility, materials, modifiers, constraints, parenting,
    # pose bones, custom properties, collection membership.
    for key in _changed_keys(before["objects"], after["objects"]):
        obj = objects_now.get(key)
        info = info_before.get(key)
        if obj is not None:
            add_object(obj)
            moved.add(obj)
            if key in before["bounds"]:
                old_bounds.append((obj.name, before["bounds"][key]))
            if info is not None:
                now_info = after["objectInfo"].get(key)
                left = tuple(s for s in info.scenes if now_info is None or s not in now_info.scenes)
                gone_from_scenes(key, info, left, _format_datablock_label(obj) or f'Object "{info.name}"')
            continue
        if info is None:
            continue
        label = f'{_kind_label(info.type)} "{info.name}" (deleted)'
        labels.add(label)
        if key in before["bounds"]:
            removed_bounds.append((info.name, before["bounds"][key]))
        gone_from_scenes(key, info, info.scenes, label)

    # Keyframes: actions are listed together with the objects/data they animate.
    actions_now = _ids_by_key(getattr(data, "actions", None))
    changed_actions: set[Any] = set()
    for key in _changed_keys(before["actions"], after["actions"]):
        action = actions_now.get(key)
        if action is None:
            labels.add(f'Action "{before["actions"][key][0]}" (deleted)')
            continue
        labels.add(f'Action "{action.name}"')
        data_ids.add(action)
        changed_actions.add(action)

    for coll_name, key_name in (("cameras", "cameras"), ("lights", "lights")):
        now = _ids_by_key(getattr(data, coll_name, None))
        for key in _changed_keys(before[key_name], after[key_name]):
            item = now.get(key)
            if item is not None:
                data_ids.add(item)

    scenes_now = _ids_by_key(getattr(data, "scenes", None))
    for key in _changed_keys(before["scenes"], after["scenes"]):
        scene = scenes_now.get(key)
        name = scene.name if scene is not None else before["scenes"].get(key, ("?",))[0]
        label = f'Scene "{name}"' if scene is not None else f'Scene "{name}" (deleted)'
        labels.add(label)
        shared.add(label)

    # Collections: visibility switches show or hide everything inside them.
    collections_now = _ids_by_key(getattr(data, "collections", None))
    for key in _changed_keys(before["collections"], after["collections"]):
        coll = collections_now.get(key)
        if coll is None:
            # Its objects leave the scene too; the object check above places them.
            labels.add(f'Collection "{before["collections"][key][0]}" (deleted)')
            continue
        labels.add(f'Collection "{coll.name}"')
        old_vis = before["collections"].get(key, (None, None))[1]
        if old_vis != after["collections"][key][1]:
            changed_objects.update(getattr(coll, "all_objects", None) or [])

    # Custom properties on materials, worlds, meshes, node groups, …
    for coll_name, key in _changed_keys(before["idprops"], after["idprops"]):
        item = _ids_by_key(getattr(data, coll_name, None)).get(key)
        if item is None:
            continue
        label = _format_datablock_label(item)
        if label:
            labels.add(label)
            if _id_type(item) == "WORLD":
                shared.add(label)
        data_ids.add(item)

    # Depsgraph: only for data the signatures above don't cover (meshes,
    # materials, node trees, worlds, images). Scene, object, collection,
    # action, camera and light updates are left to the signatures: Blender
    # re-tags those for frame changes and relation rebuilds (deleting one
    # object updates every other object).
    covered: list[Any] = []
    for id_obj, geometry in depsgraph_ids:
        try:
            kind = _id_type(id_obj)
            if getattr(id_obj, "is_embedded_data", False):
                continue
            if kind in _SIGNATURE_KINDS:
                covered.append(id_obj)
                continue
            if kind in _GEOMETRY_KINDS and not geometry:
                continue  # e.g. a mesh re-tagged because its material changed
            label = _format_datablock_label(id_obj)
            if label:
                labels.add(label)
                if kind == "WORLD":
                    shared.add(label)
            data_ids.add(id_obj)
        except ReferenceError:
            continue

    signatures_saw_nothing = not (labels or changed_objects or removed_bounds or scene_wide)
    if signatures_saw_nothing and covered and not frame_changed:
        # Something the signatures don't read changed (an unlisted property);
        # report it rather than drop the undo step.
        for id_obj in covered:
            try:
                kind = _id_type(id_obj)
                if kind == "SCENE":
                    label = f'Scene "{id_obj.name}"'
                    labels.add(label)
                    shared.add(label)
                    continue
                label = _format_datablock_label(id_obj)
                if label:
                    labels.add(label)
                if kind == "OBJECT":
                    changed_objects.add(id_obj)
                else:
                    data_ids.add(id_obj)
            except ReferenceError:
                continue

    owner_objects, worlds, scenes = _owners_of(data_ids)
    action_owners, _w, _s = _owners_of(changed_actions)
    moved |= action_owners  # retimed keys: where it used to be is unknown
    old_bound_names = {name for name, _corners in old_bounds}
    for obj in owner_objects:
        changed_objects.add(obj)
        # e.g. a mesh edit that shrinks it out of a shot: also test where it was.
        key = _id_key(obj)
        if key in before["bounds"] and obj.name not in old_bound_names:
            old_bounds.append((obj.name, before["bounds"][key]))
        # Keyframe or lens edits read better as the camera/light that changed.
        if getattr(obj, "type", "") in {"CAMERA", "LIGHT"}:
            label = _format_datablock_label(obj)
            if label:
                labels.add(label)
    for world in worlds:
        label = _format_datablock_label(world)
        if label:
            labels.add(label)
            shared.add(label)
    for scene in scenes:
        label = f'Scene "{scene.name}"'
        labels.add(label)
        shared.add(label)

    return {
        "labels": labels,
        "shared": shared,
        "objects": changed_objects,
        "moved": moved,
        "removedBounds": removed_bounds,
        "oldBounds": old_bounds,
        "sceneWide": scene_wide,
        "objectInfoBefore": info_before,
        "any": bool(labels or changed_objects or removed_bounds or scene_wide),
    }


def _safe_capture_state(stderr_buf: io.StringIO, with_bounds: bool = True) -> dict[str, Any] | None:
    try:
        return _capture_state(with_bounds=with_bounds)
    except Exception as exc:
        stderr_buf.write(f"Shot Review could not read the scene state: {exc}\n")
        return None


def _depsgraph_only_change(depsgraph_ids: list[tuple[Any, bool]]) -> dict[str, Any]:
    """Fallback when signatures can't be read: report every depsgraph update as an edit."""
    labels: set[str] = set()
    objects: set[Any] = set()
    for id_obj, _content in depsgraph_ids:
        try:
            label = _format_datablock_label(id_obj)
            if label:
                labels.add(label)
            if _id_type(id_obj) == "OBJECT":
                objects.add(id_obj)
        except ReferenceError:
            continue
    shared = {l for l in labels if l.split(" ", 1)[0] in {"World", "Scene", "Light"}}
    return {
        "labels": labels,
        "shared": shared,
        "objects": objects,
        "moved": set(objects),
        "removedBounds": [],
        "oldBounds": [],
        "sceneWide": {},
        "objectInfoBefore": {},
        "any": bool(labels or objects),
    }


def _expand_dependents(objects: set[Any]) -> set[Any]:
    """Add children and objects whose constraints follow a changed object (e.g. a camera tracking a target)."""
    result = set(objects)
    for obj in list(objects):
        for child in getattr(obj, "children_recursive", None) or []:
            result.add(child)
    for _pass in range(2):
        added = False
        for obj in getattr(bpy.data, "objects", None) or []:
            if obj in result:
                continue
            for con in getattr(obj, "constraints", None) or []:
                if getattr(con, "target", None) in result:
                    result.add(obj)
                    result.update(getattr(obj, "children_recursive", None) or [])
                    added = True
                    break
        if not added:
            break
    return result


def _sample_frames(start: int, end: int, count: int) -> list[int]:
    """`count` frames spread evenly over start..end (the middle frame when count is 1)."""
    if end <= start:
        return [start]
    count = max(1, min(count, end - start + 1))
    if count == 1:
        return [int(round((start + end) / 2))]
    return sorted({int(round(start + (end - start) * i / (count - 1))) for i in range(count)})


def _plan_samples(shots: list[dict[str, Any]]) -> dict[str, list[int]] | None:
    """Frames to check per shot: one every _SAMPLE_SPACING_FRAMES, capped per shot and in total.

    Returns None when even one frame per shot would go over the total cap.
    """
    if len(shots) > _MAX_TOTAL_SAMPLES:
        return None
    desired: dict[str, int] = {}
    for shot in shots:
        start, end = int(shot["frameStart"]), int(shot["frameEnd"])
        length = max(1, end - start + 1)
        wanted = math.ceil((length - 1) / _SAMPLE_SPACING_FRAMES) + 1
        desired[shot["id"]] = max(1, min(length, _MAX_SAMPLES_PER_SHOT, wanted))
    total = sum(desired.values())
    if total > _MAX_TOTAL_SAMPLES:
        # Everyone keeps one frame; the rest of the budget is shared out by length.
        spare = _MAX_TOTAL_SAMPLES - len(shots)
        extra_wanted = total - len(shots)
        desired = {
            sid: 1 + (math.floor((n - 1) * spare / extra_wanted) if extra_wanted else 0)
            for sid, n in desired.items()
        }
    return {
        shot["id"]: _sample_frames(int(shot["frameStart"]), int(shot["frameEnd"]), desired[shot["id"]])
        for shot in shots
    }


def _node_tree_has_simulation(tree: Any, seen: set[Any] | None = None) -> bool:
    if tree is None:
        return False
    seen = seen if seen is not None else set()
    if tree in seen:
        return False
    seen.add(tree)
    for node in getattr(tree, "nodes", None) or []:
        if getattr(node, "bl_idname", "") == "GeometryNodeSimulationInput":
            return True
        if _node_tree_has_simulation(getattr(node, "node_tree", None), seen):
            return True
    return False


def _cache_is_baked(cache: Any) -> bool:
    return cache is not None and bool(getattr(cache, "is_baked", False))


def _has_unbaked_simulation(scene: Any) -> bool:
    """True when stepping frames would run (and reset) a simulation: rigid bodies,
    cloth, soft bodies, fluids, dynamic paint, particles or a Geometry Nodes simulation."""
    rbw = getattr(scene, "rigidbody_world", None)
    if rbw is not None and getattr(rbw, "enabled", True) and not _cache_is_baked(getattr(rbw, "point_cache", None)):
        return True
    for obj in getattr(scene, "objects", None) or []:
        for mod in getattr(obj, "modifiers", None) or []:
            kind = getattr(mod, "type", "")
            if kind in {"CLOTH", "SOFT_BODY"}:
                if not _cache_is_baked(getattr(mod, "point_cache", None)):
                    return True
            elif kind == "PARTICLE_SYSTEM":
                psys = getattr(mod, "particle_system", None)
                settings = getattr(psys, "settings", None)
                simulates = getattr(settings, "type", "EMITTER") != "HAIR" or bool(getattr(psys, "use_hair_dynamics", False))
                if simulates and not _cache_is_baked(getattr(psys, "point_cache", None)):
                    return True
            elif kind == "FLUID":
                if getattr(mod, "fluid_type", "") == "DOMAIN":
                    domain = getattr(mod, "domain_settings", None)
                    if not any(
                        getattr(domain, flag, False)
                        for flag in ("has_cache_baked_data", "has_cache_baked_any", "cache_resumable")
                    ):
                        return True
            elif kind == "DYNAMIC_PAINT":
                if getattr(mod, "ui_type", "") == "CANVAS" or getattr(mod, "canvas_settings", None) is not None:
                    return True
            elif kind == "NODES":
                # Baked sim zones still run their node tree on frame change, so count them all.
                if _node_tree_has_simulation(getattr(mod, "node_group", None)):
                    return True
    return False


def _corners_in_view(scene: Any, cam: Any, corners: list[Any]) -> bool:
    try:
        from bpy_extras.object_utils import world_to_camera_view
    except Exception:
        return True
    clip_end = float(getattr(getattr(cam, "data", None), "clip_end", 1.0e9))
    xs: list[float] = []
    ys: list[float] = []
    behind = 0
    for corner in corners:
        co = world_to_camera_view(scene, cam, corner)
        if co.z <= 0.0:
            behind += 1
            continue
        if co.z > clip_end:
            continue
        xs.append(co.x)
        ys.append(co.y)
    if not xs:
        return False
    if behind:
        return True  # straddles the camera plane: count it rather than guess
    m = _FRUSTUM_MARGIN
    return max(xs) >= -m and min(xs) <= 1.0 + m and max(ys) >= -m and min(ys) <= 1.0 + m


def _object_scene_names(obj: Any) -> set[str]:
    users = getattr(obj, "users_scene", None)
    if users is not None:
        return {s.name for s in users}
    return {s.name for s in getattr(bpy.data, "scenes", None) or [] if obj in set(getattr(s, "objects", None) or [])}


def _affected_shots(shots: list[dict[str, Any]], change: dict[str, Any]) -> tuple[list[dict[str, str]], set[str]]:
    """Shots that see a changed camera or object, plus changes that can't be placed in a shot."""
    affected: dict[str, str] = {}
    extra_shared: set[str] = set()
    context_scene = getattr(bpy.context, "scene", None)
    scenes = getattr(bpy.data, "scenes", None)
    objects = getattr(bpy.data, "objects", None)

    def result() -> tuple[list[dict[str, str]], set[str]]:
        return [{"id": k, "reason": v} for k, v in affected.items()], extra_shared

    changed = _expand_dependents(change["objects"])
    camera_names = {o.name for o in changed if getattr(o, "type", "") == "CAMERA"}
    for shot in shots:
        if shot.get("camera") in camera_names:
            affected[shot["id"]] = f'Camera "{shot["camera"]}" changed'

    # An animated object that moved, was deleted or left: its old path over
    # time isn't known, so every shot in its scenes counts.
    info_before = change.get("objectInfoBefore") or {}
    scene_wide: dict[str, str] = dict(change.get("sceneWide") or {})
    for obj in _expand_dependents(change.get("moved") or set()):
        if not _renders(obj):
            continue
        was = info_before.get(_id_key(obj))
        if _is_static(obj) and (was is None or was.static):
            continue
        label = _format_datablock_label(obj) or f'Object "{obj.name}"'
        for scene_name in _object_scene_names(obj) | set(was.scenes if was is not None else ()):
            scene_wide.setdefault(scene_name, f"{label} moves over time (animated)")
    for shot in shots:
        reason = scene_wide.get(shot.get("scene") or (context_scene.name if context_scene is not None else ""))
        if reason and shot["id"] not in affected:
            affected[shot["id"]] = reason

    candidates: list[Any] = []
    for obj in changed:
        obj_type = getattr(obj, "type", "")
        if obj_type == "LIGHT":
            label = _format_datablock_label(obj)
            if label:
                extra_shared.add(label)
        elif _renders(obj):
            candidates.append(obj)

    if not candidates and not change["removedBounds"] and not change.get("oldBounds"):
        return result()

    # Shots in other scenes: no cheap frame-accurate test, so count any changed object in that scene.
    in_context: list[dict[str, Any]] = []
    for shot in shots:
        if shot["id"] in affected:
            continue
        if context_scene is not None and shot.get("scene") in (None, context_scene.name):
            in_context.append(shot)
            continue
        other = scenes.get(shot.get("scene")) if scenes is not None and hasattr(scenes, "get") else None
        other_objects = set(getattr(other, "objects", None) or [])
        hit = next((o for o in candidates if o in other_objects), None)
        if hit is not None:
            affected[shot["id"]] = f'{_format_datablock_label(hit)} is in this scene'

    scene_objects = set(getattr(context_scene, "objects", None) or [])
    placed: set[Any] = set(scene_objects)
    for s in scenes or []:
        if s != context_scene:
            placed.update(getattr(s, "objects", None) or [])
    for obj in candidates:
        was = info_before.get(_id_key(obj))
        unplaced = obj not in placed and (was is None or not was.scenes)  # a departed one was placed above
        if unplaced or getattr(obj, "type", "") == "EMPTY":
            label = _format_datablock_label(obj)  # instanced, or not placed in a shot scene
            if label:
                extra_shared.add(label)
    frustum_objects = [o for o in candidates if o in scene_objects and getattr(o, "type", "") != "EMPTY"]
    old_bounds = list(change["removedBounds"]) + list(change.get("oldBounds", []))

    if context_scene is None or not in_context or (not frustum_objects and not old_bounds):
        return result()

    # Stepping frames would run (and reset) unbaked simulations: mark by scene instead.
    if _has_unbaked_simulation(context_scene):
        for shot in in_context:
            affected.setdefault(shot["id"], "Scene has unbaked simulations, so every shot is marked")
        return result()

    plan = _plan_samples(in_context)
    if plan is None:
        for shot in in_context:
            affected.setdefault(shot["id"], "Too many shots to check frame by frame, so every shot is marked")
        return result()

    samples: dict[int, list[dict[str, Any]]] = {}
    for shot in in_context:
        for frame in plan[shot["id"]]:
            samples.setdefault(frame, []).append(shot)

    orig_frame = int(context_scene.frame_current)
    getter = getattr(bpy.context, "evaluated_depsgraph_get", None)
    started = time.monotonic()
    try:
        for frame in sorted(samples):
            pending = [s for s in samples[frame] if s["id"] not in affected]
            if not pending:
                continue
            if time.monotonic() - started > _SAMPLE_TIME_BUDGET_SECONDS:
                # Out of time: shots with frames left to check count as changed.
                for later in sorted(samples):
                    if later < frame:
                        continue
                    for shot in samples[later]:
                        affected.setdefault(shot["id"], "Not checked in time, so it is marked")
                break
            context_scene.frame_set(frame)
            depsgraph = getter() if callable(getter) else None
            current = [(o, _world_corners(o, depsgraph)) for o in frustum_objects]
            for shot in pending:
                cam = objects.get(shot.get("camera") or "") if objects is not None else None
                if cam is None or getattr(cam, "type", "") != "CAMERA":
                    continue
                cam_eval = cam.evaluated_get(depsgraph) if depsgraph is not None else cam
                for obj, corners in current:
                    if corners and _corners_in_view(context_scene, cam_eval, corners):
                        affected[shot["id"]] = f"{_format_datablock_label(obj)} is in shot"
                        break
                else:
                    for name, corners in old_bounds:
                        if _corners_in_view(context_scene, cam_eval, corners):
                            affected[shot["id"]] = f'Object "{name}" was in shot'
                            break
    finally:
        if int(context_scene.frame_current) != orig_frame:
            context_scene.frame_set(orig_frame)

    return result()


# ---------------------------------------------------------------------------
# Shot Detection (one shared copy in shot_detection.py, also used by Tools/detect_shots.py)
# ---------------------------------------------------------------------------


def detect_live_shots() -> dict[str, Any]:
    return shot_detection.detect_film_shots()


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

    info["animation"] = _animation_summary(obj)

    # Type-specific datablock info
    data = getattr(obj, "data", None)
    if data is not None and getattr(data, "animation_data", None) is not None:
        info["dataAnimation"] = _animation_summary(data)  # e.g. animated lens or light energy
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


def _exec_error_body(error: str) -> dict[str, Any]:
    return {
        "ok": False,
        "stdout": "",
        "stderr": "",
        "result": None,
        "changedDatablocks": [],
        "error": error,
    }


def _run_claude_code(code: str, label: str, stdout_buf: io.StringIO, stderr_buf: io.StringIO) -> tuple[bool, str | None, Any]:
    """Run Claude's code with the session guard on. Never raises, not even for sys.exit()."""
    ns: dict[str, Any] = {
        "bpy": bpy,
        "mathutils": mathutils,
        "C": bpy.context,
        "D": bpy.data,
        "result": None,
    }
    try:
        with _guard_session_ops(), contextlib.redirect_stdout(stdout_buf), contextlib.redirect_stderr(stderr_buf):
            compiled = compile(code, f"<shot_review:{label}>", "exec")
            exec(compiled, ns, ns)
        return True, None, ns.get("result")
    except SystemExit as exc:
        # sys.exit()/exit()/quit() would close Blender or stop the bridge: refuse it, keep going.
        stderr_buf.write(traceback.format_exc())
        return False, f"The code called sys.exit({exc.code!r}); Shot Review stopped it so Blender stays open.", None
    except KeyboardInterrupt:
        stderr_buf.write(traceback.format_exc())
        return False, "The code was interrupted (KeyboardInterrupt).", None
    except BaseException as exc:  # noqa: BLE001 - Claude's code must never take the bridge down
        stderr_buf.write(traceback.format_exc())
        return False, str(exc) or type(exc).__name__, None


def _handle_exec(payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    code = payload.get("code")
    if not isinstance(code, str) or not code.strip():
        return 400, _exec_error_body("Missing or empty 'code' field.")

    forbidden = _find_forbidden_call(code)
    if forbidden is not None:
        return 400, _exec_error_body(f"Refused unsafe Blender call '{forbidden}' to protect the open session.")

    raw_label = payload.get("label")
    label = raw_label.strip() if isinstance(raw_label, str) and raw_label.strip() else "Edit"

    depsgraph_ids: list[tuple[Any, bool]] = []
    frame_changes = [0]

    def _on_depsgraph_update(scene: Any, depsgraph: Any = None) -> None:
        if depsgraph is None:
            return
        for upd in getattr(depsgraph, "updates", None) or []:
            id_obj = getattr(upd, "id", None)
            if id_obj is None:
                continue
            geometry = bool(getattr(upd, "is_updated_geometry", False))
            depsgraph_ids.append((getattr(id_obj, "original", id_obj), geometry))

    def _on_frame_change(*_args: Any) -> None:
        frame_changes[0] += 1

    stdout_buf = io.StringIO()
    stderr_buf = io.StringIO()
    ok = False
    error_msg: str | None = None
    exec_result: Any = None
    change: dict[str, Any] = _depsgraph_only_change([])
    affected: list[dict[str, str]] = []
    shared: set[str] = set()

    with _STATE.lock:
        _STATE.active_label = label
    _set_view3d_header_text(f"Claude is editing: {label}…")

    handlers = getattr(bpy.app, "handlers", None)
    attached: list[tuple[Any, Any]] = []
    try:
        scene = getattr(bpy.context, "scene", None)
        frame_before = int(scene.frame_current) if scene is not None else None
        before = _safe_capture_state(stderr_buf)

        for handler_list_name, fn in (
            ("depsgraph_update_post", _on_depsgraph_update),
            ("frame_change_pre", _on_frame_change),
        ):
            handler_list = getattr(handlers, handler_list_name, None)
            if handler_list is not None and hasattr(handler_list, "append"):
                handler_list.append(fn)
                attached.append((handler_list, fn))

        try:
            ok, error_msg, exec_result = _run_claude_code(code, label, stdout_buf, stderr_buf)
        finally:
            # Flush pending updates into the listener before anything else evaluates them.
            view_layer = getattr(bpy.context, "view_layer", None)
            if view_layer is not None and callable(getattr(view_layer, "update", None)):
                try:
                    view_layer.update()
                except Exception:
                    pass
            for handler_list, fn in attached:
                try:
                    handler_list.remove(fn)
                except ValueError:
                    pass
            attached.clear()
            # Put Duvan's playhead back if the code moved it (e.g. sampling frames).
            if scene is not None and frame_before is not None:
                try:
                    if int(scene.frame_current) != frame_before:
                        frame_changes[0] += 1  # also covers `frame_current = n` (no handler call)
                        scene.frame_set(frame_before)
                except Exception:
                    pass

        # From here on the edit is applied: nothing below may turn it into an
        # error (Claude would retry and apply it twice), so every step reports
        # problems in stderr and carries on.
        try:
            after = _safe_capture_state(stderr_buf, with_bounds=False) if before is not None else None
            diffed: dict[str, Any] | None = None
            if before is not None and after is not None:
                try:
                    diffed = _diff_changes(before, after, depsgraph_ids, frame_changed=frame_changes[0] > 0)
                except Exception as exc:
                    stderr_buf.write(f"Shot Review change check failed: {exc}\n")
            change = diffed if diffed is not None else _depsgraph_only_change(depsgraph_ids)
        except Exception as exc:
            stderr_buf.write(f"Shot Review change check failed: {exc}\n")
            change = _depsgraph_only_change(depsgraph_ids)

        if change["any"]:
            _push_undo(f"Claude: {label}")  # one undo step, and only when something changed

        shared = set(change["shared"])
        if change["any"]:
            try:
                shots = payload.get("shots")
                if not isinstance(shots, list):
                    shots = [dict(s, id=s["name"]) for s in detect_live_shots().get("shots", [])]
                shots = [s for s in shots if isinstance(s, dict) and s.get("id")]
                affected, extra_shared = _affected_shots(shots, change)
                shared |= extra_shared
            except Exception as exc:
                stderr_buf.write(f"Shot Review could not work out which shots changed: {exc}\n")
    except BaseException as exc:  # noqa: BLE001 - the bridge itself failed; still answer
        stderr_buf.write(f"Shot Review bridge error after running the code: {exc}\n{traceback.format_exc()}")
    finally:
        for handler_list, fn in attached:
            try:
                handler_list.remove(fn)
            except ValueError:
                pass
        _set_view3d_header_text(None)
        with _STATE.lock:
            _STATE.active_label = None
            _STATE.last_command_label = label
            _STATE.last_command_time = _utc_iso8601_now()
            _STATE.last_command_ok = ok
        try:
            _write_bridge_registration(force=False)
        except Exception:
            pass

    return 200, {
        "ok": ok,
        "stdout": stdout_buf.getvalue(),
        "stderr": stderr_buf.getvalue(),
        "result": _format_exec_result(exec_result),
        "changedDatablocks": sorted(change["labels"]),
        "sharedDatablocksChanged": sorted(shared),
        "affectedShots": affected,
        "undoStep": bool(change["any"]),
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

    # An optional `scene` makes the look from that scene: the window's scene is switched for the look
    # and always put back, whatever happens inside the look.
    target_scene_name = payload.get("scene")
    if not (isinstance(target_scene_name, str) and target_scene_name.strip()):
        return _look_in_scene(payload, target, scene, None)
    wanted_scene = bpy.data.scenes.get(target_scene_name.strip())
    if wanted_scene is None:
        return 404, {
            "ok": False,
            "path": target,
            "source": "bridge",
            "error": f"Scene '{target_scene_name.strip()}' not found.",
        }
    if wanted_scene is scene:
        return _look_in_scene(payload, target, scene, None)
    window = _find_override_kwargs(prefer_view3d=True).get("window")
    if window is None:
        return 500, {
            "ok": False,
            "path": target,
            "source": "bridge",
            "error": "No Blender window to switch the scene in.",
        }
    orig_window_scene = window.scene
    window.scene = wanted_scene
    try:
        return _look_in_scene(payload, target, wanted_scene, window)
    except Exception as exc:
        return 500, {"ok": False, "path": target, "source": "bridge", "error": f"Viewport look failed: {exc}"}
    finally:
        try:
            window.scene = orig_window_scene
        except Exception:
            pass


def _look_in_scene(
    payload: dict[str, Any], target: str, scene: Any, switched_window: Any
) -> tuple[int, dict[str, Any]]:
    render = scene.render
    img_settings = render.image_settings

    # Save original scene state so everything is restored in finally.
    orig_frame = int(scene.frame_current)
    orig_camera = getattr(scene, "camera", None)
    orig_filepath = render.filepath
    # Blender 5 splits formats by media type (IMAGE / MULTI_LAYER_IMAGE / VIDEO):
    # with a video output, file_format can't be PNG until media_type is IMAGE.
    orig_media_type = getattr(img_settings, "media_type", None)
    orig_file_format = img_settings.file_format
    orig_color_mode = getattr(img_settings, "color_mode", None)
    orig_color_depth = getattr(img_settings, "color_depth", None)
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
    if switched_window is not None:
        override_kwargs["scene"] = scene
    view3d_region3d = None
    orig_view_perspective = None
    # Viewport Render draws whatever overlays the 3D view shows (grid, other
    # cameras, light gizmos, selection outline), so hide them for a clean shot.
    view3d_space = None
    orig_show_overlays = None
    orig_show_gizmo = None
    # Camera-bound markers switch scene.camera on every frame change (and the
    # viewport render may switch again), so they're unbound while an explicitly
    # asked-for camera renders, then put back.
    unbound_markers: list[tuple[Any, Any]] = []

    try:
        Path(target).parent.mkdir(parents=True, exist_ok=True)

        cam_obj = None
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
            for marker in getattr(scene, "timeline_markers", None) or []:
                bound = getattr(marker, "camera", None)
                if bound is not None:
                    unbound_markers.append((marker, bound))
                    marker.camera = None

        if isinstance(target_frame, (int, float)):
            if callable(getattr(scene, "frame_set", None)):
                scene.frame_set(resolved_frame)
            else:
                scene.frame_current = resolved_frame

        # After frame_set, which would otherwise switch to the marker's camera.
        if cam_obj is not None:
            scene.camera = cam_obj
            resolved_camera_name = cam_obj.name
        else:
            current_cam = getattr(scene, "camera", None)
            resolved_camera_name = current_cam.name if current_cam is not None else resolved_camera_name

        aspect = orig_res_y / max(1, orig_res_x)
        height = max(1, int(round(width * aspect)))

        render.resolution_x = width
        render.resolution_y = height
        render.resolution_percentage = 100
        if orig_media_type is not None and orig_media_type != "IMAGE":
            img_settings.media_type = "IMAGE"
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
            overlay = getattr(active_space, "overlay", None) if active_space is not None else None
            if overlay is not None and hasattr(overlay, "show_overlays"):
                view3d_space = active_space
                orig_show_overlays = overlay.show_overlays
                overlay.show_overlays = False
            if active_space is not None and hasattr(active_space, "show_gizmo"):
                view3d_space = active_space
                orig_show_gizmo = active_space.show_gizmo
                active_space.show_gizmo = False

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
            if view3d_space is not None and orig_show_overlays is not None:
                view3d_space.overlay.show_overlays = orig_show_overlays
            if view3d_space is not None and orig_show_gizmo is not None:
                view3d_space.show_gizmo = orig_show_gizmo
        except Exception:
            pass
        for marker, bound in unbound_markers:
            try:
                marker.camera = bound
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
            scene.camera = orig_camera  # after frame_set, for the same reason as above
        except Exception:
            pass
        for restore in (
            lambda: setattr(render, "resolution_x", orig_res_x),
            lambda: setattr(render, "resolution_y", orig_res_y),
            lambda: setattr(render, "resolution_percentage", orig_res_pct),
            # media_type first: it decides which file formats are allowed.
            lambda: orig_media_type is not None and setattr(img_settings, "media_type", orig_media_type),
            lambda: setattr(img_settings, "file_format", orig_file_format),
            lambda: orig_color_mode is not None and setattr(img_settings, "color_mode", orig_color_mode),
            lambda: orig_color_depth is not None and setattr(img_settings, "color_depth", orig_color_depth),
            lambda: hasattr(render, "use_file_extension") and setattr(render, "use_file_extension", orig_use_ext),
            lambda: setattr(render, "filepath", orig_filepath),
        ):
            try:
                restore()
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
        result = bpy.ops.wm.save_mainfile()
    except Exception as exc:
        return 500, {
            "ok": False,
            "filepath": filepath,
            "dirty": bool(getattr(bpy.data, "is_dirty", False)),
            "error": f"Save failed: {exc}",
        }
    if isinstance(result, (set, frozenset)) and "FINISHED" not in result:
        return 500, {
            "ok": False,
            "filepath": filepath,
            "dirty": bool(getattr(bpy.data, "is_dirty", False)),
            "error": f"Save did not finish ({', '.join(sorted(result)) or 'no result'}).",
        }

    # Blender clears its unsaved flag when it handles the save notifier on the
    # next pass of its event loop, so read the flag on the next tick.
    def _finish_save(_payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        _write_bridge_registration(force=True)
        return 200, {
            "ok": True,
            "filepath": _current_filepath(),
            "dirty": bool(getattr(bpy.data, "is_dirty", False)),
        }

    return _NextTick(_finish_save)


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
        # A job still waiting in the queue is cancelled, so it never runs after
        # the caller gave up (Claude retries, which would apply an edit twice).
        with _STATE.lock:
            started = bool(result_box.get("started"))
            if not started:
                result_box["cancelled"] = True
        if not started:
            return 504, {
                "ok": False,
                "error": (
                    f"Blender was busy for {int(timeout)}s and never started this request, "
                    "so it was cancelled and will not run. It is safe to retry."
                ),
            }
        if not done.is_set():
            return 504, {
                "ok": False,
                "error": (
                    f"Blender started this request but it has not finished after {int(timeout)}s. "
                    "It may still finish: check the scene before retrying."
                ),
            }
    return result_box.get("status", 500), result_box.get(
        "body", {"ok": False, "error": "Missing bridge handler result."}
    )


class _NextTick:
    """Handler result meaning: finish with `fn` on the next pump tick."""

    def __init__(self, fn: Callable[[dict[str, Any]], Any]) -> None:
        self.fn = fn


def _run_job(
    handler_fn: Callable[[dict[str, Any]], Any],
    payload: dict[str, Any],
    done: threading.Event,
    result_box: dict[str, Any],
    next_tick: list[Any],
) -> None:
    with _STATE.lock:
        if result_box.get("cancelled"):
            done.set()  # the caller already got a 504 and moved on
            return
        result_box["started"] = True
    try:
        outcome = handler_fn(payload)
        if isinstance(outcome, _NextTick):
            next_tick.append((outcome.fn, payload, done, result_box))
            return
        status, body = outcome
        result_box["status"] = status
        result_box["body"] = body
    except BaseException as exc:  # noqa: BLE001 - SystemExit/KeyboardInterrupt must not kill the pump
        result_box["status"] = 500
        result_box["body"] = {
            "ok": False,
            "error": f"Unhandled bridge error: {exc!r}",
            "traceback": traceback.format_exc(),
        }
    done.set()


def _pump_queue() -> float | None:
    with _STATE.lock:
        if not _STATE.running:
            return None

    next_tick: list[Any] = []
    deferred, _STATE.deferred_jobs = _STATE.deferred_jobs, []
    for job in deferred:
        _run_job(*job, next_tick)

    while True:
        try:
            handler_fn, payload, done, result_box = _STATE.job_queue.get_nowait()
        except queue.Empty:
            break
        _run_job(handler_fn, payload, done, result_box, next_tick)

    _STATE.deferred_jobs.extend(next_tick)

    now = time.monotonic()
    with _STATE.lock:
        should_sync = (now - _STATE.last_dirty_sync) >= DIRTY_SYNC_INTERVAL_SECONDS
        if should_sync:
            _STATE.last_dirty_sync = now

    if should_sync:
        _write_bridge_registration(force=False)
        _refresh_hub_token()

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
    # Socket idle timeout: a client that stops sending (or never sends a body)
    # is dropped instead of holding a thread forever.
    timeout = SOCKET_IDLE_TIMEOUT_SECONDS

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
        # Check the token straight after the headers, before reading any body.
        auth_header = self.headers.get("Authorization")
        if not _verify_auth(auth_header):
            self._send_json(401, {"ok": False, "error": "Unauthorized: invalid or missing bearer token."})
            return

        body_bytes = b""
        if method == "POST":
            length_header = self.headers.get("Content-Length")
            if length_header:
                try:
                    length = int(length_header)
                except ValueError:
                    length = -1
                if length < 0:
                    self._send_json(400, {"ok": False, "error": "Invalid Content-Length header."})
                    return
                if length > MAX_BODY_BYTES:
                    self._send_json(
                        413,
                        {"ok": False, "error": f"Request body too large ({length} bytes; the limit is {MAX_BODY_BYTES})."},
                    )
                    return
                if length > 0:
                    try:
                        body_bytes = self.rfile.read(length)
                    except OSError:  # includes the idle timeout
                        self.close_connection = True
                        return
                    if len(body_bytes) < length:
                        self._send_json(400, {"ok": False, "error": "Request body ended early."})
                        return

        status, body = dispatch_http_request(
            method=method,
            raw_path=self.path,
            auth_header=auth_header,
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
    deferred, _STATE.deferred_jobs = _STATE.deferred_jobs, []
    for _fn, _payload, done, result_box in deferred:
        result_box["status"] = 503
        result_box["body"] = {"ok": False, "error": "Shot Review Bridge is shutting down."}
        done.set()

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
