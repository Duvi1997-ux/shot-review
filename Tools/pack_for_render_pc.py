#!/usr/bin/env python3
"""Pack a .blend and its dependencies into a Shaman checkout on the render PC.

Usage:
    Blender -b --factory-startup --python Tools/pack_for_render_pc.py -- \\
        --blend <abs .blend> --project <abs film folder> --manager <url> \\
        --checkout shotreview/<job uuid> --bat-wheel <abs .whl> --hash-cache <abs .json> \\
        [--extra <abs local file>=<path in checkout>]... [--dry-run]

Dependencies are traced with BAT 2.1.0 (Tools/vendor/) inside this Blender, so
paths in the .blend and its libraries are rewritten to fit the checkout. Every
file is hashed (with a cache), only the files the Shaman does not have yet are
uploaded, and the checkout is created.

Output lines on stdout (one per line, flushed):
    [shotreview] trace <files> <bytes>
    [shotreview] missing <abs path>
    [shotreview] file <path in checkout>            (--dry-run only)
    [shotreview] upload <done bytes>/<total bytes>
    [shotreview] checkout <checkout path from Shaman>
    [shotreview] blend <posix path inside checkout>
    [shotreview] error: <text>                      (then exit code 1)

The pure helpers below import without bpy; they are tested in
Tools/test_render_pc.py.
"""

from __future__ import annotations

import argparse
import email.header
import hashlib
import http.client
import json
import os
from pathlib import Path, PurePosixPath
import socket
import sys
import time
from typing import Any, Callable, Iterable
from urllib.parse import quote, urlsplit

UPLOAD_PRINT_INTERVAL = 0.25  # at most 4 progress lines a second
DEFER_ROUNDS = 50
DEFER_WAIT = 2.0
JSON_TIMEOUT = 60.0
UPLOAD_TIMEOUT = 600.0


class PackError(Exception):
    """A failure that ends the helper with `[shotreview] error: <text>`."""


def say(line: str) -> None:
    print(f"[shotreview] {line}", flush=True)


# --- Pure helpers ------------------------------------------------------------


def parse_extra(arg: str) -> tuple[Path, str]:
    """Split an `--extra <abs local file>=<path in checkout>` value."""
    local, sep, inside = arg.rpartition("=")
    if not sep or not local or not inside:
        raise ValueError(f"--extra needs <local file>=<path in checkout>, got {arg!r}")
    local_path = Path(local)
    if not local_path.is_absolute():
        raise ValueError(f"--extra local file must be an absolute path, got {local!r}")
    inside_path = PurePosixPath(inside)
    if inside_path.is_absolute() or ".." in inside_path.parts:
        raise ValueError(f"--extra path in checkout must stay inside it, got {inside!r}")
    return local_path, inside_path.as_posix()


def pack_path_for(source: Path, project: Path) -> str:
    """Default place of `source` in the checkout.

    Inside the project: its relative path. Outside: `_outside_project/<path
    without anchor>`. BAT decides the real place of traced files (it shortens
    outside paths); this is the fallback when BAT gives none.
    """
    try:
        return source.relative_to(project).as_posix()
    except ValueError:
        without_anchor = PurePosixPath(*source.parts[1:]) if source.is_absolute() else PurePosixPath(source)
        return (PurePosixPath("_outside_project") / without_anchor).as_posix()


class HashCache:
    """SHA-256 of files keyed by (abs path, size, mtime_ns), kept in a JSON file."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self._entries: dict[str, dict[str, Any]] = {}
        try:
            loaded = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                self._entries = loaded
        except (OSError, ValueError):
            pass

    def get(self, path: Path, size: int, mtime_ns: int) -> str | None:
        entry = self._entries.get(str(path))
        if entry and entry.get("size") == size and entry.get("mtime_ns") == mtime_ns:
            return entry.get("sha")
        return None

    def put(self, path: Path, size: int, mtime_ns: int, sha: str) -> None:
        self._entries[str(path)] = {"size": size, "mtime_ns": mtime_ns, "sha": sha}

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_name(self.path.name + ".tmp")
        tmp.write_text(json.dumps(self._entries), encoding="utf-8")
        os.replace(tmp, self.path)


def file_sha256(path: Path, cache: HashCache | None = None) -> tuple[str, int]:
    """Return (sha256 hex, size) of `path`, using `cache` when it is still valid."""
    path = Path(os.path.abspath(path))
    stat = path.stat()
    if cache is not None:
        cached = cache.get(path, stat.st_size, stat.st_mtime_ns)
        if cached:
            return cached, stat.st_size
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    sha = digest.hexdigest()
    if cache is not None:
        cache.put(path, stat.st_size, stat.st_mtime_ns, sha)
    return sha, stat.st_size


def largest_last(specs: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(specs, key=lambda spec: spec["size"])


def files_needing_upload(requirements_response: dict[str, Any]) -> list[dict[str, Any]]:
    """Files the Shaman asked for: `unknown` first, `uploading` (someone else's) last."""
    files = requirements_response.get("files") or []
    unknown = [spec for spec in files if spec.get("status") != "uploading"]
    uploading = [spec for spec in files if spec.get("status") == "uploading"]
    return largest_last(unknown) + largest_last(uploading)


def build_upload_list(entries: Iterable[tuple[Path, str]]) -> dict[str, list[Any]]:
    """Split (local file, path in checkout) pairs into existing `files` and `missing` ones."""
    files: list[tuple[Path, str]] = []
    missing: list[Path] = []
    taken: dict[str, Path] = {}
    for source, inside in entries:
        if not source.is_file():
            if source not in missing:
                missing.append(source)
            continue
        if inside in taken:
            if taken[inside] != source:
                raise PackError(f"{taken[inside]} and {source} both go to {inside} in the checkout")
            continue
        taken[inside] = source
        files.append((source, inside))
    return {"files": files, "missing": missing}


def rewritten_copies_to_delete(
    recorded: Iterable[Path], rewrite_dir: Path, originals: Iterable[Path]
) -> list[Path]:
    """The rewritten `.blend` copies this run may delete.

    Only paths this run recorded as BAT's rewritten copies, only files that really sit under BAT's
    rewrite directory (links and `..` resolved), and never one of the run's original files.
    """
    try:
        root = rewrite_dir.resolve()
    except OSError:
        return []
    kept = set()
    for original in originals:
        try:
            kept.add(Path(original).resolve())
        except OSError:
            continue
    chosen: list[Path] = []
    for path in recorded:
        try:
            real = Path(path).resolve()
        except OSError:
            continue
        if real in kept or real == root or root not in real.parents or not real.is_file():
            continue
        if Path(path) not in chosen:
            chosen.append(Path(path))
    return chosen


def remove_rewritten_copies(recorded: Iterable[Path], rewrite_dir: Path, originals: Iterable[Path]) -> list[Path]:
    """Deletes what `rewritten_copies_to_delete` allows; returns the files removed."""
    removed: list[Path] = []
    for path in rewritten_copies_to_delete(recorded, rewrite_dir, originals):
        try:
            path.unlink()
            removed.append(path)
        except OSError:
            continue
        # BAT files copies in two-letter folders; drop the folder once it is empty.
        if path.parent.resolve() != rewrite_dir.resolve():
            try:
                path.parent.rmdir()
            except OSError:
                pass
    return removed


class ProgressPrinter:
    """Prints `upload <done>/<total>` at most 4 times a second, and always at the end."""

    def __init__(self, total: int, clock: Callable[[], float] = time.monotonic) -> None:
        self.total = total
        self.done = 0
        self._clock = clock
        self._last: float | None = None
        self._printed: int | None = None

    def add(self, count: int) -> None:
        self.done += count
        now = self._clock()
        if self._last is None or now - self._last >= UPLOAD_PRINT_INTERVAL:
            self._print(now)

    def finish(self) -> None:
        if self._printed != self.done:
            self._print(self._clock())

    def _print(self, now: float) -> None:
        self._last = now
        self._printed = self.done
        say(f"upload {self.done}/{self.total}")


# --- Tracing with BAT (needs bpy) -------------------------------------------


class _BATReporter:
    """Collects what BAT reports while it traces and rewrites."""

    def __init__(self, rewritten: list[Path] | None = None) -> None:
        self.errors: list[str] = []
        # The rewritten copies BAT writes this run (recorded when it starts one, so a half-written copy counts).
        self.rewritten = rewritten if rewritten is not None else []

    def on_error_on_error(self, message: str, exception: Exception) -> None:
        self.errors.append(f"{message}: {exception}")

    def on_rewrite_error(self, blendfile: Path, save_to: Path, errormsg: str) -> None:
        self.errors.append(f"Couldn't rewrite paths in {blendfile}: {errormsg}")

    def on_copy_error(self, src: Path, dest: Any, errormsg: str) -> None:
        self.errors.append(f"Couldn't read {src}: {errormsg}")

    def on_copy_start(self, src: Path, dest: Any) -> None: ...
    def on_copy_done(self, src: Path, dest: Any) -> None: ...
    def on_rewrite_start(self, blendfile: Path, save_to: Path) -> None:
        self.rewritten.append(Path(save_to))

    def on_rewrite_done(self, blendfile: Path, save_to: Path) -> None: ...
    def on_missing_file(self, blendfile: Path, relpath_in_pack: Any) -> None: ...


class _RecordingTransfer:
    """BAT FileTransferProtocol that records the files instead of copying them."""

    def __init__(self, project: Path, record: RewriteRecord | None = None) -> None:
        self._project = project
        self.entries: list[tuple[Path, str]] = []
        # Rewritten copies this run uses (also ones BAT found already made), and the originals behind them.
        self._record = record if record is not None else RewriteRecord()
        self.rewritten = self._record.rewritten
        self.originals = self._record.originals
        self._blend_in_pack: PurePosixPath | None = None
        self._blend_source: Path | None = None

    def start(self, batpacker: Any) -> None:
        for source, info in batpacker.all_files_to_copy().items():
            inside = info.relpath_in_pack
            inside_posix = inside.as_posix() if inside is not None else pack_path_for(Path(source), self._project)
            # A missing original is reported by its own path, not by BAT's rewrite cache path.
            local = Path(info.path_to_pack) if Path(info.source_path).exists() else Path(info.source_path)
            self.entries.append((local, inside_posix))
            self.originals.append(Path(info.source_path))
            if info.rewritten_file_path is not None:
                self.rewritten.append(Path(info.rewritten_file_path))
        source_info = batpacker.source_file_info()
        self.originals.append(Path(source_info.source_path))
        if source_info.rewritten_file_path is not None:
            self.rewritten.append(Path(source_info.rewritten_file_path))
        self._blend_in_pack = PurePosixPath(source_info.relpath_in_pack.as_posix())
        self._blend_source = Path(source_info.path_to_pack)

    def step(self) -> bool:
        return False

    def blendfile_location_in_pack(self) -> PurePosixPath:
        assert self._blend_in_pack is not None, "call start() first"
        return self._blend_in_pack

    def blendfile_location_abspath(self) -> Path:
        assert self._blend_source is not None, "call start() first"
        return self._blend_source

    def num_files_to_transfer(self) -> tuple[int, int]:
        return len(self.entries), 0


class RewriteRecord:
    """What `trace_with_bat` leaves behind: BAT's rewritten copies and the originals they stand for."""

    def __init__(self) -> None:
        self.rewritten: list[Path] = []
        self.originals: list[Path] = []
        self.rewrite_dir: Path | None = None

    def remove(self) -> list[Path]:
        if self.rewrite_dir is None:
            return []
        return remove_rewritten_copies(self.rewritten, self.rewrite_dir, self.originals)


def trace_with_bat(
    blend: Path, project: Path, bat_wheel: Path, record: RewriteRecord | None = None
) -> tuple[list[tuple[Path, str]], str]:
    """Open `blend` here and let BAT trace it and rewrite paths for the checkout.

    Returns ([(file to upload, path in checkout)], path of the .blend in the checkout). The
    rewritten copies BAT made are noted in `record` (the caller deletes them when done).
    """
    import bpy  # noqa: PLC0415 (only available inside Blender)

    sys.path.insert(0, str(bat_wheel))
    from blender_asset_tracer import file_usage, pack, path_rewriting  # noqa: PLC0415

    record = record if record is not None else RewriteRecord()
    record.rewrite_dir = Path(path_rewriting._rewritten_files_cache_path)  # noqa: SLF001 (BAT's own cache folder)
    record.originals.append(blend)
    bpy.ops.wm.open_mainfile(filepath=str(blend), load_ui=False)
    reporter = _BATReporter(record.rewritten)
    transfer = _RecordingTransfer(project, record)
    packer = pack.BATPacker(project, file_usage.Options(), reporter, file_transfer=transfer)
    packer.start()
    while packer.step():
        if packer.rewriter is not None:
            time.sleep(0.01)  # the rewrite runs in a child Blender; don't spin
    if reporter.errors:
        raise PackError("; ".join(reporter.errors))
    return transfer.entries, packer.blendfile_location_in_pack().as_posix()


# --- Talking to the Manager --------------------------------------------------


class Manager:
    def __init__(self, url: str) -> None:
        parts = urlsplit(url)
        if parts.scheme not in ("http", "https") or not parts.hostname:
            raise PackError(f"Render PC address must look like http://render-pc:8080, got {url!r}")
        self._scheme = parts.scheme
        self._host = parts.hostname
        self._port = parts.port
        self._base = parts.path.rstrip("/")

    def _connection(self, timeout: float) -> http.client.HTTPConnection:
        cls = http.client.HTTPSConnection if self._scheme == "https" else http.client.HTTPConnection
        conn = cls(self._host, self._port, timeout=timeout)
        conn.blocksize = 1 << 20
        return conn

    def request(
        self,
        method: str,
        path: str,
        *,
        json_body: Any = None,
        body: Any = None,
        headers: dict[str, str] | None = None,
        timeout: float = JSON_TIMEOUT,
    ) -> tuple[int, bytes]:
        all_headers = dict(headers or {})
        if json_body is not None:
            body = json.dumps(json_body).encode("utf-8")
            all_headers["Content-Type"] = "application/json"
            all_headers["Content-Length"] = str(len(body))
        conn = self._connection(timeout)
        try:
            try:
                conn.request(method, self._base + path, body=body, headers=all_headers)
            except (BrokenPipeError, ConnectionResetError):
                # The Shaman may answer (e.g. 425) before reading the whole body.
                pass
            response = conn.getresponse()
            return response.status, response.read()
        except (OSError, http.client.HTTPException) as exc:
            reason = str(exc) or type(exc).__name__
            if isinstance(exc, socket.timeout):
                reason = "timed out"
            raise PackError(f"Can't reach the render PC ({reason})") from exc
        finally:
            conn.close()

    def post_json(self, path: str, payload: Any) -> Any:
        status, data = self.request("POST", path, json_body=payload)
        if not 200 <= status < 300:
            print(f"Render PC answered {status} to {path}: {_short(data)}", flush=True)
            raise PackError(f"The render PC sent an error ({status}). Details are in the job log.")
        return json.loads(data) if data.strip() else {}


def _short(data: bytes) -> str:
    text = data.decode("utf-8", "replace").strip().replace("\n", " ")
    return text[:300] or "(no details)"


class _CountingReader:
    """File wrapper that reports bytes as http.client reads them."""

    def __init__(self, f: Any, on_bytes: Callable[[int], None]) -> None:
        self._f = f
        self._on_bytes = on_bytes

    def read(self, size: int = -1) -> bytes:
        chunk = self._f.read(size)
        if chunk:
            self._on_bytes(len(chunk))
        return chunk


def _original_filename_header(path_in_checkout: str) -> str:
    header = email.header.Header(maxlinelen=0)
    header.append(path_in_checkout, charset="utf-8")
    return header.encode()


def upload_files(
    manager: Manager, needed: list[dict[str, Any]], local_for: dict[str, Path], progress: ProgressPrinter
) -> None:
    """Upload what the Shaman asked for; files someone else is uploading are retried later."""
    pending = needed
    for round_number in range(DEFER_ROUNDS + 1):
        if round_number:
            time.sleep(DEFER_WAIT)
        deferred: list[dict[str, Any]] = []
        for spec in pending:
            if _upload_one(manager, spec, local_for[spec["path"]], progress):
                continue
            deferred.append(spec)
        if not deferred:
            return
        pending = deferred
    names = ", ".join(spec["path"] for spec in pending)
    raise PackError(f"Another upload of {names} to the render PC didn't finish")


def _upload_one(manager: Manager, spec: dict[str, Any], local: Path, progress: ProgressPrinter) -> bool:
    """Upload one file. True when the Shaman has it, False when it says retry later (425)."""
    sha, size = spec["sha"], spec["size"]
    sent = 0

    def count(n: int) -> None:
        nonlocal sent
        sent += n
        progress.add(n)

    headers = {
        "Content-Type": "application/octet-stream",
        "Content-Length": str(size),
        "X-Shaman-Original-Filename": _original_filename_header(spec["path"]),
        "X-Shaman-Can-Defer-Upload": "true",
    }
    try:
        with local.open("rb") as f:
            status, data = manager.request(
                "POST",
                f"/api/v3/shaman/files/{quote(sha)}/{size}",
                body=_CountingReader(f, count),
                headers=headers,
                timeout=UPLOAD_TIMEOUT,
            )
    except OSError as exc:
        raise PackError(f"Couldn't read {local} ({exc.strerror or exc})") from exc
    if 200 <= status < 300:  # includes 208: already stored
        progress.add(size - sent)
        return True
    progress.add(-sent)
    if status == 425:
        return False
    if status == 417:
        raise PackError(f"{local} changed while uploading; try again")
    print(f"Render PC answered {status} to the upload of {spec['path']}: {_short(data)}", flush=True)
    raise PackError(f"The render PC sent an error ({status}). Details are in the job log.")


# --- Command line -------------------------------------------------------------


def parse_args(argv: list[str]) -> argparse.Namespace:
    script_args = argv[argv.index("--") + 1 :] if "--" in argv else argv[1:]
    parser = argparse.ArgumentParser(description="Pack a .blend into a Shaman checkout on the render PC.")
    parser.add_argument("--blend", required=True, type=Path)
    parser.add_argument("--project", required=True, type=Path)
    parser.add_argument("--manager", required=True)
    parser.add_argument("--checkout", required=True)
    parser.add_argument("--bat-wheel", required=True, type=Path)
    parser.add_argument("--hash-cache", required=True, type=Path)
    parser.add_argument("--extra", action="append", default=[])
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args(script_args)


def run(args: argparse.Namespace) -> None:
    try:
        extras = [parse_extra(value) for value in args.extra]
    except ValueError as exc:
        raise PackError(str(exc)) from exc
    blend = Path(os.path.abspath(args.blend))
    project = Path(os.path.abspath(args.project))
    if not blend.is_file():
        raise PackError(f"Can't find the scene file {blend}")
    if not project.is_dir():
        raise PackError(f"Can't find the film folder {project}")
    if not args.bat_wheel.is_file():
        print(f"Can't find the BAT wheel {args.bat_wheel}", flush=True)
        raise PackError("Shot Review's file-sending tool is missing. Reinstall Shot Review.")

    # BAT's rewritten .blend copies (about the size of the scene) are deleted however this run ends.
    record = RewriteRecord()
    try:
        upload_traced(args, blend, project, extras, record)
    finally:
        for path in record.remove():
            print(f"[shotreview] removed rewritten copy {path}", flush=True)


def upload_traced(
    args: argparse.Namespace, blend: Path, project: Path, extras: list[tuple[Path, str]], record: RewriteRecord
) -> None:
    traced, blend_in_checkout = trace_with_bat(blend, project, args.bat_wheel, record)
    record.originals.extend(local for local, _ in extras)
    plan = build_upload_list([*traced, *extras])
    files: list[tuple[Path, str]] = plan["files"]

    cache = HashCache(args.hash_cache)
    specs: list[dict[str, Any]] = []
    local_for: dict[str, Path] = {}
    for local, inside in files:
        sha, size = file_sha256(local, cache)
        specs.append({"sha": sha, "size": size, "path": inside})
        local_for[inside] = local
    cache.save()

    say(f"trace {len(specs)} {sum(spec['size'] for spec in specs)}")
    for path in plan["missing"]:
        say(f"missing {path}")
    if args.dry_run:
        for spec in specs:
            say(f"file {spec['path']}")
        return

    manager = Manager(args.manager)
    requirements = manager.post_json("/api/v3/shaman/checkout/requirements", {"files": specs})
    needed = files_needing_upload(requirements)
    unexpected = [spec["path"] for spec in needed if spec.get("path") not in local_for]
    if unexpected:
        raise PackError(f"Render PC asked for files that aren't part of this scene: {', '.join(unexpected)}")
    progress = ProgressPrinter(sum(spec["size"] for spec in needed))
    progress.add(0)  # upload 0/<total>
    upload_files(manager, needed, local_for, progress)
    progress.finish()

    created = manager.post_json("/api/v3/shaman/checkout/create", {"files": specs, "checkoutPath": args.checkout})
    checkout = created.get("checkoutPath")
    if not checkout:
        raise PackError("Render PC didn't say where it put the files")
    say(f"checkout {checkout}")
    say(f"blend {blend_in_checkout}")


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv if argv is None else argv)
    try:
        run(args)
    except PackError as exc:
        say(f"error: {exc}")
        return 1
    except Exception as exc:  # noqa: BLE001 (the app shows this line to the user)
        say(f"error: {type(exc).__name__}: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
