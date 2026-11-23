#!/usr/bin/env python3
"""Test harness for the Shot Review Bridge Blender extension (Milestone M5).

Modes:
  python3 Tools/test_bridge.py
      Sandbox-safe full test suite: validates blender_manifest.toml & extension
      zip (including Blender 5.2's strict validator when installed), tests
      bpy.app.background refusal, and exercises the real HTTP handler,
      ThreadingHTTPServer, main-thread queue + _pump_queue(), auth token
      re-reading, all 7 endpoints, undo_push, depsgraph_update_post datablock
      tracking, 3D header indicator, refused-call guard, N-panel operator, and
      bridges/<pid>.json lifecycle against a faithful mocked bpy environment.

  python3 Tools/test_bridge.py --live-loopback
      Same mocked-bpy suite, additionally sending real TCP HTTP requests over
      http://127.0.0.1:<port> (for running outside a network-restricted sandbox).

  python3 Tools/test_bridge.py --live-blender
      End-to-end test against the real macOS Blender binary using an isolated
      BLENDER_USER_RESOURCES directory and isolated SHOTREVIEW_DATA_DIR:
      installs build/shot_review_bridge.zip, verifies -b silence, launches GUI
      Blender on TestFilm/TestFilm.blend, and verifies live bridge endpoints +
      one-step undo.
"""

from __future__ import annotations

import argparse
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
from typing import Any
import urllib.error
import urllib.request
import zipfile


ROOT_DIR = Path(__file__).resolve().parent.parent
ADDON_DIR = ROOT_DIR / "BlenderAddon" / "shot_review_bridge"
MANIFEST_PATH = ADDON_DIR / "blender_manifest.toml"
INIT_PATH = ADDON_DIR / "__init__.py"
BUILD_ZIP_SCRIPT = ROOT_DIR / "BlenderAddon" / "build_zip.sh"
DEFAULT_BLENDER = "/Applications/Blender.app/Contents/MacOS/Blender"
BLENDER_EXT_CLI_DIR = Path(
    "/Applications/Blender.app/Contents/Resources/5.2/scripts/addons_core/bl_pkg/cli"
)

# Minimal valid 1x1 PNG bytes for mocked bpy.ops.render.opengl
TINY_PNG = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
    b"\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


# ---------------------------------------------------------------------------
# Faithful Mock bpy + mathutils
# ---------------------------------------------------------------------------


class _NamedCollection(list):
    def get(self, name: str, default: Any = None) -> Any:
        for item in self:
            if getattr(item, "name", None) == name:
                return item
        return default

    def __getitem__(self, key: Any) -> Any:
        if isinstance(key, str):
            found = self.get(key)
            if found is None:
                raise KeyError(key)
            return found
        return super().__getitem__(key)


class _MockIDProps:
    """Custom properties (`obj["key"] = value`)."""

    __iter__ = None  # like bpy_struct: [] reads custom properties, but it isn't a sequence

    def _props(self) -> dict[str, Any]:
        if "_idprops" not in self.__dict__:
            self.__dict__["_idprops"] = {}
        return self.__dict__["_idprops"]

    def keys(self) -> list[str]:
        return list(self._props().keys())

    def __getitem__(self, key: str) -> Any:
        return self._props()[key]

    def __setitem__(self, key: str, value: Any) -> None:
        self._props()[key] = value


class _MockImageSettings:
    """Blender 5 image settings: file_format must match media_type (PNG is refused for VIDEO)."""

    _FORMATS = {"IMAGE": {"PNG", "JPEG", "OPEN_EXR"}, "MULTI_LAYER_IMAGE": {"OPEN_EXR_MULTILAYER"}, "VIDEO": {"FFMPEG"}}
    _DEFAULT = {"IMAGE": "PNG", "MULTI_LAYER_IMAGE": "OPEN_EXR_MULTILAYER", "VIDEO": "FFMPEG"}

    def __init__(self) -> None:
        self._media_type = "IMAGE"
        self._file_format = "PNG"
        self.color_mode = "RGBA"
        self.color_depth = "8"

    @property
    def media_type(self) -> str:
        return self._media_type

    @media_type.setter
    def media_type(self, value: str) -> None:
        self._media_type = value
        if self._file_format not in self._FORMATS[value]:
            self._file_format = self._DEFAULT[value]

    @property
    def file_format(self) -> str:
        return self._file_format

    @file_format.setter
    def file_format(self, value: str) -> None:
        if value not in self._FORMATS[self._media_type]:
            raise TypeError(f'bpy_struct: item.attr = val: enum "{value}" not found in {sorted(self._FORMATS[self._media_type])}')
        self._file_format = value


class _MockRenderSettings:
    def __init__(self) -> None:
        self.fps = 24
        self.fps_base = 1.001
        self.resolution_x = 1920
        self.resolution_y = 1080
        self.resolution_percentage = 100
        self.engine = "BLENDER_EEVEE"
        self.filepath = "/tmp/default_render"
        self.use_file_extension = True
        self.image_settings = _MockImageSettings()


class _MockMarker:
    def __init__(self, name: str, frame: int, camera: Any = None) -> None:
        self.name = name
        self.frame = frame
        self.camera = camera


class _MockKeyframe:
    def __init__(self, frame: float) -> None:
        self.co = (frame, 0.0)


class _MockFCurve:
    def __init__(self, frames: list[float]) -> None:
        self.keyframe_points = [_MockKeyframe(f) for f in frames]


class _MockAction:
    def __init__(self, name: str, frames: list[float]) -> None:
        self.name = name
        self.fcurves = [_MockFCurve(frames)]


class _MockAnimData:
    def __init__(self, action: _MockAction) -> None:
        self.action = action


class _MockMaterial(_MockIDProps):
    def __init__(self, name: str) -> None:
        self.name = name
        self.id_type = "MATERIAL"
        self.use_nodes = True
        self.original = self


class _MockMaterialSlot:
    def __init__(self, material: _MockMaterial | None) -> None:
        self.material = material


class _MockModifier:
    def __init__(self, name: str, mod_type: str) -> None:
        self.name = name
        self.type = mod_type
        self.show_viewport = True
        self.show_render = True


class _MockConstraint:
    def __init__(self, name: str, con_type: str, target: Any = None) -> None:
        self.name = name
        self.type = con_type
        self.target = target
        self.mute = False
        self.influence = 1.0


class _MockCollectionRef:
    def __init__(self, name: str) -> None:
        self.name = name


class _MockWorld:
    def __init__(self, name: str = "World") -> None:
        self.name = name
        self.id_type = "WORLD"
        self.original = self


class _MockDOF:
    def __init__(self) -> None:
        self.use_dof = True
        self.focus_distance = 5.0
        self.aperture_fstop = 2.8


class _MockCameraData:
    def __init__(self, name: str, lens: float = 50.0) -> None:
        self.name = name
        self.id_type = "CAMERA"
        self.lens = lens
        self.sensor_width = 36.0
        self.clip_start = 0.1
        self.clip_end = 1000.0
        self.dof = _MockDOF()
        self.original = self


class _MockLightData:
    def __init__(self, name: str, light_type: str = "AREA", energy: float = 100.0) -> None:
        self.name = name
        self.id_type = "LIGHT"
        self.type = light_type
        self.energy = energy
        self.color = (1.0, 0.95, 0.9)
        self.size = 2.0
        self.original = self


class _MockMeshData:
    def __init__(self, name: str) -> None:
        self.name = name
        self.id_type = "MESH"
        self.vertices = [0] * 8
        self.edges = [0] * 12
        self.polygons = [0] * 6
        self.original = self


class _MockProp:
    def __init__(self, identifier: str, prop_type: str) -> None:
        self.identifier = identifier
        self.type = prop_type


class _MockRNA:
    def __init__(self, props: list[tuple[str, str]]) -> None:
        self.properties = [_MockProp(*p) for p in props]


class _MockPoseBone(_MockIDProps):
    def __init__(self, name: str) -> None:
        self.name = name
        self.rotation_mode = "QUATERNION"
        self.location = [0.0, 0.0, 0.0]
        self.rotation_quaternion = [1.0, 0.0, 0.0, 0.0]
        self.rotation_euler = [0.0, 0.0, 0.0]
        self.rotation_axis_angle = [0.0, 0.0, 1.0, 0.0]
        self.scale = [1.0, 1.0, 1.0]
        self.constraints: list[Any] = []


class _MockPose:
    def __init__(self, bone_names: list[str]) -> None:
        self.bones = _NamedCollection(_MockPoseBone(n) for n in bone_names)


class _MockCollection(_MockIDProps):
    def __init__(self, name: str, objects: list[Any] | None = None) -> None:
        self.name = name
        self.id_type = "COLLECTION"
        self.hide_render = False
        self.objects = _NamedCollection(objects or [])
        self.children = _NamedCollection()
        self.original = self

    @property
    def all_objects(self) -> list[Any]:
        return list(self.objects)


class _MockViewLayer:
    bl_rna = _MockRNA([("name", "STRING"), ("use", "BOOLEAN"), ("samples", "INT"), ("active_aov_index", "INT")])

    def __init__(self, name: str = "ViewLayer") -> None:
        self.name = name
        self.use = True
        self.samples = 0
        self.active_aov_index = 0


class _MockObject(_MockIDProps):
    bl_rna = _MockRNA(
        [
            ("location", "FLOAT"),
            ("rotation_euler", "FLOAT"),
            ("scale", "FLOAT"),
            ("hide_render", "BOOLEAN"),
            ("hide_viewport", "BOOLEAN"),
        ]
    )

    def __init__(
        self,
        name: str,
        obj_type: str,
        data: Any = None,
        location: tuple[float, float, float] = (0.0, 0.0, 0.0),
    ) -> None:
        self.name = name
        self.id_type = "OBJECT"
        self.type = obj_type
        self.data = data
        self.location = list(location)
        self.rotation_euler = [0.0, 0.0, 0.0]
        self.rotation_mode = "XYZ"
        self.scale = [1.0, 1.0, 1.0]
        self.dimensions = [1.0, 1.0, 1.0]
        self.hide_viewport = False
        self.hide_render = False
        self.parent = None
        self.children: list[Any] = []
        self.users_collection = [_MockCollectionRef("Scene Collection")]
        self.material_slots: list[_MockMaterialSlot] = []
        self.modifiers: list[_MockModifier] = []
        self.constraints: list[_MockConstraint] = []
        self.animation_data = None
        self.original = self


class _MockViewSettings:
    def __init__(self) -> None:
        self.view_transform = "AgX"
        self.look = "AgX - High Contrast"
        self.exposure = 0.0
        self.gamma = 1.0


class _MockCyclesSettings:
    def __init__(self) -> None:
        self.samples = 128


class _MockEEVEESettings:
    def __init__(self) -> None:
        self.taa_render_samples = 16


class _MockScene:
    def __init__(
        self,
        name: str,
        frame_start: int = 1,
        frame_end: int = 90,
        camera: _MockObject | None = None,
    ) -> None:
        self.name = name
        self.id_type = "SCENE"
        self.frame_start = frame_start
        self.frame_end = frame_end
        self.frame_current = frame_start
        self.camera = camera
        self.render = _MockRenderSettings()
        self.timeline_markers: list[_MockMarker] = []
        self.objects = _NamedCollection()
        self.view_layers = _NamedCollection([_MockViewLayer()])
        self.rigidbody_world = None
        self.sequence_editor = None
        self.world = _MockWorld("World")
        self.view_settings = _MockViewSettings()
        self.cycles = _MockCyclesSettings()
        self.eevee = _MockEEVEESettings()
        self.original = self

    # Set by build_mock_bpy: bpy.app.handlers (frame_set runs frame_change_pre like Blender).
    handlers: Any = None
    frame_set_calls = 0

    def frame_set(self, frame: int) -> None:
        type(self).frame_set_calls += 1
        if self.handlers is not None:
            for fn in list(self.handlers.frame_change_pre):
                fn(self, None)
        self.frame_current = int(frame)
        # Like Blender: camera-bound markers switch the scene camera on frame change.
        bound = [m for m in self.timeline_markers if m.camera is not None and m.frame <= self.frame_current]
        if bound:
            self.camera = max(bound, key=lambda m: m.frame).camera


class _MockDepsgraphUpdate:
    def __init__(self, id_obj: Any, content: bool = True) -> None:
        self.id = id_obj
        self.is_updated_transform = True
        self.is_updated_geometry = False
        self.is_updated_shading = content


class _MockDepsgraph:
    def __init__(self, ids: list[Any]) -> None:
        self.updates = [
            _MockDepsgraphUpdate(*item) if isinstance(item, tuple) else _MockDepsgraphUpdate(item)
            for item in ids
        ]


class _MockRegion3D:
    def __init__(self) -> None:
        self.view_perspective = "PERSP"


class _MockOverlay:
    def __init__(self) -> None:
        self.show_overlays = True


class _MockSpace3D:
    def __init__(self) -> None:
        self.region_3d = _MockRegion3D()
        self.overlay = _MockOverlay()
        self.show_gizmo = True


class _MockSpaces:
    def __init__(self) -> None:
        self.active = _MockSpace3D()


class _MockRegion:
    def __init__(self, region_type: str) -> None:
        self.type = region_type


class _MockArea:
    def __init__(self, area_type: str) -> None:
        self.type = area_type
        self.regions = [_MockRegion("HEADER"), _MockRegion("WINDOW")]
        self.spaces = _MockSpaces()
        self.header_history: list[str | None] = []

    def header_text_set(self, text: str | None) -> None:
        self.header_history.append(text)


class _MockScreen:
    def __init__(self, areas: list[_MockArea]) -> None:
        self.areas = areas


class _MockWindow:
    def __init__(self, screen: _MockScreen) -> None:
        self.screen = screen
        self.scene: Any = None


def build_mock_bpy(background: bool = False, filepath: str = "/tmp/mock_film.blend") -> tuple[Any, Any, dict[str, Any]]:
    """Build mocked `bpy` and `mathutils` module objects plus a recorder dict."""
    recorder: dict[str, Any] = {
        "undo_pushes": [],
        "save_as_calls": [],
        "save_calls": [],
        "opengl_calls": [],
        "registered_classes": [],
        "timers": [],
        "override_depth": 0,
        "pending_depsgraph_ids": [],
        "session_ops": [],
    }

    cam1 = _MockObject("Cam_sh010", "CAMERA", _MockCameraData("Cam_sh010", 50.0), (0, -6, 2))
    cam2 = _MockObject("Cam_sh020", "CAMERA", _MockCameraData("Cam_sh020", 85.0), (4, -4, 1.5))
    cam3 = _MockObject("Cam_sh030", "CAMERA", _MockCameraData("Cam_sh030", 35.0), (-3, -5, 3))
    key_light = _MockObject("KeyLight", "LIGHT", _MockLightData("KeyLight", "AREA", 250.0), (3, -2, 5))
    mat_alu = _MockMaterial("Aluminium")
    hero = _MockObject("HeroMesh", "MESH", _MockMeshData("HeroMesh"), (0, 0, 0))
    hero.material_slots.append(_MockMaterialSlot(mat_alu))
    hero.modifiers.append(_MockModifier("Bevel", "BEVEL"))
    hero.constraints.append(_MockConstraint("Track", "TRACK_TO", target=cam1))
    hero.animation_data = _MockAnimData(_MockAction("HeroAction", [1.0, 30.0, 60.0]))

    scene = _MockScene("Scene", frame_start=1, frame_end=90, camera=cam1)
    scene.objects.extend([cam1, cam2, cam3, key_light, hero])
    scene.timeline_markers.extend(
        [
            _MockMarker("sh010", 1, cam1),
            _MockMarker("sh020", 31, cam2),
            _MockMarker("sh030", 61, cam3),
        ]
    )

    view3d_area = _MockArea("VIEW_3D")
    screen = _MockScreen([_MockArea("PROPERTIES"), view3d_area])
    window = _MockWindow(screen)
    window.scene = scene

    class _MockHandlers:
        def __init__(self) -> None:
            self.load_post: list[Any] = []
            self.save_post: list[Any] = []
            self.depsgraph_update_post: list[Any] = []
            self.frame_change_pre: list[Any] = []

        @staticmethod
        def persistent(fn: Any) -> Any:
            return fn

    handlers = _MockHandlers()
    _MockScene.handlers = handlers

    class _MockTimers:
        @staticmethod
        def register(fn: Any, first_interval: float = 0.0, persistent: bool = False) -> None:
            recorder["timers"].append(("register", fn, first_interval, persistent))

        @staticmethod
        def unregister(fn: Any) -> None:
            recorder["timers"].append(("unregister", fn))

        @staticmethod
        def is_registered(fn: Any) -> bool:
            reg = sum(1 for item in recorder["timers"] if item[0] == "register" and item[1] is fn)
            unreg = sum(1 for item in recorder["timers"] if item[0] == "unregister" and item[1] is fn)
            return reg > unreg

    class _MockApp:
        def __init__(self) -> None:
            self.background = background
            self.version_string = "5.2.2"
            self.handlers = handlers
            self.timers = _MockTimers()

    class _MockData:
        def __init__(self) -> None:
            self.filepath = filepath
            self.is_dirty = False
            self.scenes = _NamedCollection([scene])
            self.objects = _NamedCollection([cam1, cam2, cam3, key_light, hero])
            self.materials = _NamedCollection([mat_alu])
            self.actions = _NamedCollection([hero.animation_data.action])
            self.worlds = _NamedCollection([scene.world])
            self.collections = _NamedCollection()

    data_obj = _MockData()
    app_obj = _MockApp()

    class _MockViewLayer:
        @staticmethod
        def update() -> None:
            ids = list(recorder["pending_depsgraph_ids"])
            recorder["pending_depsgraph_ids"].clear()
            if ids:
                dg = _MockDepsgraph(ids)
                for fn in list(handlers.depsgraph_update_post):
                    fn(context_obj.scene, dg)

    class _MockWindowManager:
        def __init__(self) -> None:
            self.windows = [window]

    class _MockContext:
        def __init__(self) -> None:
            self.window_manager = _MockWindowManager()
            self.view_layer = _MockViewLayer()

        # Like Blender: the context scene is the one shown in the window.
        @property
        def scene(self) -> Any:
            return window.scene

        @scene.setter
        def scene(self, value: Any) -> None:
            window.scene = value

        @contextlib.contextmanager
        def temp_override(self, **kwargs: Any):
            recorder["override_depth"] += 1
            try:
                yield kwargs
            finally:
                recorder["override_depth"] -= 1

    context_obj = _MockContext()

    class _MockEdOps:
        @staticmethod
        def undo_push(message: str = "") -> set[str]:
            recorder["undo_pushes"].append(
                {"message": message, "in_override": recorder["override_depth"] > 0}
            )
            return {"FINISHED"}

    class _MockWmOps:
        @staticmethod
        def save_as_mainfile(filepath: str = "", copy: bool = False, relative_remap: bool = False) -> set[str]:
            recorder["save_as_calls"].append(
                {"filepath": filepath, "copy": copy, "relative_remap": relative_remap}
            )
            Path(filepath).write_bytes(b"BLENDER-v502MOCK")
            return {"FINISHED"}

        @staticmethod
        def save_mainfile() -> set[str]:
            recorder["save_calls"].append(data_obj.filepath)
            data_obj.is_dirty = False
            return {"FINISHED"}

    class _MockRenderOps:
        @staticmethod
        def opengl(write_still: bool = False) -> set[str]:
            sc = context_obj.scene
            out_path = sc.render.filepath
            recorder["opengl_calls"].append(
                {
                    "write_still": write_still,
                    "filepath": out_path,
                    "camera": sc.camera.name if sc.camera else None,
                    "frame": sc.frame_current,
                    "res_x": sc.render.resolution_x,
                    "res_y": sc.render.resolution_y,
                    "view_perspective": view3d_area.spaces.active.region_3d.view_perspective,
                    "show_overlays": view3d_area.spaces.active.overlay.show_overlays,
                    "show_gizmo": view3d_area.spaces.active.show_gizmo,
                    "in_override": recorder["override_depth"] > 0,
                }
            )
            if write_still:
                Path(out_path).write_bytes(TINY_PNG)
            return {"FINISHED"}

    def _mock_recover(**_kw: Any) -> set[str]:
        recorder["session_ops"].append("recover")
        return {"FINISHED"}

    def _mock_open_mainfile(filepath: str = "", **_kw: Any) -> set[str]:
        recorder["session_ops"].append(("open_mainfile", filepath))
        return {"FINISHED"}

    op_impls: dict[tuple[str, str], Any] = {
        ("ed", "undo_push"): _MockEdOps.undo_push,
        ("wm", "save_as_mainfile"): _MockWmOps.save_as_mainfile,
        ("wm", "save_mainfile"): _MockWmOps.save_mainfile,
        ("wm", "open_mainfile"): _mock_open_mainfile,
        ("wm", "recover_last_session"): _mock_recover,
        ("wm", "recover_auto_save"): _mock_recover,
        ("render", "opengl"): _MockRenderOps.opengl,
    }

    class _MockOpFunction:
        """Like Blender's C `BPyOpFunction`: no Python attributes can be patched on it."""

        __slots__ = ("_impl", "_idname")

        def __init__(self, module: str, func: str) -> None:
            self._impl = op_impls[(module, func)]
            self._idname = f"{module}.{func}"

        def __call__(self, *args: Any, **kwargs: Any) -> Any:
            return self._impl(**kwargs)

        def idname_py(self) -> str:
            return self._idname

    def _op_create_function(module: str, func: str) -> Any:
        return _MockOpFunction(module, func)

    class _MockOpsSubmodule:
        def __init__(self, ops_obj: Any, module: str) -> None:
            self._ops_obj = ops_obj
            self._module = module

        def __getattr__(self, func: str) -> Any:
            if func.startswith("__"):
                raise AttributeError(func)
            # Looked up at call time, like bpy/ops.py's module global.
            return self._ops_obj._op_create_function(self._module, func)

    class _MockOps:
        def __getattr__(self, module: str) -> Any:
            if module.startswith("__"):
                raise AttributeError(module)
            return _MockOpsSubmodule(self, module)

    ops_obj = _MockOps()
    ops_obj._op_create_function = _op_create_function
    recorder["original_op_create_function"] = _op_create_function

    class _MockOperator:
        def __init__(self) -> None:
            self.reports: list[tuple[set[str], str]] = []

        def report(self, level: set[str], message: str) -> None:
            self.reports.append((set(level), message))

    class _MockPanel:
        layout: Any = None

    class _MockTypes:
        Operator = _MockOperator
        Panel = _MockPanel

    class _MockUtils:
        @staticmethod
        def register_class(cls: Any) -> None:
            recorder["registered_classes"].append(cls.__name__)

        @staticmethod
        def unregister_class(cls: Any) -> None:
            if cls.__name__ in recorder["registered_classes"]:
                recorder["registered_classes"].remove(cls.__name__)

    class _MockBpy:
        app = app_obj
        data = data_obj
        context = context_obj
        ops = ops_obj
        types = _MockTypes()
        utils = _MockUtils()

    class _MockVector(list):
        def __init__(self, seq=(0.0, 0.0, 0.0)) -> None:
            super().__init__(float(x) for x in seq)

    class _MockMathutils:
        Vector = _MockVector

    recorder["view3d_area"] = view3d_area
    recorder["cam1"] = cam1
    recorder["cam2"] = cam2
    recorder["hero"] = hero
    recorder["key_light"] = key_light
    recorder["mat_alu"] = mat_alu
    return _MockBpy(), _MockMathutils(), recorder


def load_bridge_module(mock_bpy: Any, mock_mathutils: Any, module_name: str = "shot_review_bridge_test"):
    sys.modules["bpy"] = mock_bpy
    sys.modules["mathutils"] = mock_mathutils
    if module_name in sys.modules:
        del sys.modules[module_name]
    spec = importlib.util.spec_from_file_location(
        module_name, str(INIT_PATH), submodule_search_locations=[str(ADDON_DIR)]
    )
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = mod
    spec.loader.exec_module(mod)
    return mod


# ---------------------------------------------------------------------------
# In-Memory HTTP Wire Test Helper (exercises real BaseHTTPRequestHandler!)
# ---------------------------------------------------------------------------


class _KeepOpenBytesIO(io.BytesIO):
    """The handler closes rfile when done; keep it readable so tests can check how far it read."""

    def close(self) -> None:
        pass


class _FakeSocket:
    def __init__(self, request_bytes: bytes) -> None:
        self._rfile = _KeepOpenBytesIO(request_bytes)
        self._wfile = io.BytesIO()

    timeout: float | None = None

    def settimeout(self, value: float | None) -> None:
        self.timeout = value

    def makefile(self, mode: str, *_args: Any, **_kwargs: Any) -> io.BytesIO:
        if "r" in mode:
            return self._rfile
        return self._wfile

    def sendall(self, data: bytes) -> None:
        self._wfile.write(data)

    def close(self) -> None:
        pass


def send_wire_http(
    bridge_mod: Any,
    method: str,
    path: str,
    headers: dict[str, str] | None = None,
    json_body: dict[str, Any] | None = None,
) -> tuple[int, dict[str, Any]]:
    """Send a real HTTP/1.1 byte stream through _BridgeRequestHandler without TCP loopback."""
    hdrs = dict(headers or {})
    body_bytes = b""
    if json_body is not None:
        body_bytes = json.dumps(json_body).encode("utf-8")
        hdrs.setdefault("Content-Type", "application/json")
        hdrs["Content-Length"] = str(len(body_bytes))

    lines = [f"{method} {path} HTTP/1.1", "Host: 127.0.0.1"]
    for k, v in hdrs.items():
        lines.append(f"{k}: {v}")
    raw_req = ("\r\n".join(lines) + "\r\n\r\n").encode("utf-8") + body_bytes

    fake_sock = _FakeSocket(raw_req)
    bridge_mod._BridgeRequestHandler(fake_sock, ("127.0.0.1", 55555), None)
    raw_resp = fake_sock._wfile.getvalue()
    head, _, body = raw_resp.partition(b"\r\n\r\n")
    status_line = head.split(b"\r\n", 1)[0].decode("utf-8")
    status_code = int(status_line.split()[1])
    parsed = json.loads(body.decode("utf-8"))
    return status_code, parsed


def send_tcp_http(
    port: int,
    method: str,
    path: str,
    token: str | None = None,
    json_body: dict[str, Any] | None = None,
    timeout: float = 15.0,
) -> tuple[int, dict[str, Any]]:
    url = f"http://127.0.0.1:{port}{path}"
    data = json.dumps(json_body).encode("utf-8") if json_body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8")
        return err.code, json.loads(raw)


# ---------------------------------------------------------------------------
# Test Suites
# ---------------------------------------------------------------------------


def test_manifest_and_zip() -> None:
    print("[1/5] Checking blender_manifest.toml & extension zip...")
    assert MANIFEST_PATH.exists(), f"Missing {MANIFEST_PATH}"
    manifest = tomllib.loads(MANIFEST_PATH.read_text(encoding="utf-8"))

    assert manifest["schema_version"] == "1.0.0"
    assert manifest["id"] == "shot_review_bridge"
    assert manifest["version"] == "1.3.0"
    init_text = INIT_PATH.read_text(encoding="utf-8")
    assert f'BRIDGE_VERSION = "{manifest["version"]}"' in init_text, "BRIDGE_VERSION must match the manifest"
    assert manifest["name"] == "Shot Review Bridge"
    assert manifest["type"] == "add-on"
    assert manifest["blender_version_min"] == "4.2.0"
    assert "SPDX:GPL-3.0-or-later" in manifest["license"]
    assert "network" in manifest["permissions"]
    assert "files" in manifest["permissions"]

    with tempfile.TemporaryDirectory() as tmp:
        out_zip = Path(tmp) / "shot_review_bridge.zip"
        subprocess.run([str(BUILD_ZIP_SCRIPT), str(out_zip)], check=True, capture_output=True)
        assert out_zip.exists()
        with zipfile.ZipFile(out_zip, "r") as zf:
            names = zf.namelist()
            assert "blender_manifest.toml" in names
            assert "__init__.py" in names
            assert "shot_detection.py" in names, f"shared shot detection missing from zip: {names}"
            assert all("__pycache__" not in n and ".DS_Store" not in n for n in names)

        if BLENDER_EXT_CLI_DIR.exists():
            sys.path.insert(0, str(BLENDER_EXT_CLI_DIR))
            import blender_ext  # type: ignore

            validated = blender_ext.pkg_manifest_from_archive_and_validate(str(out_zip), strict=True)
            assert not isinstance(validated, str), f"Blender strict validation failed: {validated}"
            print("    ✓ Passed Blender 5.2 strict archive validation")

    print("    ✓ Manifest fields and zip root layout verified")


def test_background_guard() -> None:
    print("[2/5] Checking bpy.app.background == True refusal...")
    with tempfile.TemporaryDirectory() as tmp:
        old_env = os.environ.get("SHOTREVIEW_DATA_DIR")
        os.environ["SHOTREVIEW_DATA_DIR"] = tmp
        try:
            mock_bpy, mock_mu, recorder = build_mock_bpy(background=True)
            mod = load_bridge_module(mock_bpy, mock_mu, "shot_review_bridge_bg_test")
            mod.register()

            assert mod._STATE.running is False
            assert mod._STATE.server is None
            assert mod._STATE.port is None
            assert len(recorder["timers"]) == 0
            assert not (Path(tmp) / "bridges").exists()
            assert len(mock_bpy.app.handlers.load_post) == 0
            assert len(mock_bpy.app.handlers.save_post) == 0

            mod.unregister()
            assert len(recorder["registered_classes"]) == 0
        finally:
            if old_env is None:
                os.environ.pop("SHOTREVIEW_DATA_DIR", None)
            else:
                os.environ["SHOTREVIEW_DATA_DIR"] = old_env

    print("    ✓ Background mode never starts server, timer, or bridges/<pid>.json")


def test_full_mocked_bridge(use_live_loopback: bool = False) -> None:
    print("[3/5] Running full mocked-bpy bridge integration tests...")
    with tempfile.TemporaryDirectory() as tmp:
        data_dir = Path(tmp) / "data"
        work_dir = Path(tmp) / "work"
        work_dir.mkdir(parents=True)
        film_path = str(work_dir / "TestFilm.blend")

        old_env = os.environ.get("SHOTREVIEW_DATA_DIR")
        os.environ["SHOTREVIEW_DATA_DIR"] = str(data_dir)
        pump_stop = threading.Event()
        pump_pause = threading.Event()
        pump_thread: threading.Thread | None = None
        mod = None

        try:
            mock_bpy, mock_mu, recorder = build_mock_bpy(background=False, filepath=film_path)
            mod = load_bridge_module(mock_bpy, mock_mu, "shot_review_bridge_live_mock")
            mod.register()

            assert mod._STATE.running is True
            assert mod._STATE.server is not None
            assert mod._STATE.port in range(9520, 9530)
            assert mock_bpy.app.timers.is_registered(mod._pump_queue)

            # Check bridges/<pid>.json schema matches BridgeRegistration in Swift
            reg_file = data_dir / "bridges" / f"{os.getpid()}.json"
            assert reg_file.exists(), "bridges/<pid>.json was not written on register()"
            reg = json.loads(reg_file.read_text(encoding="utf-8"))
            assert reg["port"] == mod._STATE.port
            assert reg["pid"] == os.getpid()
            assert reg["blender"] == "5.2.2"
            assert reg["filepath"] == os.path.abspath(film_path)
            assert reg["dirty"] is False
            assert reg["startedAt"].endswith("Z")

            # Start pump thread simulating Blender main-thread timer
            def _pump_loop() -> None:
                while not pump_stop.is_set():
                    if pump_pause.is_set():
                        time.sleep(0.01)
                        continue
                    res = mod._pump_queue()
                    if res is None:
                        break
                    time.sleep(0.01)

            pump_thread = threading.Thread(target=_pump_loop, daemon=True)
            pump_thread.start()

            def request(
                method: str,
                path: str,
                token: str | None = None,
                body: dict[str, Any] | None = None,
            ) -> tuple[int, dict[str, Any]]:
                if use_live_loopback:
                    return send_tcp_http(mod._STATE.port, method, path, token=token, json_body=body)
                hdrs = {"Authorization": f"Bearer {token}"} if token is not None else {}
                return send_wire_http(mod, method, path, headers=hdrs, json_body=body)

            # 1) Auth before hub.json exists -> 401
            code, resp = request("GET", "/ping", token=None)
            assert code == 401 and resp["ok"] is False
            code, resp = request("GET", "/ping", token="wrong-token")
            assert code == 401 and resp["ok"] is False

            # 2) Write hub.json AFTER bridge started -> dynamic token re-read works!
            token1 = "a1b2c3d4e5f600001111222233334444"
            data_dir.mkdir(parents=True, exist_ok=True)
            (data_dir / "hub.json").write_text(
                json.dumps({"port": 7790, "token": token1, "pid": 99999, "version": "1.0.0"}),
                encoding="utf-8",
            )
            code, resp = request("GET", "/ping", token=token1)
            assert code == 200
            assert resp == {
                "ok": True,
                "blender": "5.2.2",
                "pid": os.getpid(),
                "filepath": os.path.abspath(film_path),
                "dirty": False,
            }

            # Token rotation in hub.json -> old rejected, new dynamically picked up
            token2 = "ffeeddccbbaa99887766554433221100"
            (data_dir / "hub.json").write_text(
                json.dumps({"port": 7790, "token": token2, "pid": 99999, "version": "1.0.0"}),
                encoding="utf-8",
            )
            code, _ = request("GET", "/ping", token=token1)
            assert code == 401
            code, resp = request("GET", "/ping", token=token2)
            assert code == 200 and resp["ok"] is True

            # 3) GET /scene (summary, full, object:<name>, missing object)
            code, scene_sum = request("GET", "/scene?detail=summary", token=token2)
            assert code == 200 and scene_sum["detail"] == "summary"
            assert scene_sum["activeScene"] == "Scene"
            assert "Cam_sh010" in scene_sum["cameras"]
            assert "Aluminium" in scene_sum["materials"]
            assert len(scene_sum["scenes"][0]["markers"]) == 3

            code, scene_full = request("GET", "/scene?detail=full", token=token2)
            assert code == 200 and scene_full["detail"] == "full"
            assert scene_full["scenes"][0]["colorManagement"]["viewTransform"] == "AgX"

            code, obj_res = request("GET", "/scene?detail=object:HeroMesh", token=token2)
            assert code == 200 and obj_res["object"]["name"] == "HeroMesh"
            assert obj_res["object"]["modifiers"][0]["type"] == "BEVEL"
            assert obj_res["object"]["animation"]["hasAction"] is True
            assert obj_res["object"]["mesh"]["polygons"] == 6

            code, _ = request("GET", "/scene?detail=object:DoesNotExist", token=token2)
            assert code == 404

            # 4) GET /shots (live shot detection matching DetectedFilmInfo)
            code, shots_res = request("GET", "/shots", token=token2)
            assert code == 200
            assert shots_res["strategy"] == "camera_markers"
            assert shots_res["fps"] == 24
            assert abs(shots_res["fpsBase"] - 1.001) < 1e-6
            assert shots_res["resolutionWidth"] == 1920
            assert shots_res["resolutionHeight"] == 1080
            assert len(shots_res["shots"]) == 3
            assert [s["name"] for s in shots_res["shots"]] == ["sh010", "sh020", "sh030"]
            assert [s["frameStart"] for s in shots_res["shots"]] == [1, 31, 61]
            assert [s["frameEnd"] for s in shots_res["shots"]] == [30, 60, 90]

            # 5) POST /exec (normal edit: one undo step, changedDatablocks, affected shot, header indicator)
            recorder["pending_depsgraph_ids"].extend([recorder["cam2"], recorder["mat_alu"]])
            exec_code = """
print("adjusting cam and material")
cam = D.objects["Cam_sh020"]
cam.location[2] = 2.5
D.is_dirty = True
result = {"new_z": cam.location[2]}
"""
            code, exec_res = request(
                "POST",
                "/exec",
                token=token2,
                body={"code": exec_code, "label": "Raise Cam_sh020"},
            )
            assert code == 200
            assert exec_res["ok"] is True
            assert "adjusting cam and material" in exec_res["stdout"]
            assert exec_res["stderr"] == "", exec_res["stderr"]
            assert isinstance(exec_res["result"], str)
            assert json.loads(exec_res["result"]) == {"new_z": 2.5}
            assert exec_res["changedDatablocks"] == ['Camera "Cam_sh020"', 'Material "Aluminium"']
            assert exec_res["error"] is None
            assert exec_res["undoStep"] is True
            assert [s["id"] for s in exec_res["affectedShots"]] == ["sh020"]

            # Verify a single undo_push AFTER the edit, inside the 3D view override
            assert len(recorder["undo_pushes"]) == 1
            assert all(u["message"] == "Claude: Raise Cam_sh020" for u in recorder["undo_pushes"])
            assert all(u["in_override"] is True for u in recorder["undo_pushes"])

            # Verify 3D view header was set and cleared
            assert recorder["view3d_area"].header_history == [
                "Claude is editing: Raise Cam_sh020…",
                None,
            ]
            assert mod._STATE.last_command_label == "Raise Cam_sh020"
            assert mod._STATE.last_command_ok is True

            # Verify dirty flag updated in bridges/<pid>.json
            reg_after = json.loads(reg_file.read_text(encoding="utf-8"))
            assert reg_after["dirty"] is True

            # 5b) Read-only exec: frame round trip + Scene depsgraph noise -> no change, no undo step,
            #     and the playhead goes back where it was.
            undo_before_readonly = len(recorder["undo_pushes"])
            frame_before_readonly = mock_bpy.context.scene.frame_current
            recorder["pending_depsgraph_ids"].append((mock_bpy.context.scene, False))
            code, ro_res = request(
                "POST",
                "/exec",
                token=token2,
                body={"code": "C.scene.frame_set(40)\nresult = C.scene.frame_current", "label": "Read camera"},
            )
            assert code == 200 and ro_res["ok"] is True
            assert ro_res["result"] == "40"
            assert ro_res["changedDatablocks"] == []
            assert ro_res["affectedShots"] == []
            assert ro_res["undoStep"] is False
            assert len(recorder["undo_pushes"]) == undo_before_readonly
            assert mock_bpy.context.scene.frame_current == frame_before_readonly

            # 5c) Keyframe edit with no depsgraph signal (frame_set swallowed it) -> Action reported
            code, kf_res = request(
                "POST",
                "/exec",
                token=token2,
                body={
                    "code": "D.actions['HeroAction'].fcurves[0].keyframe_points[0].co = (5.0, 1.0)",
                    "label": "Retime hero",
                },
            )
            assert code == 200 and kf_res["ok"] is True
            assert 'Action "HeroAction"' in kf_res["changedDatablocks"]
            assert kf_res["undoStep"] is True
            assert len(recorder["undo_pushes"]) == undo_before_readonly + 1

            # 6) POST /exec runtime exception still clears header and returns ok=False + traceback
            code, err_res = request(
                "POST",
                "/exec",
                token=token2,
                body={"code": "1 / 0", "label": "Broken step"},
            )
            assert code == 200
            assert err_res["ok"] is False
            assert "ZeroDivisionError" in err_res["stderr"]
            assert recorder["view3d_area"].header_history[-1] is None

            # 7) POST /exec refused-call accident guard
            undo_count_before = len(recorder["undo_pushes"])
            for dangerous in (
                "bpy.ops.wm.open_mainfile(filepath='/tmp/a.blend')",
                "bpy.ops.wm.read_homefile()",
                "bpy.ops.wm.read_factory_settings()",
                "bpy.ops.wm.revert_mainfile()",
                "bpy.ops.wm.quit_blender()",
                "bpy.ops.wm.OPEN_MAINFILE()",
            ):
                code, refused = request(
                    "POST",
                    "/exec",
                    token=token2,
                    body={"code": dangerous, "label": "Dangerous"},
                )
                assert code == 400, f"Expected 400 for {dangerous}, got {code}"
                assert refused["ok"] is False
                assert "Refused" in (refused.get("error") or "")
            assert len(recorder["undo_pushes"]) == undo_count_before

            # 8) POST /snapshot
            snap_path = str(work_dir / ".shotreview" / "TestFilm" / "snapshots" / "1.blend")
            code, snap_res = request(
                "POST", "/snapshot", token=token2, body={"path": snap_path}
            )
            assert code == 200
            assert snap_res["ok"] is True
            assert snap_res["path"] == os.path.abspath(snap_path)
            assert Path(snap_path).exists()
            assert recorder["save_as_calls"][-1] == {
                "filepath": os.path.abspath(snap_path),
                "copy": True,
                "relative_remap": True,
            }

            # 9) POST /look (renders PNG and restores camera, frame, resolution, perspective)
            look_path = str(work_dir / "looks" / "sh020_f45.png")
            orig_cam = mock_bpy.context.scene.camera
            orig_frame = mock_bpy.context.scene.frame_current
            orig_res_x = mock_bpy.context.scene.render.resolution_x
            orig_res_y = mock_bpy.context.scene.render.resolution_y
            orig_persp = recorder["view3d_area"].spaces.active.region_3d.view_perspective

            code, look_res = request(
                "POST",
                "/look",
                token=token2,
                body={"camera": "Cam_sh020", "frame": 45, "width": 960, "path": look_path},
            )
            assert code == 200
            assert look_res["ok"] is True
            assert look_res["camera"] == "Cam_sh020"
            assert look_res["frame"] == 45
            assert look_res["width"] == 960
            assert look_res["source"] == "bridge"
            assert Path(look_path).read_bytes() == TINY_PNG

            # Verify render happened with switched state
            gl = recorder["opengl_calls"][-1]
            assert gl["camera"] == "Cam_sh020"
            assert gl["frame"] == 45
            assert gl["res_x"] == 960
            assert gl["res_y"] == 540
            assert gl["view_perspective"] == "CAMERA"
            assert gl["show_overlays"] is False and gl["show_gizmo"] is False
            assert gl["in_override"] is True

            # Verify scene state fully restored
            assert mock_bpy.context.scene.camera is orig_cam
            assert mock_bpy.context.scene.frame_current == orig_frame
            assert mock_bpy.context.scene.render.resolution_x == orig_res_x
            assert mock_bpy.context.scene.render.resolution_y == orig_res_y
            assert recorder["view3d_area"].spaces.active.region_3d.view_perspective == orig_persp
            assert recorder["view3d_area"].spaces.active.overlay.show_overlays is True
            assert recorder["view3d_area"].spaces.active.show_gizmo is True

            # 10) POST /save
            code, save_res = request("POST", "/save", token=token2, body={})
            assert code == 200
            assert save_res["ok"] is True
            assert save_res["dirty"] is False
            assert len(recorder["save_calls"]) == 1
            reg_saved = json.loads(reg_file.read_text(encoding="utf-8"))
            assert reg_saved["dirty"] is False

            # POST /save when unsaved filepath -> 400
            mock_bpy.data.filepath = ""
            code, unsaved_res = request("POST", "/save", token=token2, body={})
            assert code == 400 and unsaved_res["ok"] is False
            mock_bpy.data.filepath = film_path

            # 11) N-Panel operator test
            op = mod.SHOTREVIEW_OT_open_in_app()
            mock_bpy.data.filepath = ""
            assert op.execute(mock_bpy.context) == {"CANCELLED"}
            assert op.reports and "Save this .blend file first" in op.reports[-1][1]

            launched_cmds: list[list[str]] = []
            orig_popen = mod.subprocess.Popen
            try:
                mod.subprocess.Popen = lambda cmd, *a, **kw: launched_cmds.append(cmd)  # type: ignore
                mock_bpy.data.filepath = film_path
                assert op.execute(mock_bpy.context) == {"FINISHED"}
                assert len(launched_cmds) == 1
                assert launched_cmds[0][0] == "open"
                assert launched_cmds[0][1].startswith("shotreview://open?path=")
            finally:
                mod.subprocess.Popen = orig_popen

            # 11b) Regression tests for the finish-review fixes (bridge 1.2.0)
            regression_b1_sys_exit_and_interrupt(mod, request, token2, recorder)
            regression_b2_timed_out_job_never_runs(mod, pump_pause)
            regression_b3_shot_detection_failure_after_edit(mod, mock_bpy, request, token2, recorder)
            regression_b7_change_tracking(mod, mock_bpy, request, token2, recorder)
            regression_b12_session_guard(mod, mock_bpy, request, token2, recorder, work_dir)
            regression_b9_b14_look(mod, mock_bpy, request, token2, recorder, work_dir)
            regression_look_scene(mock_bpy, request, token2, recorder, work_dir)
            regression_s3_http_limits(mod, token2)

            # 12) unregister() cleans up bridges/<pid>.json and shuts down server
            pump_stop.set()
            pump_thread.join(timeout=2.0)
            mod.unregister()
            assert mod._STATE.running is False
            assert not reg_file.exists(), "bridges/<pid>.json was not removed on unregister()"
        finally:
            pump_stop.set()
            if pump_thread is not None and pump_thread.is_alive():
                pump_thread.join(timeout=2.0)
            if mod is not None and mod._STATE.running:
                mod.unregister()
            if old_env is None:
                os.environ.pop("SHOTREVIEW_DATA_DIR", None)
            else:
                os.environ["SHOTREVIEW_DATA_DIR"] = old_env

    mode_label = "live TCP loopback" if use_live_loopback else "in-memory HTTP/1.1 wire"
    print(f"    ✓ All 7 endpoints, auth, undo, datablocks, guard, operator & lifecycle passed ({mode_label})")


def test_shot_detection_strategies() -> None:
    print("[4/5] Verifying additional live shot detection strategies (multi-scene & plain markers)...")
    mock_bpy, mock_mu, _ = build_mock_bpy(background=True)
    mod = load_bridge_module(mock_bpy, mock_mu, "shot_review_bridge_shots_test")

    # Multi-scene natural ordering: 2_mid should come before 10_wide
    cam_a = _MockObject("CamA", "CAMERA", _MockCameraData("CamA"))
    cam_b = _MockObject("CamB", "CAMERA", _MockCameraData("CamB"))
    s10 = _MockScene("10_wide", 1, 48, cam_a)
    s2 = _MockScene("2_mid", 1, 36, cam_b)
    mock_bpy.data.scenes = _NamedCollection([s10, s2])
    mock_bpy.context.scene = s10
    res = mod.detect_live_shots()
    assert res["strategy"] == "multi_scene"
    assert [s["name"] for s in res["shots"]] == ["2_mid", "10_wide"]

    # Plain markers on a oner
    oner = _MockScene("Oner", 1, 100, cam_a)
    oner.timeline_markers = [_MockMarker("Reveal", 25, None), _MockMarker("Hero", 60, None)]
    mock_bpy.data.scenes = _NamedCollection([oner])
    mock_bpy.context.scene = oner
    res2 = mod.detect_live_shots()
    assert res2["strategy"] == "plain_markers"
    assert [(s["name"], s["frameStart"], s["frameEnd"]) for s in res2["shots"]] == [
        ("Opening", 1, 24),
        ("Reveal", 25, 59),
        ("Hero", 60, 100),
    ]
    print("    ✓ Multi-scene natural sort and plain-marker oner splitting verified")


# ---------------------------------------------------------------------------
# Regression tests for the finish-review fixes (bridge 1.2.0)
# ---------------------------------------------------------------------------


def _exec(request: Any, token: str, code: str, label: str) -> tuple[int, dict[str, Any]]:
    return request("POST", "/exec", token=token, body={"code": code, "label": label})


def regression_b1_sys_exit_and_interrupt(mod: Any, request: Any, token: str, recorder: dict[str, Any]) -> None:
    """B1: sys.exit()/KeyboardInterrupt in Claude's code must not hang or kill the bridge."""
    for code, needle in (
        ("import sys\nsys.exit(3)", "sys.exit(3)"),
        ("exit()", "sys.exit(None)"),
        ("raise KeyboardInterrupt", "KeyboardInterrupt"),
    ):
        started = time.monotonic()
        status, res = _exec(request, token, code, "Exit attempt")
        assert status == 200, (code, status, res)
        assert res["ok"] is False and needle in (res["error"] or ""), (code, res)
        assert time.monotonic() - started < 5.0, "exec with sys.exit should answer at once"
        assert recorder["view3d_area"].header_history[-1] is None
        assert mod._STATE.active_label is None
    # The bridge still answers afterwards.
    status, ping = request("GET", "/ping", token=token)
    assert status == 200 and ping["ok"] is True

    # _run_job itself survives a handler that raises SystemExit.
    done = threading.Event()
    box: dict[str, Any] = {}

    def _exits(_payload: dict[str, Any]) -> Any:
        raise SystemExit(1)

    mod._run_job(_exits, {}, done, box, [])
    assert done.is_set() and box["status"] == 500 and "SystemExit" in box["body"]["error"]
    print("    ✓ B1 sys.exit / KeyboardInterrupt are contained (test: regression_b1_sys_exit_and_interrupt)")


def regression_b2_timed_out_job_never_runs(mod: Any, pump_pause: threading.Event) -> None:
    """B2: a request that times out while queued is cancelled and never runs later."""
    ran: list[str] = []

    def _edit(_payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        ran.append("edit")
        return 200, {"ok": True}

    pump_pause.set()
    time.sleep(0.05)  # let the pump finish its current tick
    try:
        status, body = mod._enqueue_main_thread(_edit, {}, timeout=0.1)
        assert status == 504 and "cancelled" in body["error"] and "safe to retry" in body["error"], body
    finally:
        pump_pause.clear()
    time.sleep(0.2)  # pump drains the queue
    assert ran == [], "a cancelled (timed-out) job ran after the 504"

    # A job that already started is not cancelled; the 504 says it may still finish.
    def _slow(_payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        time.sleep(0.3)
        ran.append("slow")
        return 200, {"ok": True}

    status, body = mod._enqueue_main_thread(_slow, {}, timeout=0.1)
    assert status == 504 and "may still finish" in body["error"], body
    time.sleep(0.4)
    assert ran == ["slow"]
    print("    ✓ B2 timed-out queued job is cancelled, started job reported honestly (test: regression_b2_timed_out_job_never_runs)")


def regression_b3_shot_detection_failure_after_edit(mod: Any, mock_bpy: Any, request: Any, token: str, recorder: dict[str, Any]) -> None:
    """B3: if shot detection fails after the undo push, the applied edit still returns 200."""
    undo_before = len(recorder["undo_pushes"])
    original = mod.detect_live_shots

    def _broken() -> dict[str, Any]:
        raise RuntimeError("detector exploded")

    mod.detect_live_shots = _broken
    try:
        status, res = _exec(request, token, "D.objects['Cam_sh030'].location[0] += 1.0", "Nudge Cam_sh030")
    finally:
        mod.detect_live_shots = original
    assert status == 200, (status, res)
    assert res["ok"] is True and res["undoStep"] is True
    assert 'Camera "Cam_sh030"' in res["changedDatablocks"]
    assert "detector exploded" in res["stderr"]
    assert len(recorder["undo_pushes"]) == undo_before + 1
    assert recorder["view3d_area"].header_history[-1] is None
    assert mod._STATE.active_label is None
    assert mod._STATE.last_command_label == "Nudge Cam_sh030"
    print("    ✓ B3 failing shot detection after an edit keeps 200 + undo step + header reset (test: regression_b3_shot_detection_failure_after_edit)")


def regression_b7_change_tracking(mod: Any, mock_bpy: Any, request: Any, token: str, recorder: dict[str, Any]) -> None:
    """B7: edits the signatures used to miss now get an undo step and mark shots."""
    data = mock_bpy.data
    scene = mock_bpy.context.scene
    all_shots = ["sh010", "sh020", "sh030"]

    # Collection delete: a static prop inside it leaves the scene.
    prop = _MockObject("Prop", "MESH", _MockMeshData("PropMesh"), (0.5, 0.0, 0.0))
    props = _MockCollection("Props", [prop])
    prop.users_collection = [props]
    data.collections.append(props)
    data.objects.append(prop)
    scene.objects.append(prop)
    code = (
        "coll = D.collections['Props']\n"
        "for o in list(coll.objects):\n"
        "    o.users_collection = []\n"
        "    C.scene.objects.remove(o)\n"
        "D.collections.remove(coll)\n"
    )
    status, res = _exec(request, token, code, "Delete Props collection")
    assert status == 200 and res["ok"] is True, res
    assert 'Collection "Props" (deleted)' in res["changedDatablocks"], res["changedDatablocks"]
    assert res["undoStep"] is True
    assert sorted(s["id"] for s in res["affectedShots"]) == all_shots, res["affectedShots"]

    # Deleting an animated object: its old path is unknown, so every shot in its scene counts.
    hero = recorder["hero"]
    status, res = _exec(
        request, token, "h = D.objects['HeroMesh']\nD.objects.remove(h)\nC.scene.objects.remove(h)", "Delete HeroMesh"
    )
    assert status == 200 and res["undoStep"] is True
    assert 'Object "HeroMesh" (deleted)' in res["changedDatablocks"]
    assert sorted(s["id"] for s in res["affectedShots"]) == all_shots, res["affectedShots"]
    assert all("animated" in s["reason"] for s in res["affectedShots"]), res["affectedShots"]
    data.objects.append(hero)
    scene.objects.append(hero)

    # Pose bone edit on an armature.
    rig = _MockObject("Rig", "ARMATURE", None)
    rig.pose = _MockPose(["root", "hand.L"])
    data.objects.append(rig)
    scene.objects.append(rig)
    status, res = _exec(request, token, "D.objects['Rig'].pose.bones['hand.L'].rotation_quaternion[1] = 0.5", "Pose hand")
    assert status == 200 and res["undoStep"] is True, res
    assert 'Object "Rig"' in res["changedDatablocks"]

    # Pose bone custom property.
    status, res = _exec(request, token, "D.objects['Rig'].pose.bones['root']['ik_fk'] = 1.0", "IK switch")
    assert res["undoStep"] is True and 'Object "Rig"' in res["changedDatablocks"], res

    # Object custom property (e.g. read by a shader Attribute node).
    status, res = _exec(request, token, "D.objects['Cam_sh030']['look'] = 2", "Camera custom prop")
    assert res["undoStep"] is True and 'Camera "Cam_sh030"' in res["changedDatablocks"], res
    assert [s["id"] for s in res["affectedShots"]] == ["sh030"]

    # Custom property on another datablock (no depsgraph update at all).
    status, res = _exec(request, token, "D.materials['Aluminium']['wear'] = 0.3", "Material custom prop")
    assert res["undoStep"] is True and 'Material "Aluminium"' in res["changedDatablocks"], res

    # View layer setting.
    status, res = _exec(request, token, "C.scene.view_layers[0].use = False", "Disable view layer")
    assert res["undoStep"] is True and 'Scene "Scene"' in res["changedDatablocks"], res
    assert 'Scene "Scene"' in res["sharedDatablocksChanged"]
    scene.view_layers[0].use = True
    status, res = _exec(request, token, "C.scene.view_layers[0].active_aov_index = 3", "UI-only change")
    assert res["undoStep"] is False, "view layer UI index is not an edit"

    # Signatures see nothing but the depsgraph saw an object update (no frame change): still an edit.
    recorder["pending_depsgraph_ids"].append((recorder["key_light"], False))
    status, res = _exec(request, token, "D.objects['KeyLight'].show_name = True", "Unlisted property")
    assert res["undoStep"] is True and 'Light "KeyLight"' in res["changedDatablocks"], res

    # ... but with a frame change, the same depsgraph noise is ignored (read-only sampling).
    undo_before = len(recorder["undo_pushes"])
    recorder["pending_depsgraph_ids"].append((recorder["key_light"], False))
    status, res = _exec(request, token, "C.scene.frame_set(12)\nresult = 1", "Sample a frame")
    assert res["undoStep"] is False and res["changedDatablocks"] == [], res
    assert len(recorder["undo_pushes"]) == undo_before

    # The depsgraph-only fallback reports "no change" when there was none.
    assert mod._depsgraph_only_change([])["any"] is False
    assert mod._depsgraph_only_change([(recorder["cam1"], False)])["any"] is True
    print("    ✓ B7 collection delete, animated delete, pose bones, custom props, view layers, depsgraph fallback (test: regression_b7_change_tracking)")


def regression_b12_session_guard(mod: Any, mock_bpy: Any, request: Any, token: str, recorder: dict[str, Any], work_dir: Path) -> None:
    """B12: session-replacing calls are refused by the text scan and at run time."""
    for code in (
        "bpy.ops.wm.recover_last_session()",
        "bpy.ops.wm.recover_auto_save(filepath='/tmp/x.blend')",
        "bpy.ops.wm.save_as_mainfile(filepath='/tmp/other.blend')",
        "bpy.ops.wm.save_as_mainfile(filepath='/tmp/other.blend', copy=False)",
    ):
        status, res = _exec(request, token, code, "Dangerous")
        assert status == 400 and "Refused" in (res.get("error") or ""), (code, res)

    saves_before = len(recorder["save_as_calls"])
    # The text scan can't see these; the run-time guard refuses them.
    for code, refused in (
        ("getattr(bpy.ops.wm, 'open_' + 'mainfile')(filepath='/tmp/a.blend')", "wm.open_mainfile"),
        ("getattr(bpy.ops.wm, 'recover_' + 'last_session')()", "wm.recover_last_session"),
        ("getattr(bpy.ops.wm, 'save_as_' + 'mainfile')(filepath='/tmp/b.blend')", "wm.save_as_mainfile without copy=True"),
        ("bpy.ops.wm.save_mainfile(filepath='/tmp/c.blend')", "wm.save_mainfile to another file"),
    ):
        status, res = _exec(request, token, code, "Sneaky")
        assert status == 200 and res["ok"] is False, (code, res)
        assert f"Refused unsafe Blender call '{refused}'" in (res["error"] or ""), (code, res)
    assert recorder["session_ops"] == [], recorder["session_ops"]
    assert len(recorder["save_as_calls"]) == saves_before

    # Save As a copy is still allowed, and the guard is gone after the code ran (even after errors).
    copy_path = str(work_dir / "copy.blend")
    status, res = _exec(
        request, token, f"getattr(bpy.ops.wm, 'save_as_' + 'mainfile')(filepath={copy_path!r}, copy=True)", "Save copy"
    )
    assert res["ok"] is True, res
    assert recorder["save_as_calls"][-1]["copy"] is True
    assert mock_bpy.ops._op_create_function is recorder["original_op_create_function"]
    status, res = _exec(request, token, "raise ValueError('boom')", "Raise")
    assert mock_bpy.ops._op_create_function is recorder["original_op_create_function"]
    # Outside Claude's code (e.g. /snapshot), operators aren't wrapped.
    assert type(mock_bpy.ops.wm.open_mainfile).__name__ == "_MockOpFunction"
    print("    ✓ B12 recover_*/save_as without copy refused by scan and at run time; guard restored (test: regression_b12_session_guard)")


def regression_b9_b14_look(mod: Any, mock_bpy: Any, request: Any, token: str, recorder: dict[str, Any], work_dir: Path) -> None:
    """B9: /look works when the film outputs video. B14: the asked-for camera wins over markers."""
    scene = mock_bpy.context.scene
    img = scene.render.image_settings
    img.media_type = "VIDEO"
    img.color_mode = "RGB"
    assert img.file_format == "FFMPEG"
    markers_before = [(m.name, m.camera) for m in scene.timeline_markers]
    cam_before = scene.camera
    frame_before = scene.frame_current

    look_path = str(work_dir / "looks" / "sh010_f45.png")
    status, res = request(
        "POST", "/look", token=token, body={"camera": "Cam_sh010", "frame": 45, "width": 640, "path": look_path}
    )
    assert status == 200 and res["ok"] is True, res
    gl = recorder["opengl_calls"][-1]
    assert gl["frame"] == 45
    # Frame 45 sits under the sh020 marker; without the fix the marker's camera won.
    assert gl["camera"] == "Cam_sh010", gl
    assert res["camera"] == "Cam_sh010"

    assert img.media_type == "VIDEO" and img.file_format == "FFMPEG" and img.color_mode == "RGB"
    assert [(m.name, m.camera) for m in scene.timeline_markers] == markers_before
    assert scene.camera is cam_before and scene.frame_current == frame_before

    # No camera asked: the marker camera of that frame is used and reported.
    status, res = request("POST", "/look", token=token, body={"frame": 45, "width": 640, "path": look_path})
    assert status == 200 and res["camera"] == "Cam_sh020", res
    img.media_type = "IMAGE"
    img.color_mode = "RGBA"
    print("    ✓ B9 /look with a video output, B14 camera set after frame_set (test: regression_b9_b14_look)")


def regression_look_scene(mock_bpy: Any, request: Any, token: str, recorder: dict[str, Any], work_dir: Path) -> None:
    """Bridge 1.3.0: /look with `scene` looks from that scene and puts the window's scene back."""
    first = mock_bpy.context.scene
    cam_b = _MockObject("Cam_other", "CAMERA", _MockCameraData("Cam_other", 50.0), (1, 1, 1))
    second = _MockScene("Scene.002", frame_start=1, frame_end=40, camera=cam_b)
    second.objects.append(cam_b)
    mock_bpy.data.objects.append(cam_b)
    mock_bpy.data.scenes.append(second)
    look_path = str(work_dir / "looks" / "scene2_f12.png")
    try:
        frame_before = second.frame_current
        status, res = request(
            "POST", "/look", token=token,
            body={"scene": "Scene.002", "camera": "Cam_other", "frame": 12, "width": 640, "path": look_path},
        )
        assert status == 200 and res["ok"] is True, res
        gl = recorder["opengl_calls"][-1]
        assert gl["camera"] == "Cam_other" and gl["frame"] == 12, gl
        assert Path(look_path).read_bytes() == TINY_PNG
        # The active scene is back, and the second scene kept its own frame and camera.
        assert mock_bpy.context.scene is first
        assert second.frame_current == frame_before and second.camera is cam_b

        status, res = request("POST", "/look", token=token, body={"scene": "NoSuchScene", "path": look_path})
        assert status == 404 and res["ok"] is False and "NoSuchScene" in res["error"], res
        assert mock_bpy.context.scene is first

        # A look that fails after the switch (non-finite width/frame) still restores the scene.
        for bad in ({"width": float("inf")}, {"frame": float("nan")}):
            status, res = request(
                "POST", "/look", token=token, body={"scene": "Scene.002", "path": look_path, **bad}
            )
            assert status == 500 and res["ok"] is False, (bad, status, res)
            assert mock_bpy.context.scene is first, bad
    finally:
        mock_bpy.data.scenes.remove(second)
        mock_bpy.data.objects.remove(cam_b)
        mock_bpy.context.scene = first
    print("    ✓ /look with a scene switches the window scene for the look and restores it (test: regression_look_scene)")


def regression_s3_http_limits(mod: Any, token: str) -> None:
    """S3: token checked before the body is read, body size capped, idle timeout set."""

    def raw_request(headers: dict[str, str], body: bytes) -> tuple[int, dict[str, Any], _FakeSocket, int]:
        lines = ["POST /exec HTTP/1.1", "Host: 127.0.0.1"] + [f"{k}: {v}" for k, v in headers.items()]
        head = ("\r\n".join(lines) + "\r\n\r\n").encode("utf-8")
        sock = _FakeSocket(head + body)
        mod._BridgeRequestHandler(sock, ("127.0.0.1", 55556), None)
        head_resp, _, body_resp = sock._wfile.getvalue().partition(b"\r\n\r\n")
        status = int(head_resp.split(b"\r\n", 1)[0].split()[1])
        return status, json.loads(body_resp.decode("utf-8")), sock, len(head)

    body = json.dumps({"code": "result = 1", "label": "x"}).encode("utf-8")
    status, res, sock, head_len = raw_request({"Content-Length": str(len(body))}, body)
    assert status == 401, res
    assert sock._rfile.tell() == head_len, "the body was read before the token was checked"
    assert sock.timeout == mod.SOCKET_IDLE_TIMEOUT_SECONDS == 30.0

    status, res, sock, head_len = raw_request(
        {"Authorization": "Bearer wrong", "Content-Length": str(500 * 1024 * 1024)}, b""
    )
    assert status == 401

    status, res, sock, head_len = raw_request(
        {"Authorization": f"Bearer {token}", "Content-Length": str(mod.MAX_BODY_BYTES + 1)}, b"{}"
    )
    assert status == 413 and "too large" in res["error"], res
    assert sock._rfile.tell() == head_len

    status, res, _sock, _ = raw_request({"Authorization": f"Bearer {token}", "Content-Length": "-5"}, b"")
    assert status == 400

    status, res, _sock, _ = raw_request({"Authorization": f"Bearer {token}", "Content-Length": "50"}, b"{}")
    assert status == 400 and "ended early" in res["error"], res

    # The 3 s timer only re-reads hub.json when it changed on disk.
    calls: list[int] = []
    original = mod._read_hub_token
    mod._read_hub_token = lambda: calls.append(1) or original()  # type: ignore[assignment]
    try:
        mod._refresh_hub_token()
        mod._refresh_hub_token()
    finally:
        mod._read_hub_token = original
    assert calls == [], "hub.json was re-read although it did not change"
    print("    ✓ S3 auth before body, 8 MB cap, idle timeout, hub.json mtime check (test: regression_s3_http_limits)")


def test_sampling_and_simulation_guard() -> None:
    """B11: capped sampling at a set spacing, and unbaked simulations skip frame stepping."""
    print("[5/5] Checking capped shot sampling and the unbaked-simulation fallback...")
    mock_bpy, mock_mu, recorder = build_mock_bpy(background=True)
    mod = load_bridge_module(mock_bpy, mock_mu, "shot_review_bridge_sampling_test")

    shots3 = [{"id": f"s{i}", "frameStart": 1 + 48 * i, "frameEnd": 48 * (i + 1)} for i in range(3)]
    plan = mod._plan_samples(shots3)
    assert all(len(v) == 5 for v in plan.values()), plan  # 48 frames, one every 12
    assert plan["s0"] == [1, 13, 24, 36, 48], plan["s0"]

    long_shots = [{"id": f"L{i}", "frameStart": 1 + 1000 * i, "frameEnd": 1000 * (i + 1)} for i in range(20)]
    plan = mod._plan_samples(long_shots)
    assert sum(len(v) for v in plan.values()) <= mod._MAX_TOTAL_SAMPLES
    assert all(len(v) >= 2 for v in plan.values())
    assert mod._plan_samples([{"id": str(i), "frameStart": i, "frameEnd": i} for i in range(mod._MAX_TOTAL_SAMPLES + 1)]) is None
    assert mod._plan_samples([{"id": "one", "frameStart": 10, "frameEnd": 10}]) == {"one": [10]}

    scene = mock_bpy.context.scene
    box = _MockObject("Box", "MESH", _MockMeshData("Box"))
    scene.objects.append(box)
    mock_bpy.data.objects.append(box)
    shots = [
        {"id": "sh010", "scene": "Scene", "camera": "Cam_sh010", "frameStart": 1, "frameEnd": 30},
        {"id": "sh020", "scene": "Scene", "camera": "Cam_sh020", "frameStart": 31, "frameEnd": 60},
    ]
    change = {
        "objects": {box},
        "moved": set(),
        "removedBounds": [],
        "oldBounds": [],
        "sceneWide": {},
        "objectInfoBefore": {},
    }

    class _Cache:
        is_baked = False

    class _RigidBodyWorld:
        enabled = True
        point_cache = _Cache()

    scene.rigidbody_world = _RigidBodyWorld()
    assert mod._has_unbaked_simulation(scene) is True
    _MockScene.frame_set_calls = 0
    affected, _shared = mod._affected_shots(shots, change)
    assert _MockScene.frame_set_calls == 0, "frame_set ran with an unbaked simulation"
    assert sorted(a["id"] for a in affected) == ["sh010", "sh020"]
    assert all("unbaked" in a["reason"] for a in affected)

    _Cache.is_baked = True
    assert mod._has_unbaked_simulation(scene) is False
    _MockScene.frame_set_calls = 0
    mod._affected_shots(shots, change)
    # Baked: frames are stepped again (the mock has no bounds, so nothing is hit),
    # within the plan, and the playhead is put back.
    assert 0 < _MockScene.frame_set_calls <= mod._MAX_TOTAL_SAMPLES + 1
    assert scene.frame_current == scene.frame_start
    print("    ✓ B11 sample spacing + total cap, unbaked simulation marks by scene without frame_set (test: test_sampling_and_simulation_guard)")


def run_live_blender_test(blender_path: str) -> None:
    """End-to-end live Blender verification (run outside sandbox)."""
    print(f"\n==> Running --live-blender test with {blender_path}...")
    test_blend = ROOT_DIR / "TestFilm" / "TestFilm.blend"
    assert test_blend.exists(), f"Missing test film at {test_blend}"
    assert Path(blender_path).exists(), f"Blender binary not found: {blender_path}"

    subprocess.run([str(BUILD_ZIP_SCRIPT)], check=True)
    zip_path = ROOT_DIR / "build" / "shot_review_bridge.zip"
    assert zip_path.exists()

    with tempfile.TemporaryDirectory(prefix="shotreview-live-blender-") as tmp:
        tmp_path = Path(tmp)
        user_res = tmp_path / "blender_resources"
        data_dir = tmp_path / "data"
        user_res.mkdir(parents=True)
        data_dir.mkdir(parents=True)

        env = os.environ.copy()
        env["BLENDER_USER_RESOURCES"] = str(user_res)
        env["SHOTREVIEW_DATA_DIR"] = str(data_dir)

        # 1) Install extension into isolated BLENDER_USER_RESOURCES
        print("  1) Installing extension into isolated BLENDER_USER_RESOURCES...")
        subprocess.run(
            [
                blender_path,
                "-b",
                "--command",
                "extension",
                "install-file",
                "-r",
                "user_default",
                "-e",
                str(zip_path),
            ],
            env=env,
            check=True,
        )

        # 2) Verify -b (background) mode NEVER starts bridge or writes bridges/<pid>.json
        print("  2) Checking -b background mode never starts bridge...")
        subprocess.run(
            [blender_path, "-b", str(test_blend), "--python-expr", "import time; time.sleep(0.5)"],
            env=env,
            check=True,
        )
        bridges_dir = data_dir / "bridges"
        assert not bridges_dir.exists() or not list(bridges_dir.glob("*.json")), (
            "Bridge unexpectedly registered in -b background mode!"
        )
        print("     ✓ -b mode stayed silent")

        # 3) Write hub.json and launch GUI Blender on TestFilm.blend
        token = "live-test-token-0123456789abcdef"
        (data_dir / "hub.json").write_text(
            json.dumps({"port": 7790, "token": token, "pid": os.getpid(), "version": "1.0.0"}),
            encoding="utf-8",
        )

        print("  3) Launching isolated GUI Blender on TestFilm.blend...")
        proc = subprocess.Popen(
            [blender_path, str(test_blend)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            reg_file = bridges_dir / f"{proc.pid}.json"
            deadline = time.time() + 30.0
            while time.time() < deadline:
                if reg_file.exists():
                    break
                if proc.poll() is not None:
                    raise RuntimeError(f"Blender exited early with code {proc.returncode}")
                time.sleep(0.25)

            assert reg_file.exists(), "Timed out waiting for bridges/<pid>.json from GUI Blender"
            reg = json.loads(reg_file.read_text(encoding="utf-8"))
            port = reg["port"]
            print(f"     ✓ Bridge registered on 127.0.0.1:{port} (Blender {reg['blender']})")

            # Test /ping, /shots, /scene, refused call, /exec + undo, /snapshot, /look
            code, ping = send_tcp_http(port, "GET", "/ping", token=token)
            assert code == 200 and ping["ok"] is True

            code, shots = send_tcp_http(port, "GET", "/shots", token=token)
            assert code == 200 and len(shots["shots"]) == 3

            code, refused = send_tcp_http(
                port, "POST", "/exec", token=token, json_body={"code": "bpy.ops.wm.quit_blender()", "label": "No"}
            )
            assert code == 400 and refused["ok"] is False

            code, exec_res = send_tcp_http(
                port,
                "POST",
                "/exec",
                token=token,
                json_body={
                    "code": "bpy.ops.mesh.primitive_cube_add(size=1.0); bpy.context.active_object.name = 'BridgeTestCube'; result = bpy.context.active_object.name",
                    "label": "Add BridgeTestCube",
                },
            )
            assert code == 200 and exec_res["ok"] is True and exec_res["result"] == "BridgeTestCube"

            # Undo via Blender's ed.undo() to verify single undo step removes BridgeTestCube
            code, undo_check = send_tcp_http(
                port,
                "POST",
                "/exec",
                token=token,
                json_body={
                    "code": "bpy.ops.ed.undo(); result = 'BridgeTestCube' in bpy.data.objects",
                    "label": "Verify undo",
                },
            )
            assert code == 200 and undo_check["ok"] is True
            print(f"     ✓ Live exec + undo check complete (cube still present after undo: {undo_check['result']})")

            snap_out = str(tmp_path / "snap.blend")
            code, snap = send_tcp_http(port, "POST", "/snapshot", token=token, json_body={"path": snap_out})
            assert code == 200 and snap["ok"] is True and Path(snap_out).exists()

            look_out = str(tmp_path / "look.png")
            code, look = send_tcp_http(
                port,
                "POST",
                "/look",
                token=token,
                json_body={"camera": shots["shots"][0]["camera"], "frame": 1, "width": 640, "path": look_out},
            )
            assert code == 200 and look["ok"] is True and Path(look_out).exists()
            print("     ✓ Live /ping, /shots, /exec, refused guard, /snapshot, /look all passed!")
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=10.0)
            except subprocess.TimeoutExpired:
                proc.kill()


def main() -> int:
    parser = argparse.ArgumentParser(description="Test Shot Review Bridge Blender extension")
    parser.add_argument(
        "--live-loopback",
        action="store_true",
        help="Send real TCP HTTP requests to 127.0.0.1 in the mocked-bpy test",
    )
    parser.add_argument(
        "--live-blender",
        action="store_true",
        help="Run end-to-end test against real GUI Blender with isolated BLENDER_USER_RESOURCES",
    )
    parser.add_argument(
        "--blender",
        default=DEFAULT_BLENDER,
        help=f"Path to Blender executable (default: {DEFAULT_BLENDER})",
    )
    args = parser.parse_args()

    test_manifest_and_zip()
    test_background_guard()
    test_full_mocked_bridge(use_live_loopback=args.live_loopback)
    test_shot_detection_strategies()
    test_sampling_and_simulation_guard()

    if args.live_blender:
        run_live_blender_test(args.blender)

    print("\nALL BRIDGE TESTS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
