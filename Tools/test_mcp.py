#!/usr/bin/env python3
"""Scripted end-to-end test harness for the real built `shotreview-mcp` binary.

By default runs in sandbox-safe `--in-process-hub` mode using a temporary
`SHOTREVIEW_DATA_DIR`, exercising:
  - CLI `--version`
  - Stdio MCP JSON-RPC 2.0 (`initialize`, `notifications/initialized`, `ping`, `tools/list`)
  - `shot_status`, `shot_open`, `shot_film`, `shot_wait` (with inline MCP image),
    `shot_note_update`, `shot_ask`, timeout message on empty inbox
  - Shell mode (`shotreview-mcp call <tool> '<json>'`)

Pass `--live` to run protocol + `shot_status` + shell mode checks against a live Hub.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import uuid
import zlib
from datetime import datetime, timezone
from pathlib import Path

EXPECTED_TOOLS = {
    "shot_status",
    "shot_open",
    "shot_film",
    "shot_wait",
    "shot_notes",
    "shot_note_update",
    "shot_ask",
    "blender_scene",
    "blender_exec",
    "blender_look",
    "blender_save",
    "shot_preview",
    "shot_render",
    "shot_job",
}


def make_solid_png(width: int, height: int, rgb: tuple[int, int, int]) -> bytes:
    """Builds a minimal valid 8-bit RGB PNG using Python stdlib only."""
    r, g, b = rgb
    raw_row = b"\x00" + bytes([r, g, b]) * width
    raw = raw_row * height

    def chunk(tag: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


def create_minimal_blend(blend_path: Path, blender_bin: Path, resources_dir: Path) -> None:
    """Uses headless Blender to create a small 2-shot camera-marker .blend file."""
    py = f"""
import bpy
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.name = "Scene"
scene.frame_start = 1
scene.frame_end = 48
scene.render.fps = 24
scene.render.fps_base = 1.001
scene.render.resolution_x = 1280
scene.render.resolution_y = 720

for name, frame in [("sh010", 1), ("sh020", 25)]:
    cam_data = bpy.data.cameras.new(f"Cam_{{name}}")
    cam_obj = bpy.data.objects.new(f"Cam_{{name}}", cam_data)
    scene.collection.objects.link(cam_obj)
    marker = scene.timeline_markers.new(name, frame=frame)
    marker.camera = cam_obj

bpy.ops.wm.save_as_mainfile(filepath={str(blend_path)!r})
"""
    env = os.environ.copy()
    env["BLENDER_USER_RESOURCES"] = str(resources_dir)
    env["TMPDIR"] = "/tmp"
    res = subprocess.run(
        [str(blender_bin), "-b", "--factory-startup", "--python-expr", py],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0 or not blend_path.exists():
        raise RuntimeError(f"Failed creating test .blend:\n{res.stdout}\n{res.stderr}")


class MCPStdioClient:
    def __init__(self, cmd: list[str], env: dict[str, str]):
        self.proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            text=True,
            bufsize=1,
        )
        self._next_id = 1

    def send_notification(self, method: str, params: dict | None = None) -> None:
        payload: dict = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        assert self.proc.stdin is not None
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()

    def request(self, method: str, params: dict | None = None) -> dict:
        req_id = self._next_id
        self._next_id += 1
        payload: dict = {"jsonrpc": "2.0", "id": req_id, "method": method}
        if params is not None:
            payload["params"] = params
        assert self.proc.stdin is not None and self.proc.stdout is not None
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            stderr = self.proc.stderr.read() if self.proc.stderr else ""
            raise AssertionError(f"EOF from shotreview-mcp on {method}. stderr:\n{stderr}")
        resp = json.loads(line)
        assert resp.get("jsonrpc") == "2.0", f"Bad jsonrpc version: {resp}"
        assert resp.get("id") == req_id, f"Mismatched id (expected {req_id}): {resp}"
        return resp

    def call_tool(self, name: str, arguments: dict | None = None) -> dict:
        resp = self.request("tools/call", {"name": name, "arguments": arguments or {}})
        assert "error" not in resp or resp["error"] is None, f"RPC error on {name}: {resp}"
        result = resp["result"]
        assert not result.get("isError"), f"Tool {name} returned error: {result}"
        return result

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        stderr = self.proc.stderr.read() if self.proc.stderr else ""
        rc = self.proc.wait(timeout=15)
        assert rc == 0, f"shotreview-mcp exited with {rc}. stderr:\n{stderr}"


def run_protocol_handshake(client: MCPStdioClient) -> None:
    init_resp = client.request(
        "initialize",
        {
            "protocolVersion": "2025-03-26",
            "clientInfo": {"name": "test_mcp.py", "version": "1.0"},
        },
    )
    init_result = init_resp["result"]
    assert init_result["protocolVersion"] == "2025-03-26"
    assert init_result["serverInfo"]["name"] == "shot-review"
    assert init_result["serverInfo"]["version"] == "1.0.0"
    assert init_result["capabilities"]["tools"]["listChanged"] is False
    assert "shot_wait" in init_result["instructions"]

    client.send_notification("notifications/initialized")

    ping_resp = client.request("ping")
    assert ping_resp["result"] == {}

    list_resp = client.request("tools/list")
    tools = list_resp["result"]["tools"]
    names = {t["name"] for t in tools}
    assert len(tools) == 14, f"Expected 14 tools, got {len(tools)}"
    assert names == EXPECTED_TOOLS, f"Tool mismatch: {names ^ EXPECTED_TOOLS}"


def run_live_tests(binary: Path) -> None:
    print("==> Running --live MCP tests...")
    env = os.environ.copy()
    client = MCPStdioClient([str(binary)], env=env)
    try:
        run_protocol_handshake(client)
        status_res = client.call_tool("shot_status")
        status_json = json.loads(status_res["content"][0]["text"])
        assert status_json["ok"] is True
        print(f"    Live Hub status ok (port={status_json['port']}, films={len(status_json['films'])})")
    finally:
        client.close()

    shell = subprocess.run(
        [str(binary), "call", "shot_status", "{}"],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert shell.returncode == 0, f"Shell shot_status failed: {shell.stderr}"
    shell_json = json.loads(shell.stdout)
    assert shell_json["ok"] is True
    print("    Shell mode shot_status ok")


def seed_sandbox_film(data_dir: Path, film_dir: Path, blend_path: Path) -> tuple[str, str]:
    """Seeds a valid film.json + films.json on disk without needing Blender GPU init."""
    film_id = str(uuid.uuid4()).upper()
    sh010_id = str(uuid.uuid4()).upper()
    sh020_id = str(uuid.uuid4()).upper()
    now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    blend_path.write_bytes(b"BLENDER-test-stub")
    data_dir.mkdir(parents=True, exist_ok=True)
    film_data_dir = film_dir / ".shotreview" / blend_path.stem
    film_data_dir.mkdir(parents=True, exist_ok=True)

    film_obj = {
        "id": film_id,
        "name": blend_path.stem,
        "mainBlendPath": str(blend_path),
        "extraBlendFiles": [],
        "folder": str(film_dir),
        "fps": 24,
        "fpsBase": 1.001,
        "resolution": {"width": 1920, "height": 1080},
        "previewSettings": {"engine": "eevee", "percent": 50, "samples": 16},
        "renderWithUserAddons": False,
        "revision": 1,
        "shots": [
            {
                "id": sh010_id,
                "name": "sh010",
                "order": 0,
                "blendFile": blend_path.name,
                "scene": "Scene",
                "camera": "Cam_sh010",
                "frameStart": 1,
                "frameEnd": 24,
                "enabled": True,
                "previewRev": 1,
                "dirtyPreview": False,
                "dirtyFinal": True,
            },
            {
                "id": sh020_id,
                "name": "sh020",
                "order": 1,
                "blendFile": blend_path.name,
                "scene": "Scene",
                "camera": "Cam_sh020",
                "frameStart": 25,
                "frameEnd": 48,
                "enabled": True,
                "previewRev": 1,
                "dirtyPreview": False,
                "dirtyFinal": True,
            },
        ],
        "createdAt": now_iso,
        "updatedAt": now_iso,
    }
    (film_data_dir / "film.json").write_text(json.dumps(film_obj, indent=2))
    (data_dir / "films.json").write_text(
        json.dumps(
            [
                {
                    "id": film_id,
                    "name": blend_path.stem,
                    "mainBlendPath": str(blend_path),
                    "lastOpenedAt": now_iso,
                }
            ],
            indent=2,
        )
    )
    return film_id, sh010_id


def run_video_open_test(binary: Path, repo_root: Path) -> None:
    """`shot_open` with an exported film video and an inline map: kind video, sidecar written."""
    ffmpeg = shutil.which("ffmpeg") or next(
        (p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if Path(p).exists()), None
    )
    if ffmpeg is None:
        print("    [skip] shot_open for a video: ffmpeg not found (needed to make a tiny test movie)")
        return

    tmp_dir = Path(tempfile.mkdtemp(prefix="shotreview-mcp-video-"))
    try:
        film_dir = tmp_dir / "Films"
        film_dir.mkdir(parents=True)
        video = film_dir / "Voltik_test_v1.mp4"
        made = subprocess.run(
            [ffmpeg, "-y", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=red:s=64x48:r=24",
             "-frames:v", "12", "-pix_fmt", "yuv420p", str(video)],
            capture_output=True, text=True, check=False,
        )
        assert made.returncode == 0 and video.exists(), f"ffmpeg failed: {made.stderr}"
        blends = []
        for name in ("S4L.blend", "ONER_final.blend"):
            (film_dir / name).write_bytes(b"")
            blends.append(str(film_dir / name))

        env = os.environ.copy()
        env["SHOTREVIEW_DATA_DIR"] = str(tmp_dir / "AppSupport")
        env["SHOTREVIEW_SCRIPTS_DIR"] = str(repo_root / "Tools")
        env["SHOTREVIEW_NO_AUTOLAUNCH"] = "1"
        env["TMPDIR"] = "/tmp"

        movie_map = {
            "version": 1,
            "segments": [
                {"name": "S4L", "videoStart": 1, "videoEnd": 6,
                 "sources": [{"blend": blends[0], "scene": "Scene", "blendStart": 1}]},
                {"name": "ONER", "videoStart": 7, "videoEnd": 12,
                 "sources": [{"blend": blends[1], "blendStart": 400}]},
            ],
        }
        client = MCPStdioClient([str(binary), "--in-process-hub"], env=env)
        try:
            run_protocol_handshake(client)
            res = client.call_tool("shot_open", {"path": str(video), "map": movie_map})
            payload = json.loads(res["content"][0]["text"])
            assert payload["kind"] == "video", payload
            assert len(payload["segments"]) == 2, payload
            assert payload["mappingVerified"] is True, payload
            assert payload.get("queuedPreviewJobs") is None, payload
            sidecar = film_dir / "Voltik_test_v1.shotmap.json"
            assert sidecar.exists(), "shot_open did not write the .shotmap.json sidecar"
            assert json.loads(sidecar.read_text())["segments"][1]["name"] == "ONER"

            bad = client.request("tools/call", {"name": "shot_open", "arguments": {
                "path": str(video), "map": {"version": 1, "segments": []}}})
            assert bad["result"].get("isError") is True, bad
        finally:
            client.close()
        print("    [ok] shot_open for a video (kind video, 2 segments, sidecar written, bad map refused)")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def run_sandbox_tests(binary: Path, repo_root: Path, with_blender: bool = False) -> None:
    print("==> Running sandboxed --in-process-hub MCP tests...")

    # 1. --version check
    ver = subprocess.run([str(binary), "--version"], capture_output=True, text=True, check=False)
    assert ver.returncode == 0, f"--version failed: {ver.stderr}"
    assert ver.stdout.strip() == "shotreview-mcp 1.0.0", f"Unexpected version output: {ver.stdout!r}"
    print("    [ok] --version")

    run_video_open_test(binary, repo_root)

    tmp_dir = Path(tempfile.mkdtemp(prefix="shotreview-mcp-test-"))
    try:
        data_dir = tmp_dir / "AppSupport"
        film_dir = tmp_dir / "Film"
        film_dir.mkdir(parents=True)
        blend_path = film_dir / "MCPTestFilm.blend"

        env = os.environ.copy()
        env["SHOTREVIEW_DATA_DIR"] = str(data_dir)
        env["SHOTREVIEW_SCRIPTS_DIR"] = str(repo_root / "Tools")
        env["SHOTREVIEW_NO_AUTOLAUNCH"] = "1"
        env["TMPDIR"] = "/tmp"

        if with_blender:
            blender_bin = Path("/Applications/Blender.app/Contents/MacOS/Blender")
            assert blender_bin.exists(), f"Expected Blender at {blender_bin}"
            create_minimal_blend(blend_path, blender_bin, tmp_dir / "blender-res")
            seeded_film_id = None
            seeded_sh010_id = None
        else:
            seeded_film_id, seeded_sh010_id = seed_sandbox_film(data_dir, film_dir, blend_path)

        # 2. Stdio session 1: handshake + shot_status + shot_open/shot_film
        client1 = MCPStdioClient([str(binary), "--in-process-hub"], env=env)
        try:
            run_protocol_handshake(client1)
            print("    [ok] initialize, notifications/initialized, ping, tools/list (14 tools)")

            status_res = client1.call_tool("shot_status")
            status_json = json.loads(status_res["content"][0]["text"])
            assert status_json["ok"] is True
            assert status_json["version"] == "1.0.0"
            # The render PC key is always there (null when the hub has no render PC checker).
            assert "renderPC" in status_json, status_json
            print("    [ok] shot_status (has renderPC)")

            if with_blender:
                open_res = client1.call_tool("shot_open", {"path": str(blend_path)})
                open_json = json.loads(open_res["content"][0]["text"])
                film_id = open_json["filmId"]
                shots = open_json["shots"]
                assert len(shots) == 2, f"Expected 2 detected shots, got {len(shots)}"
                assert [s["name"] for s in shots] == ["sh010", "sh020"]
                assert len(open_json["queuedPreviewJobs"]) == 2
                sh010_id = shots[0]["id"]
                print("    [ok] shot_open (2 detected shots, 2 queued previews)")
            else:
                assert seeded_film_id is not None and seeded_sh010_id is not None
                film_id = seeded_film_id
                sh010_id = seeded_sh010_id

            film_res = client1.call_tool("shot_film", {"film": str(blend_path)})
            film_detail = json.loads(film_res["content"][0]["text"])
            assert film_detail["film"]["id"] == film_id
            assert len(film_detail["film"]["shots"]) == 2
            print("    [ok] shot_film")

            # A queued job says where it runs (this hub has no render PC lane, so it is this Mac).
            preview_res = client1.call_tool("shot_preview", {"film": film_id, "shots": ["sh010"]})
            preview_json = json.loads(preview_res["content"][0]["text"])
            assert len(preview_json["jobs"]) == 1, preview_json
            assert preview_json["jobs"][0]["renderedOn"] == "this-mac", preview_json
            print("    [ok] shot_preview job has renderedOn")
        finally:
            client1.close()

        # 3. Seed a sent note + composited PNG + pending inbox event on disk
        film_data_dir = film_dir / ".shotreview" / "MCPTestFilm"
        notes_img_dir = film_data_dir / "notes"
        notes_img_dir.mkdir(parents=True, exist_ok=True)

        note_id = str(uuid.uuid4()).upper()
        now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        png_bytes = make_solid_png(320, 180, (255, 163, 92))
        (notes_img_dir / f"{note_id}.png").write_bytes(png_bytes)
        (notes_img_dir / f"{note_id}-clean.png").write_bytes(png_bytes)

        note_obj = {
            "id": note_id,
            "shotId": sh010_id,
            "blendFrame": 12,
            "filmFrame": 11,
            "text": "Highlight on edge is too dim",
            "drawing": [
                {
                    "id": str(uuid.uuid4()).upper(),
                    "kind": "pin",
                    "points": [{"x": 0.5, "y": 0.5}],
                    "color": "accent",
                }
            ],
            "status": "sent",
            "madeOnRev": 1,
            "replies": [],
            "createdAt": now_iso,
            "sentAt": now_iso,
        }
        (film_data_dir / "notes.json").write_text(json.dumps([note_obj], indent=2))

        channel_obj = {
            "inbox": [
                {
                    "id": str(uuid.uuid4()).upper(),
                    "kind": "notesSent",
                    "filmId": film_id,
                    "noteIds": [note_id],
                    "createdAt": now_iso,
                }
            ],
            "questions": [],
        }
        (film_data_dir / "channel.json").write_text(json.dumps(channel_obj, indent=2))
        # The note above was written by hand, not by the hub. Dropping the hub's trust
        # record makes it treat this sandbox film as the user's own on next load
        # (first-run migration), instead of flagging the note as imported (S1).
        (data_dir / "trust.json").unlink(missing_ok=True)

        # 4. Stdio session 2: shot_wait (inline image) + shot_note_update + shot_ask + timeout
        client2 = MCPStdioClient([str(binary), "--in-process-hub"], env=env)
        try:
            wait_res = client2.call_tool("shot_wait", {"film": film_id, "seconds": 3})
            content = wait_res["content"]
            assert len(content) == 2, f"Expected text + image content, got {len(content)}"
            assert content[0]["type"] == "text"
            assert content[1]["type"] == "image"
            assert content[1]["mimeType"] in ("image/png", "image/jpeg")

            raw_img = base64.b64decode(content[1]["data"])
            assert raw_img.startswith(b"\x89PNG") or raw_img.startswith(b"\xff\xd8\xff")
            assert len(raw_img) <= 1_500_000

            wait_json = json.loads(content[0]["text"])
            assert wait_json["hasEvents"] is True
            assert len(wait_json["notes"]) == 1
            assert wait_json["notes"][0]["id"] == note_id
            assert wait_json["notes"][0]["status"] == "working"
            print("    [ok] shot_wait delivered note + inline MCP image")

            upd_res = client2.call_tool(
                "shot_note_update",
                {
                    "note": note_id,
                    "status": "fixed",
                    "reply": "Boosted key rim specular on sh010.",
                    "shots_touched": ["sh010"],
                },
            )
            upd_json = json.loads(upd_res["content"][0]["text"])
            assert upd_json["status"] == "fixed"

            saved_film = json.loads((film_data_dir / "film.json").read_text())
            sh010_saved = next(s for s in saved_film["shots"] if s["name"] == "sh010")
            assert sh010_saved["dirtyPreview"] is True
            assert sh010_saved["dirtyFinal"] is True
            print("    [ok] shot_note_update persisted fixed status & dirty flags")

            ask_res = client2.call_tool(
                "shot_ask",
                {
                    "film": film_id,
                    "question": "Keep the rim warm or neutral?",
                    "options": [{"label": "Warm"}, {"label": "Neutral"}],
                },
            )
            ask_json = json.loads(ask_res["content"][0]["text"])
            assert len(ask_json["options"]) == 2
            print("    [ok] shot_ask")

            timeout_res = client2.call_tool("shot_wait", {"film": film_id, "seconds": 1})
            timeout_json = json.loads(timeout_res["content"][0]["text"])
            assert timeout_json["hasEvents"] is False
            assert timeout_json["message"] == "Nothing from Duvan yet; call shot_wait again."
            print("    [ok] shot_wait empty timeout message")
        finally:
            client2.close()

        # 5. Shell mode tests
        shell_status = subprocess.run(
            [str(binary), "--in-process-hub", "call", "shot_status", "{}"],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        assert shell_status.returncode == 0, f"Shell shot_status failed: {shell_status.stderr}"
        shell_status_json = json.loads(shell_status.stdout)
        assert shell_status_json["ok"] is True
        assert len(shell_status_json["films"]) == 1
        print("    [ok] shell mode: call shot_status '{}'")

        shell_notes = subprocess.run(
            [str(binary), "--in-process-hub", "call", "shot_notes", json.dumps({"film": film_id})],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        assert shell_notes.returncode == 0, f"Shell shot_notes failed: {shell_notes.stderr}"
        shell_notes_json = json.loads(shell_notes.stdout)
        assert len(shell_notes_json["notes"]) == 1
        assert len(shell_notes_json.get("mcpImages", [])) == 1
        print("    [ok] shell mode: call shot_notes (with mcpImages metadata)")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Test the built shotreview-mcp binary.")
    parser.add_argument("--live", action="store_true", help="Test against a live running Shot Review Hub.")
    parser.add_argument("--with-blender", action="store_true", help="Create a real .blend and run Blender shot detection.")
    parser.add_argument("--binary", type=Path, default=None, help="Path to shotreview-mcp executable.")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    binary = args.binary or (repo_root / "build" / "Shot Review.app" / "Contents" / "MacOS" / "shotreview-mcp")
    if not binary.exists():
        print(f"error: shotreview-mcp binary not found at {binary}. Run ./Tools/build_app.sh first.", file=sys.stderr)
        return 1

    if args.live:
        run_live_tests(binary)
    else:
        run_sandbox_tests(binary, repo_root, with_blender=args.with_blender)

    print("==> All shotreview-mcp checks passed!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
