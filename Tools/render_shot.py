#!/usr/bin/env python3
"""Render a single shot range in background Blender for Shot Review (SPEC §9).

Usage:
    Blender -b [--factory-startup] <file.blend> --python Tools/render_shot.py -- --config <config.json>

Config JSON schema:
    {
      "mode": "preview" | "final",
      "scene": "<scene name>",
      "camera": "<camera object name or null>",
      "frameStart": 1,
      "frameEnd": 48,
      "outputDir": "/abs/path/to/frames",
      "engine": "eevee" | "workbench" | "cycles",
      "percent": 50,
      "samples": 16,
      "overrideSamples": null,
      "expectBlender": "5.3.0"        (optional; refuse to run on a different major.minor)
    }

Optional flags: --output-dir <dir> replaces outputDir; --frames "3,5-10" renders only those frames.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Any

import bpy


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    raw = sys.argv if argv is None else argv
    if "--" in raw:
        script_args = raw[raw.index("--") + 1 :]
    else:
        script_args = []

    parser = argparse.ArgumentParser(description="Render a Shot Review shot in Blender.")
    parser.add_argument("--config", required=True, help="Path to JSON render configuration.")
    parser.add_argument("--output-dir", help="Replaces outputDir from the config.")
    parser.add_argument("--frames", help='Frames to render, e.g. "3,5-10,11".')
    return parser.parse_args(script_args)


def pick_gpu_backends(platform: str) -> list[str]:
    """Cycles compute backends to try, best first, for a sys.platform value."""
    if platform == "darwin":
        return ["METAL"]
    return ["OPTIX", "CUDA"]


def parse_frames(text: str) -> list[tuple[int, int]]:
    """Parse "3,5-10,11" into merged, sorted inclusive ranges: [(3, 3), (5, 11)]."""
    ranges: list[tuple[int, int]] = []
    for part in text.split(","):
        pieces = part.strip().split("-")
        if len(pieces) > 2 or not all(piece.strip().isdigit() for piece in pieces):
            raise ValueError(f"Bad frame list entry: {part.strip()!r}")
        first = int(pieces[0])
        last = int(pieces[-1])
        if last < first:
            raise ValueError(f"Frame range runs backwards: {part.strip()!r}")
        ranges.append((first, last))
    ranges.sort()
    merged: list[tuple[int, int]] = []
    for first, last in ranges:
        if merged and first <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(merged[-1][1], last))
        else:
            merged.append((first, last))
    return merged


def blender_version_problem(
    expected: str | None, actual: tuple[int, int, int]
) -> tuple[str | None, str | None]:
    """Compare the Blender the config expects with the running one: (error, warning)."""
    if not expected:
        return None, None
    want = tuple(int(part) for part in expected.split("."))
    want = want + (0,) * (3 - len(want))
    if want[:2] != tuple(actual[:2]):
        return (
            f"Render PC has Blender {actual[0]}.{actual[1]}, this Mac has {want[0]}.{want[1]}.",
            None,
        )
    if want[2] != actual[2]:
        return (
            None,
            f"Blender patch version differs: expected {expected}, running "
            f"{actual[0]}.{actual[1]}.{actual[2]}.",
        )
    return None, None


def devices_to_use(platform: str, backend: str, devices: list[tuple[str, str]]) -> list[str]:
    """Names of the (name, type) devices to turn on for `backend`.

    On the Mac every device Blender lists for Metal is used, as Shot Review always did (the CPU
    included). Elsewhere (the render PC) only devices of the backend type: the GPU alone.
    """
    if platform == "darwin":
        return [name for name, _ in devices]
    return [name for name, kind in devices if kind == backend]


def configure_cycles_gpu(scene: Any) -> bool:
    """Enable GPU rendering for Cycles (required under --factory-startup).

    Tries each backend for this platform and turns on the devices `devices_to_use` picks.
    Returns True on GPU, False after falling back to CPU.
    """
    try:
        prefs = bpy.context.preferences.addons["cycles"].preferences
        for backend in pick_gpu_backends(sys.platform):
            try:
                prefs.compute_device_type = backend
                prefs.get_devices()
            except Exception:
                continue
            listed = list(prefs.devices)
            wanted = set(devices_to_use(sys.platform, backend, [(d.name, d.type) for d in listed]))
            chosen = []
            for device in listed:
                device.use = device.name in wanted
                if device.use:
                    chosen.append(device.name)
            if chosen:
                scene.cycles.device = "GPU"
                print(f"[shotreview] Cycles device: {backend} ({', '.join(chosen)})", flush=True)
                return True
    except Exception as exc:  # pragma: no cover - defensive fallback
        print(f"[shotreview] Cycles GPU setup failed ({exc})", flush=True)
    print("[shotreview] warning: no GPU found, rendering on CPU", flush=True)
    return False


def available_render_engines(scene: Any) -> set[str]:
    """Read available render engine identifiers from Blender's RNA at runtime."""
    try:
        prop = scene.render.bl_rna.properties["engine"]
        return {item.identifier for item in prop.enum_items}
    except Exception:
        return set()


def resolve_preview_engine(requested: str, available: set[str]) -> str:
    """Resolve config['engine'] ('eevee' | 'workbench' | 'cycles') to a valid Blender engine ID."""
    normalized = (requested or "eevee").strip().lower()
    if normalized == "workbench":
        return "BLENDER_WORKBENCH"
    if normalized == "cycles":
        return "CYCLES"

    # EEVEE: Blender 5.2 uses BLENDER_EEVEE; Blender 4.2-4.5 used BLENDER_EEVEE_NEXT.
    if available:
        if "BLENDER_EEVEE" in available:
            return "BLENDER_EEVEE"
        if "BLENDER_EEVEE_NEXT" in available:
            return "BLENDER_EEVEE_NEXT"
    return "BLENDER_EEVEE"


def apply_eevee_samples(scene: Any, samples: int) -> None:
    eevee = getattr(scene, "eevee", None)
    if eevee is None:
        return
    if hasattr(eevee, "taa_render_samples"):
        eevee.taa_render_samples = samples
    if hasattr(eevee, "samples"):
        eevee.samples = samples


def resolve_scene(scene_name: str | None) -> Any:
    if scene_name:
        scene = bpy.data.scenes.get(scene_name)
        if scene is None:
            raise ValueError(f"Scene not found in .blend file: {scene_name!r}")
        return scene

    scene = getattr(bpy.context, "scene", None)
    if scene is not None:
        return scene

    if len(bpy.data.scenes) > 0:
        return bpy.data.scenes[0]
    raise ValueError("No scenes available in .blend file.")


def configure_camera(scene: Any, camera_name: str | None) -> None:
    if not camera_name:
        return
    cam_obj = bpy.data.objects.get(camera_name)
    if cam_obj is None:
        raise ValueError(f"Camera object not found in .blend file: {camera_name!r}")
    scene.camera = cam_obj

    # Clear marker camera bindings in memory (file is never saved) so timeline markers
    # cannot override an explicit shot camera (e.g. split shots or sequencer overrides).
    markers = getattr(scene, "timeline_markers", None)
    if markers is not None:
        for marker in markers:
            if getattr(marker, "camera", None) is not None and marker.camera != cam_obj:
                marker.camera = None


def configure_scene_for_render(config: dict[str, Any]) -> Any:
    mode = str(config.get("mode", "preview")).strip().lower()
    if mode not in ("preview", "final"):
        raise ValueError(f"Unsupported render mode: {mode!r}")

    scene = resolve_scene(config.get("scene"))
    window = getattr(bpy.context, "window", None)
    if window is not None:
        try:
            window.scene = scene
        except Exception:
            pass

    configure_camera(scene, config.get("camera"))

    frame_start = int(config["frameStart"])
    frame_end = int(config["frameEnd"])
    if frame_end < frame_start:
        frame_end = frame_start

    scene.frame_start = frame_start
    scene.frame_end = frame_end
    scene.frame_step = 1

    output_dir = os.path.abspath(str(config["outputDir"]))
    os.makedirs(output_dir, exist_ok=True)

    render = scene.render
    image_settings = render.image_settings
    # Blender 5: a film whose output is a video has media_type VIDEO, where PNG
    # isn't a valid file_format until media_type is IMAGE (the file is never saved).
    if getattr(image_settings, "media_type", "IMAGE") != "IMAGE":
        image_settings.media_type = "IMAGE"
    image_settings.file_format = "PNG"
    image_settings.color_mode = "RGB"
    render.filepath = os.path.join(output_dir, "####.png")
    render.use_file_extension = True

    if mode == "preview":
        available = available_render_engines(scene)
        engine_id = resolve_preview_engine(str(config.get("engine", "eevee")), available)
        render.engine = engine_id
        render.resolution_percentage = max(10, min(100, int(config.get("percent", 50))))

        samples = max(1, int(config.get("samples", 16)))
        if engine_id in ("BLENDER_EEVEE", "BLENDER_EEVEE_NEXT"):
            apply_eevee_samples(scene, samples)
        elif engine_id == "CYCLES":
            configure_cycles_gpu(scene)
            scene.cycles.samples = samples
            scene.cycles.use_denoising = True

        # Keep the file's own color management, motion blur, and compositor untouched.
        image_settings.color_depth = "8"
        render.use_overwrite = True
        render.use_placeholder = False
    else:
        # Final mode: preserve the file's own render engine, color management (AgX baked in),
        # motion blur, compositor, and samples (unless overrideSamples is explicitly provided).
        if render.engine == "CYCLES":
            configure_cycles_gpu(scene)

        render.resolution_percentage = 100

        override_samples = config.get("overrideSamples")
        if override_samples is not None:
            sample_count = max(1, int(override_samples))
            if render.engine == "CYCLES":
                scene.cycles.samples = sample_count
            elif render.engine in ("BLENDER_EEVEE", "BLENDER_EEVEE_NEXT"):
                apply_eevee_samples(scene, sample_count)

        image_settings.color_depth = "16"
        # Resume support: skip already rendered frames and write placeholders during render.
        render.use_overwrite = False
        render.use_placeholder = True

    print(
        f"[shotreview] Rendering mode={mode} scene={scene.name!r} "
        f"camera={getattr(scene.camera, 'name', None)!r} "
        f"engine={render.engine} frames={frame_start}..{frame_end} "
        f"percent={render.resolution_percentage}% out={output_dir}",
        flush=True,
    )
    return scene


def render_animation(scene: Any) -> None:
    context_scene = getattr(bpy.context, "scene", None)
    if context_scene is not None and getattr(context_scene, "name", None) != scene.name:
        bpy.ops.render.render(animation=True, scene=scene.name)
    else:
        bpy.ops.render.render(animation=True)


def run_from_config(config: dict[str, Any], frames: list[tuple[int, int]] | None = None) -> None:
    scene = configure_scene_for_render(config)
    if not frames:
        render_animation(scene)
        return
    for first, last in frames:
        scene.frame_start = first
        scene.frame_end = last
        render_animation(scene)


def error_line(exc: BaseException) -> str:
    """One line for `[shotreview] error:` (the app shows it as the reason the render failed)."""
    text = " ".join(str(exc).split())
    if isinstance(exc, ValueError) and text:
        return text
    return f"{type(exc).__name__}: {text}" if text else type(exc).__name__


def main(argv: list[str] | None = None) -> None:
    """Any failure ends Blender with exit code 1 and one `[shotreview] error:` line, so a render that
    never wrote a frame can't count as finished. `sys.exit` calls (3: Blender version) pass through."""
    try:
        run_main(argv)
    except SystemExit:
        raise
    except Exception as exc:  # noqa: BLE001 (every failure becomes one readable line)
        print(f"[shotreview] error: {error_line(exc)}", flush=True)
        sys.exit(1)


def run_main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    config_path = Path(args.config)
    config = json.loads(config_path.read_text(encoding="utf-8"))

    error, warning = blender_version_problem(config.get("expectBlender"), tuple(bpy.app.version))
    if error:
        print(f"[shotreview] error: {error}", flush=True)
        sys.exit(3)
    if warning:
        print(f"[shotreview] warning: {warning}", flush=True)

    if args.output_dir:
        config["outputDir"] = args.output_dir
    frames = parse_frames(args.frames) if args.frames else None
    print(f"[shotreview] add-ons: {', '.join(sorted(bpy.context.preferences.addons.keys()))}", flush=True)
    run_from_config(config, frames)


if __name__ == "__main__":
    main()
