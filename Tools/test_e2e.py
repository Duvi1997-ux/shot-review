#!/usr/bin/env python3
"""End-to-end verification harness for Shot Review (Milestone M8).

Default (sandbox-safe) mode:
  1. SwiftPM unit & integration tests (`swift test --package-path App --disable-sandbox`)
  2. MCP stdio + shell mode harness (`Tools/test_mcp.py`)
  3. Blender Bridge manifest, archive & protocol harness (`Tools/test_bridge.py`)
  4. Bundle layout & `codesign --verify --deep --strict` on `build/Shot Review.app`

Pass `--live` (outside the sandbox) to additionally run live Blender checks:
  - Isolated `BLENDER_USER_RESOURCES="$PWD/.blender-test"`
  - `Tools/make_test_film.py` -> `TestFilm/TestFilm.blend`
  - `Tools/detect_shots.py` on `TestFilm/TestFilm.blend` (asserts 3 shots, 24/1.001 fps)
  - Preview & Final frame renders via `Tools/render_shot.py`
  - `Tools/test_bridge.py --live-blender`
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
APP_BUNDLE = ROOT_DIR / "build" / "Shot Review.app"
DEFAULT_BLENDER = Path("/Applications/Blender.app/Contents/MacOS/Blender")


def run_step(title: str, cmd: list[str], env: dict[str, str] | None = None, cwd: Path = ROOT_DIR) -> None:
    print(f"\n==> {title}")
    print(f"    $ {' '.join(cmd)}")
    res = subprocess.run(cmd, cwd=str(cwd), env=env, check=False)
    if res.returncode != 0:
        raise SystemExit(f"FAILED ({res.returncode}): {title}")
    print(f"    [PASS] {title}")


def verify_app_bundle() -> None:
    print("\n==> Verifying build/Shot Review.app bundle & code signature")
    if not APP_BUNDLE.is_dir():
        raise SystemExit(
            f"FAILED: {APP_BUNDLE} does not exist. Run `./Tools/build_app.sh --release` first."
        )

    required_files = [
        APP_BUNDLE / "Contents" / "Info.plist",
        APP_BUNDLE / "Contents" / "MacOS" / "ShotReview",
        APP_BUNDLE / "Contents" / "MacOS" / "shotreview-mcp",
        APP_BUNDLE / "Contents" / "Resources" / "AppIcon.icns",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "detect_shots.py",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "render_shot.py",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "pack_for_render_pc.py",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "vendor" / "blender_asset_tracer-2.1.0-py3-none-any.whl",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "vendor" / "README.md",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "render-pc" / "Install Shot Review Jobs.cmd",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "render-pc" / "install-shotreview-jobs.ps1",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "render-pc" / "shotreview_render.js",
        APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "render-pc" / "shotreview_cleanup.js",
        APP_BUNDLE / "Contents" / "Resources" / "Skill" / "shot-review" / "SKILL.md",
        APP_BUNDLE / "Contents" / "Resources" / "shot_review_bridge.zip",
    ]
    missing = [str(p.relative_to(ROOT_DIR)) for p in required_files if not p.is_file()]
    if missing:
        raise SystemExit(f"FAILED: Missing bundled files: {', '.join(missing)}")

    # Only the four render PC install files belong in the app; nothing else from Tools/render-pc/
    # (one file there holds a private invite link).
    allowed_render_pc = {
        "Install Shot Review Jobs.cmd",
        "install-shotreview-jobs.ps1",
        "shotreview_render.js",
        "shotreview_cleanup.js",
    }
    bundled_render_pc = {p.name for p in (APP_BUNDLE / "Contents" / "Resources" / "Scripts" / "render-pc").iterdir()}
    extra = sorted(bundled_render_pc - allowed_render_pc)
    if extra:
        raise SystemExit(f"FAILED: Unexpected files bundled from Tools/render-pc: {', '.join(extra)}")
    for stray in (ROOT_DIR / "Tools" / "render-pc").iterdir():
        if stray.name in allowed_render_pc:
            continue
        found = [str(p) for p in APP_BUNDLE.rglob(stray.name)]
        if found:
            raise SystemExit(f"FAILED: {stray.name} must not be inside the app: {found}")

    run_step(
        "codesign --verify --deep --strict",
        ["codesign", "--verify", "--deep", "--strict", str(APP_BUNDLE)],
    )
    run_step(
        "plutil -lint Info.plist",
        ["plutil", "-lint", str(APP_BUNDLE / "Contents" / "Info.plist")],
    )
    # The render PC's Manager is plain http on the local network: allowed for local networking only.
    with (APP_BUNDLE / "Contents" / "Info.plist").open("rb") as f:
        info = plistlib.load(f)
    ats = info.get("NSAppTransportSecurity")
    if not isinstance(ats, dict) or ats.get("NSAllowsLocalNetworking") is not True:
        raise SystemExit("FAILED: Info.plist needs NSAppTransportSecurity > NSAllowsLocalNetworking = true")
    if "NSAllowsArbitraryLoads" in ats:
        raise SystemExit("FAILED: Info.plist must not set NSAllowsArbitraryLoads")
    expected_reason = "Shot Review connects to your render PC to send renders and bring frames back."
    if info.get("NSLocalNetworkUsageDescription") != expected_reason:
        raise SystemExit("FAILED: Info.plist needs NSLocalNetworkUsageDescription for the render PC")
    print("    [PASS] Info.plist allows local networking only (render PC)")
    print("    [PASS] App bundle layout and code signature verified")


def run_live_blender_checks(blender_bin: Path) -> None:
    if not blender_bin.is_file():
        raise SystemExit(f"FAILED: Blender executable not found at {blender_bin}")

    isolated_resources = ROOT_DIR / ".blender-test"
    isolated_resources.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["BLENDER_USER_RESOURCES"] = str(isolated_resources)
    env["TMPDIR"] = "/tmp"

    # 1. Generate TestFilm/TestFilm.blend
    run_step(
        "Generate TestFilm/TestFilm.blend",
        [
            str(blender_bin),
            "-b",
            "--factory-startup",
            "--python",
            str(ROOT_DIR / "Tools" / "make_test_film.py"),
        ],
        env=env,
    )
    test_blend = ROOT_DIR / "TestFilm" / "TestFilm.blend"
    if not test_blend.is_file():
        raise SystemExit(f"FAILED: {test_blend} was not created.")

    tmp_dir = Path(tempfile.mkdtemp(prefix="shotreview-e2e-live-"))
    try:
        # 2. Shot detection on TestFilm.blend
        detect_out = tmp_dir / "detected.json"
        run_step(
            "Detect shots on TestFilm/TestFilm.blend",
            [
                str(blender_bin),
                "-b",
                "--factory-startup",
                str(test_blend),
                "--python",
                str(ROOT_DIR / "Tools" / "detect_shots.py"),
                "--",
                str(detect_out),
            ],
            env=env,
        )
        detected = json.loads(detect_out.read_text(encoding="utf-8"))
        shot_names = [s["name"] for s in detected["shots"]]
        assert shot_names == ["sh010", "sh020", "sh030"], f"Unexpected shots: {shot_names}"
        assert detected["fps"] == 24 and abs(detected["fpsBase"] - 1.001) < 1e-4, f"Bad fps: {detected}"
        print(f"    ✓ Detected 3 shots ({', '.join(shot_names)}) at 24/1.001 fps")

        # 3. Preview render (2 frames of sh010)
        preview_dir = tmp_dir / "preview_sh010"
        preview_cfg = tmp_dir / "preview_cfg.json"
        sh010 = detected["shots"][0]
        preview_cfg.write_text(
            json.dumps(
                {
                    "mode": "preview",
                    "scene": sh010["scene"],
                    "camera": sh010["camera"],
                    "frameStart": sh010["frameStart"],
                    "frameEnd": sh010["frameStart"] + 1,
                    "outputDir": str(preview_dir),
                    "engine": "eevee",
                    "percent": 50,
                    "samples": 8,
                    "overrideSamples": None,
                }
            ),
            encoding="utf-8",
        )
        run_step(
            "Preview render 2 frames of sh010",
            [
                str(blender_bin),
                "-b",
                "--factory-startup",
                str(test_blend),
                "--python",
                str(ROOT_DIR / "Tools" / "render_shot.py"),
                "--",
                "--config",
                str(preview_cfg),
            ],
            env=env,
        )
        preview_pngs = sorted(preview_dir.glob("*.png"))
        assert len(preview_pngs) == 2, f"Expected 2 preview PNGs, got {len(preview_pngs)}"
        print(f"    ✓ Rendered {len(preview_pngs)} preview PNGs")

        # 4. Final render (2 frames of sh010 with low overrideSamples for test speed)
        final_dir = tmp_dir / "final_sh010"
        final_cfg = tmp_dir / "final_cfg.json"
        final_cfg.write_text(
            json.dumps(
                {
                    "mode": "final",
                    "scene": sh010["scene"],
                    "camera": sh010["camera"],
                    "frameStart": sh010["frameStart"],
                    "frameEnd": sh010["frameStart"] + 1,
                    "outputDir": str(final_dir),
                    "engine": "cycles",
                    "percent": 100,
                    "samples": 4,
                    "overrideSamples": 4,
                }
            ),
            encoding="utf-8",
        )
        run_step(
            "Final render 2 frames of sh010 (Cycles, 4 samples)",
            [
                str(blender_bin),
                "-b",
                "--factory-startup",
                str(test_blend),
                "--python",
                str(ROOT_DIR / "Tools" / "render_shot.py"),
                "--",
                "--config",
                str(final_cfg),
            ],
            env=env,
        )
        final_pngs = sorted(final_dir.glob("*.png"))
        assert len(final_pngs) == 2, f"Expected 2 final PNGs, got {len(final_pngs)}"
        print(f"    ✓ Rendered {len(final_pngs)} final 16-bit PNGs")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)

    # 5. Live GUI Blender Bridge test (isolated BLENDER_USER_RESOURCES)
    run_step(
        "Live Blender Bridge test",
        [sys.executable, str(ROOT_DIR / "Tools" / "test_bridge.py"), "--live-blender"],
        env=env,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Run the full Shot Review verification suite.")
    parser.add_argument(
        "--live",
        action="store_true",
        help="Also run real Blender test film generation, detection, preview/final renders, and live bridge test.",
    )
    parser.add_argument(
        "--blender",
        type=Path,
        default=DEFAULT_BLENDER,
        help="Path to Blender binary for --live checks.",
    )
    args = parser.parse_args()

    swift_env = os.environ.copy()
    swift_env["CLANG_MODULE_CACHE_PATH"] = swift_env.get("CLANG_MODULE_CACHE_PATH", "/tmp/shotreview-clang-cache")
    swift_env["SWIFTPM_MODULECACHE_OVERRIDE"] = swift_env.get("SWIFTPM_MODULECACHE_OVERRIDE", "/tmp/shotreview-swift-cache")
    swift_env["TMPDIR"] = "/tmp"
    Path(swift_env["CLANG_MODULE_CACHE_PATH"]).mkdir(parents=True, exist_ok=True)
    Path(swift_env["SWIFTPM_MODULECACHE_OVERRIDE"]).mkdir(parents=True, exist_ok=True)

    run_step(
        "SwiftPM test suite (ShotReviewCoreTests)",
        ["swift", "test", "--package-path", "App", "--disable-sandbox"],
        env=swift_env,
    )
    run_step(
        "MCP stdio + shell harness (Tools/test_mcp.py)",
        [sys.executable, str(ROOT_DIR / "Tools" / "test_mcp.py")],
    )
    run_step(
        "Blender Bridge harness (Tools/test_bridge.py)",
        [sys.executable, str(ROOT_DIR / "Tools" / "test_bridge.py")],
    )
    verify_app_bundle()

    if args.live:
        run_live_blender_checks(args.blender)

    print("\n========================================================")
    print("  ALL SHOT REVIEW E2E VERIFICATION CHECKS PASSED!")
    print("========================================================")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
