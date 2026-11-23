#!/usr/bin/env python3
"""Detect shots in a .blend file according to Shot Review SPEC §8.

Usage:
    Blender -b --factory-startup <file.blend> --python Tools/detect_shots.py -- <out.json>

Pass `-` (or omit the output path) to print JSON to stdout.

The strategies live in one shared file, `shot_detection.py`, which the Shot
Review Bridge add-on also uses. It is looked up next to this script (the app
bundle's Resources/Scripts), then in the repo's add-on folder, then inside the
bundled `shot_review_bridge.zip`.
"""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import sys
import types
import zipfile

SHARED_NAME = "shot_detection.py"


def _script_dir() -> Path:
    here = globals().get("__file__")
    if here:
        return Path(here).resolve().parent
    # Blender sets __file__ for --python scripts; fall back to the argument.
    argv = sys.argv
    if "--python" in argv:
        idx = argv.index("--python") + 1
        if idx < len(argv):
            return Path(argv[idx]).resolve().parent
    return Path.cwd()


def load_shot_detection() -> types.ModuleType:
    here = _script_dir()
    for candidate in (
        here / SHARED_NAME,
        here.parent / "BlenderAddon" / "shot_review_bridge" / SHARED_NAME,
    ):
        if candidate.is_file():
            spec = importlib.util.spec_from_file_location("shotreview_shot_detection", str(candidate))
            if spec is not None and spec.loader is not None:
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                return module

    for bundle_zip in (here.parent / "shot_review_bridge.zip", here / "shot_review_bridge.zip"):
        if bundle_zip.is_file():
            with zipfile.ZipFile(bundle_zip) as zf:
                if SHARED_NAME in zf.namelist():
                    source = zf.read(SHARED_NAME).decode("utf-8")
                    module = types.ModuleType("shotreview_shot_detection")
                    module.__file__ = f"{bundle_zip}/{SHARED_NAME}"
                    exec(compile(source, module.__file__, "exec"), module.__dict__)
                    return module

    raise RuntimeError(f"Shot Review could not find {SHARED_NAME} next to {here}.")


def main() -> None:
    out_arg = "-"
    if "--" in sys.argv:
        extra = sys.argv[sys.argv.index("--") + 1 :]
        if extra:
            out_arg = extra[0]

    payload = load_shot_detection().detect_film_shots()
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
