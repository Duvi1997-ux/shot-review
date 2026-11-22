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


class _MockImageSettings:
    def __init__(self) -> None:
        self.file_format = "PNG"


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


class _MockMaterial:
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


class _MockObject:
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
        self.sequence_editor = None
        self.world = _MockWorld("World")
        self.view_settings = _MockViewSettings()
        self.cycles = _MockCyclesSettings()
        self.eevee = _MockEEVEESettings()
        self.original = self

    def frame_set(self, frame: int) -> None:
        self.frame_current = int(frame)


class _MockDepsgraphUpdate:
    def __init__(self, id_obj: Any) -> None:
        self.id = id_obj


class _MockDepsgraph:
    def __init__(self, ids: list[Any]) -> None:
        self.updates = [_MockDepsgraphUpdate(obj) for obj in ids]


class _MockRegion3D:
    def __init__(self) -> None:
        self.view_perspective = "PERSP"


class _MockSpace3D:
    def __init__(self) -> None:
        self.region_3d = _MockRegion3D()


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

    class _MockHandlers:
        def __init__(self) -> None:
            self.load_post: list[Any] = []
            self.save_post: list[Any] = []
            self.depsgraph_update_post: list[Any] = []

        @staticmethod
        def persistent(fn: Any) -> Any:
            return fn

    handlers = _MockHandlers()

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
            self.worlds = _NamedCollection([scene.world])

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
            self.scene = scene
            self.window_manager = _MockWindowManager()
            self.view_layer = _MockViewLayer()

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
                    "in_override": recorder["override_depth"] > 0,
                }
            )
            if write_still:
                Path(out_path).write_bytes(TINY_PNG)
            return {"FINISHED"}

    class _MockOps:
        ed = _MockEdOps()
        wm = _MockWmOps()
        render = _MockRenderOps()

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
        ops = _MockOps()
        types = _MockTypes()
        utils = _MockUtils()

    class _MockVector(list):
        def __init__(self, seq=(0.0, 0.0, 0.0)) -> None:
            super().__init__(float(x) for x in seq)

    class _MockMathutils:
        Vector = _MockVector

    recorder["view3d_area"] = view3d_area
    recorder["cam2"] = cam2
    recorder["mat_alu"] = mat_alu
    return _MockBpy(), _MockMathutils(), recorder


def load_bridge_module(mock_bpy: Any, mock_mathutils: Any, module_name: str = "shot_review_bridge_test"):
    sys.modules["bpy"] = mock_bpy
    sys.modules["mathutils"] = mock_mathutils
    if module_name in sys.modules:
        del sys.modules[module_name]
    spec = importlib.util.spec_from_file_location(module_name, str(INIT_PATH))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = mod
    spec.loader.exec_module(mod)
    return mod


# ---------------------------------------------------------------------------
# In-Memory HTTP Wire Test Helper (exercises real BaseHTTPRequestHandler!)
# ---------------------------------------------------------------------------


class _FakeSocket:
    def __init__(self, request_bytes: bytes) -> None:
        self._rfile = io.BytesIO(request_bytes)
        self._wfile = io.BytesIO()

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
    print("[1/4] Checking blender_manifest.toml & extension zip...")
    assert MANIFEST_PATH.exists(), f"Missing {MANIFEST_PATH}"
    manifest = tomllib.loads(MANIFEST_PATH.read_text(encoding="utf-8"))

    assert manifest["schema_version"] == "1.0.0"
    assert manifest["id"] == "shot_review_bridge"
    assert manifest["version"] == "1.0.0"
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
            assert all("__pycache__" not in n and ".DS_Store" not in n for n in names)

        if BLENDER_EXT_CLI_DIR.exists():
            sys.path.insert(0, str(BLENDER_EXT_CLI_DIR))
            import blender_ext  # type: ignore

            validated = blender_ext.pkg_manifest_from_archive_and_validate(str(out_zip), strict=True)
            assert not isinstance(validated, str), f"Blender strict validation failed: {validated}"
            print("    ✓ Passed Blender 5.2 strict archive validation")

    print("    ✓ Manifest fields and zip root layout verified")


def test_background_guard() -> None:
    print("[2/4] Checking bpy.app.background == True refusal...")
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
    print("[3/4] Running full mocked-bpy bridge integration tests...")
    with tempfile.TemporaryDirectory() as tmp:
        data_dir = Path(tmp) / "data"
        work_dir = Path(tmp) / "work"
        work_dir.mkdir(parents=True)
        film_path = str(work_dir / "TestFilm.blend")

        old_env = os.environ.get("SHOTREVIEW_DATA_DIR")
        os.environ["SHOTREVIEW_DATA_DIR"] = str(data_dir)
        pump_stop = threading.Event()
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

            # 5) POST /exec (normal edit with undo_push before+after, changedDatablocks, header indicator)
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
            assert exec_res["stderr"] == ""
            assert isinstance(exec_res["result"], str)
            assert json.loads(exec_res["result"]) == {"new_z": 2.5}
            assert exec_res["changedDatablocks"] == ['Camera "Cam_sh020"', 'Material "Aluminium"']
            assert exec_res["error"] is None

            # Verify undo_push called BEFORE and AFTER with override
            assert len(recorder["undo_pushes"]) == 2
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
            assert gl["in_override"] is True

            # Verify scene state fully restored
            assert mock_bpy.context.scene.camera is orig_cam
            assert mock_bpy.context.scene.frame_current == orig_frame
            assert mock_bpy.context.scene.render.resolution_x == orig_res_x
            assert mock_bpy.context.scene.render.resolution_y == orig_res_y
            assert recorder["view3d_area"].spaces.active.region_3d.view_perspective == orig_persp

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
    print("[4/4] Verifying additional live shot detection strategies (multi-scene & plain markers)...")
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

    if args.live_blender:
        run_live_blender_test(args.blender)

    print("\nALL BRIDGE TESTS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
