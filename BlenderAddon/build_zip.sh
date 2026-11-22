#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_DIR="${SCRIPT_DIR}/shot_review_bridge"
OUT_ZIP="${1:-${ROOT_DIR}/build/shot_review_bridge.zip}"

if [[ ! -f "${SRC_DIR}/blender_manifest.toml" ]] || [[ ! -f "${SRC_DIR}/__init__.py" ]]; then
    echo "error: missing extension source files in ${SRC_DIR}" >&2
    exit 1
fi

mkdir -p "$(dirname "${OUT_ZIP}")"

python3 - "${SRC_DIR}" "${OUT_ZIP}" <<'PY'
import os
import sys
import zipfile
from pathlib import Path

src_dir = Path(sys.argv[1]).resolve()
out_zip = Path(sys.argv[2]).resolve()
tmp_zip = out_zip.with_suffix(".zip.tmp")

ignored_names = {".DS_Store", "__pycache__"}
ignored_suffixes = {".pyc", ".pyo"}

files = []
for root, dirs, filenames in os.walk(src_dir):
    dirs[:] = sorted(d for d in dirs if d not in ignored_names and not d.startswith("."))
    for name in sorted(filenames):
        if name in ignored_names or name.startswith("."):
            continue
        if any(name.endswith(sfx) for sfx in ignored_suffixes):
            continue
        full_path = Path(root) / name
        rel_path = full_path.relative_to(src_dir).as_posix()
        files.append((full_path, rel_path))

with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for full_path, rel_path in files:
        info = zipfile.ZipInfo(rel_path, date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        zf.writestr(info, full_path.read_bytes())

os.replace(tmp_zip, out_zip)

with zipfile.ZipFile(out_zip, "r") as zf:
    names = zf.namelist()
    assert "blender_manifest.toml" in names, f"blender_manifest.toml missing at zip root: {names}"
    assert "__init__.py" in names, f"__init__.py missing at zip root: {names}"
    print(f"Built {out_zip} ({out_zip.stat().st_size} bytes): {', '.join(names)}")
PY
