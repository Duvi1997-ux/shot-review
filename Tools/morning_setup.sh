#!/usr/bin/env bash
# Shot Review — One-Time Morning Setup Script (run outside sandbox)
#
# What this script does (safe & idempotent):
#   1. Adds Shot Review to ~/.claude/skills/app-brand/registry.md (if missing)
#      and runs its validate.mjs & build.mjs. Does NOT commit or sync ~/.claude.
#   2. Installs build/Shot Review.app -> /Applications/Shot Review.app.
#   3. Generates TestFilm/TestFilm.blend using isolated BLENDER_USER_RESOURCES
#      and runs Tools/detect_shots.py on it.
#   4. If /Volumes/WORK DRIVE is mounted, runs READ-ONLY shot detection and
#      3-frame preview renders on Blowzer and Voltik, writing all outputs into
#      Tools/real-film-detection/ and Tools/real-film-tests/ (NEVER touches
#      WORK DRIVE or saves any .blend file).
#
# What this script intentionally does NOT touch (SPEC §16):
#   - ~/.claude.json (MCP server)
#   - ~/.claude/skills/shot-review/ (Claude skill)
#   - Your live Blender extensions/preferences
#   Connect those three cleanly inside Shot Review -> Settings -> Claude & Blender Setup!

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BLENDER_BIN="/Applications/Blender.app/Contents/MacOS/Blender"
APP_SOURCE="${ROOT_DIR}/build/Shot Review.app"
APP_DEST="/Applications/Shot Review.app"

echo "============================================================"
echo "  Shot Review — Morning Setup"
echo "============================================================"

# ------------------------------------------------------------------
# 1. App-brand registry (uncommitted per SPEC §0 item 9)
# ------------------------------------------------------------------
BRAND_DIR="${HOME}/.claude/skills/app-brand"
REGISTRY_FILE="${BRAND_DIR}/registry.md"
REGISTRY_ROW="| Shot Review | Blender | orange | Review app for Blender product films; talks to Claude Code (2026-11-21) |"

if [[ -f "${REGISTRY_FILE}" ]]; then
    echo ""
    echo "==> [1/4] Updating app-brand registry..."
    if grep -qF "| Shot Review |" "${REGISTRY_FILE}"; then
        echo "    Shot Review row already present in ${REGISTRY_FILE}."
    else
        printf '%s\n' "${REGISTRY_ROW}" >> "${REGISTRY_FILE}"
        echo "    Added Shot Review row to ${REGISTRY_FILE}."
    fi

    if command -v node >/dev/null 2>&1; then
        node "${BRAND_DIR}/tools/validate.mjs"
        node "${BRAND_DIR}/tools/build.mjs"
        echo "    app-brand validate.mjs and build.mjs succeeded."
        echo "    NOTE: ~/.claude was NOT committed or synced (run your normal sync when ready)."
    else
        echo "    Warning: 'node' not found on PATH; run validate.mjs and build.mjs in ${BRAND_DIR} manually."
    fi
else
    echo ""
    echo "==> [1/4] Skipping app-brand registry (${REGISTRY_FILE} not found)."
fi

# ------------------------------------------------------------------
# 2. Install Release app bundle to /Applications/Shot Review.app
# ------------------------------------------------------------------
echo ""
echo "==> [2/4] Installing Shot Review.app to /Applications..."
if [[ ! -d "${APP_SOURCE}" ]]; then
    echo "    build/Shot Review.app not found; building Release..."
    "${ROOT_DIR}/Tools/build_app.sh" --release
fi

rm -rf "${APP_DEST}"
ditto "${APP_SOURCE}" "${APP_DEST}"
codesign --verify --deep --strict "${APP_DEST}"
echo "    Installed and verified: ${APP_DEST}"

# ------------------------------------------------------------------
# 3. Generate TestFilm/TestFilm.blend & detect shots (isolated env)
# ------------------------------------------------------------------
echo ""
echo "==> [3/4] Generating TestFilm/TestFilm.blend (isolated BLENDER_USER_RESOURCES)..."
ISOLATED_BLENDER_DIR="${ROOT_DIR}/.blender-test"
DETECTION_DIR="${ROOT_DIR}/Tools/real-film-detection"
TESTS_DIR="${ROOT_DIR}/Tools/real-film-tests"
mkdir -p "${ISOLATED_BLENDER_DIR}" "${DETECTION_DIR}" "${TESTS_DIR}"

if [[ -x "${BLENDER_BIN}" ]]; then
    export BLENDER_USER_RESOURCES="${ISOLATED_BLENDER_DIR}"
    "${BLENDER_BIN}" -b --factory-startup --python "${ROOT_DIR}/Tools/make_test_film.py"
    "${BLENDER_BIN}" -b --factory-startup "${ROOT_DIR}/TestFilm/TestFilm.blend" \
        --python "${ROOT_DIR}/Tools/detect_shots.py" -- "${DETECTION_DIR}/TestFilm.json"
    echo "    Wrote TestFilm/TestFilm.blend and Tools/real-film-detection/TestFilm.json"
else
    echo "    Warning: Blender not found at ${BLENDER_BIN}; skipping Blender checks."
fi

# ------------------------------------------------------------------
# 4. Read-only real film checks on /Volumes/WORK DRIVE (if mounted)
# ------------------------------------------------------------------
echo ""
echo "==> [4/4] Read-only real film detection & 3-frame preview checks..."

run_readonly_preview() {
    local label="$1"
    local blend_file="$2"
    local detect_json="$3"
    local out_dir="$4"

    mkdir -p "${out_dir}"
    local cfg_file
    cfg_file="$(mktemp /tmp/shotreview-morning-cfg-XXXXXX.json)"

    python3 - "${detect_json}" "${out_dir}" "${cfg_file}" <<'PY'
import json, sys
from pathlib import Path

detected = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
out_dir = sys.argv[2]
cfg_path = Path(sys.argv[3])
shots = detected.get("shots", [])
if not shots:
    raise SystemExit("No shots detected; skipping preview render.")
first = shots[0]
start = int(first["frameStart"])
end = min(int(first["frameEnd"]), start + 2)
cfg = {
    "mode": "preview",
    "scene": first["scene"],
    "camera": first.get("camera"),
    "frameStart": start,
    "frameEnd": end,
    "outputDir": out_dir,
    "engine": "eevee",
    "percent": 50,
    "samples": 8,
    "overrideSamples": None,
}
cfg_path.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
print(f"    Previewing {len(shots)} detected shot(s); rendering {first['name']} frames {start}..{end}")
PY

    "${BLENDER_BIN}" -b --factory-startup "${blend_file}" \
        --python "${ROOT_DIR}/Tools/render_shot.py" -- --config "${cfg_file}"
    rm -f "${cfg_file}"
    echo "    ✓ Read-only preview frames saved to ${out_dir} (${label})"
}

if [[ -x "${BLENDER_BIN}" && -d "/Volumes/WORK DRIVE" ]]; then
    BLOWZER_BLEND="/Volumes/WORK DRIVE/Blowzer/03 3D/Blowzer Gift Ad/03 Scenes/Blowzer_Gift_Ad_all_shots.blend"
    VOLTIK_ONER="/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/ONER_final.blend"
    VOLTIK_ENDCARD="/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/S5_endcard.blend"

    if [[ -f "${BLOWZER_BLEND}" ]]; then
        echo "  -> Blowzer (read-only)..."
        "${BLENDER_BIN}" -b --factory-startup "${BLOWZER_BLEND}" \
            --python "${ROOT_DIR}/Tools/detect_shots.py" -- "${DETECTION_DIR}/Blowzer_Gift_Ad_all_shots.json"
        run_readonly_preview "Blowzer" "${BLOWZER_BLEND}" \
            "${DETECTION_DIR}/Blowzer_Gift_Ad_all_shots.json" \
            "${TESTS_DIR}/blowzer"
    else
        echo "    Skipping Blowzer (not found at ${BLOWZER_BLEND})."
    fi

    if [[ -f "${VOLTIK_ONER}" ]]; then
        echo "  -> Voltik ONER (read-only)..."
        "${BLENDER_BIN}" -b --factory-startup "${VOLTIK_ONER}" \
            --python "${ROOT_DIR}/Tools/detect_shots.py" -- "${DETECTION_DIR}/ONER_final.json"
        run_readonly_preview "Voltik ONER" "${VOLTIK_ONER}" \
            "${DETECTION_DIR}/ONER_final.json" \
            "${TESTS_DIR}/voltik"
    else
        echo "    Skipping Voltik ONER (not found at ${VOLTIK_ONER})."
    fi

    if [[ -f "${VOLTIK_ENDCARD}" ]]; then
        echo "  -> Voltik S5_endcard (read-only)..."
        "${BLENDER_BIN}" -b --factory-startup "${VOLTIK_ENDCARD}" \
            --python "${ROOT_DIR}/Tools/detect_shots.py" -- "${DETECTION_DIR}/S5_endcard.json"
    else
        echo "    Skipping Voltik S5_endcard (not found at ${VOLTIK_ENDCARD})."
    fi
else
    echo "    /Volumes/WORK DRIVE not mounted (or Blender missing); skipped read-only real film tests."
fi

echo ""
echo "============================================================"
echo "  Morning setup complete!"
echo "============================================================"
echo ""
echo "Next steps:"
echo "  1. Open /Applications/Shot Review.app"
echo "  2. Open Settings (⌘,) -> Claude & Blender Setup and click:"
echo "       • Connect   (registers shot-review MCP server in ~/.claude.json)"
echo "       • Install   (installs ~/.claude/skills/shot-review/SKILL.md)"
echo "       • Install   (installs Shot Review Bridge extension in Blender)"
echo "  3. Start a new Claude chat and say:"
echo "       \"Open TestFilm/TestFilm.blend in Shot Review and wait for my notes\""
echo ""
