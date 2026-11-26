#!/usr/bin/env python3
"""Unit tests for the render PC pack helper (Tools/pack_for_render_pc.py).

Run with the system Python, no Blender needed:
    python3 -I Tools/test_render_pc.py
"""

from __future__ import annotations

import os
from pathlib import Path, PurePosixPath
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import pack_for_render_pc as pack  # noqa: E402


class PackPathTests(unittest.TestCase):
    def test_pack_path_inside_project(self) -> None:
        project = Path("/Users/me/Films/My Film")
        source = project / "tex dir" / "wood.png"
        self.assertEqual(pack.pack_path_for(source, project), "tex dir/wood.png")

    def test_pack_path_outside_project_goes_under_outside(self) -> None:
        project = Path("/Users/me/Films/My Film")
        source = Path("/Users/me/Library/hdri/studio.exr")
        self.assertEqual(
            pack.pack_path_for(source, project),
            "_outside_project/Users/me/Library/hdri/studio.exr",
        )

    def test_pack_plan_keeps_spaces_and_unicode(self) -> None:
        project = Path("/Users/me/Films/My Film")
        source = Path("/Volumes/WORK DRIVE/Diseño/tex a.png")
        packed = pack.pack_path_for(source, project)
        self.assertEqual(packed, "_outside_project/Volumes/WORK DRIVE/Diseño/tex a.png")
        # The path in the checkout maps back to the same file name and folders.
        self.assertEqual(
            PurePosixPath("/", *PurePosixPath(packed).parts[1:]),
            PurePosixPath(source),
        )


class HashCacheTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        self.file = self.dir / "tex a.png"
        self.file.write_bytes(b"pixels" * 1000)
        self.cache_path = self.dir / "hash-cache.json"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_hash_cache_hit_skips_rehash(self) -> None:
        cache = pack.HashCache(self.cache_path)
        first = pack.file_sha256(self.file, cache)
        cache.save()

        reloaded = pack.HashCache(self.cache_path)
        with mock.patch.object(Path, "open", side_effect=AssertionError("file was opened")):
            second = pack.file_sha256(self.file, reloaded)
        self.assertEqual(first, second)
        self.assertEqual(first[1], 6000)

    def test_hash_cache_miss_on_mtime_change(self) -> None:
        cache = pack.HashCache(self.cache_path)
        sha_before, _ = pack.file_sha256(self.file, cache)

        self.file.write_bytes(b"PIXELS" * 1000)  # same size, new content
        stat = self.file.stat()
        os.utime(self.file, ns=(stat.st_atime_ns, stat.st_mtime_ns + 5_000_000_000))

        sha_after, size = pack.file_sha256(self.file, cache)
        self.assertNotEqual(sha_before, sha_after)
        self.assertEqual(size, 6000)


class UploadOrderTests(unittest.TestCase):
    def test_uploading_files_go_last(self) -> None:
        response = {
            "files": [
                {"sha": "a", "size": 10, "path": "a.png", "status": "uploading"},
                {"sha": "b", "size": 900, "path": "b.png", "status": "unknown"},
                {"sha": "c", "size": 20, "path": "c.png", "status": "unknown"},
            ]
        }
        order = [spec["path"] for spec in pack.files_needing_upload(response)]
        self.assertEqual(order[-1], "a.png")
        self.assertEqual(sorted(order[:2]), ["b.png", "c.png"])

    def test_largest_last(self) -> None:
        specs = [
            {"path": "big", "size": 500},
            {"path": "small", "size": 1},
            {"path": "mid", "size": 50},
        ]
        self.assertEqual([s["path"] for s in pack.largest_last(specs)], ["small", "mid", "big"])


class UploadListTests(unittest.TestCase):
    def test_missing_dependency_is_reported_not_fatal(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            present = Path(tmp) / "tex a.png"
            present.write_bytes(b"x")
            gone = Path(tmp) / "gone.png"
            plan = pack.build_upload_list([(present, "tex a.png"), (gone, "gone.png")])
        self.assertEqual(plan["files"], [(present, "tex a.png")])
        self.assertEqual(plan["missing"], [gone])

    def test_same_checkout_path_from_two_files_is_an_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            first, second = Path(tmp) / "a.png", Path(tmp) / "b.png"
            first.write_bytes(b"1")
            second.write_bytes(b"2")
            with self.assertRaises(pack.PackError):
                pack.build_upload_list([(first, "tex/a.png"), (second, "tex/a.png")])


class ParseExtraTests(unittest.TestCase):
    def test_parse_extra_rejects_missing_equals(self) -> None:
        with self.assertRaises(ValueError):
            pack.parse_extra("/tmp/render settings.json")

    def test_parse_extra_splits_local_and_checkout_path(self) -> None:
        local, inside = pack.parse_extra("/tmp/My Film/cfg.json=shotreview/cfg.json")
        self.assertEqual(local, Path("/tmp/My Film/cfg.json"))
        self.assertEqual(inside, "shotreview/cfg.json")


class RewrittenCopyTests(unittest.TestCase):
    """Only BAT's rewritten copies this run recorded are deleted, never a project file."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        base = Path(self._tmp.name).resolve()
        self.rewrite_dir = base / "cache" / "bat" / "path_rewrite_files"
        (self.rewrite_dir / "ab").mkdir(parents=True)
        self.project = base / "My Film"
        self.project.mkdir()
        self.copy = self.rewrite_dir / "ab" / "abcdef.blend"
        self.copy.write_bytes(b"rewritten")
        self.original = self.project / "shot.blend"
        self.original.write_bytes(b"original")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_recorded_copy_under_the_rewrite_dir_is_deleted(self) -> None:
        chosen = pack.rewritten_copies_to_delete([self.copy], self.rewrite_dir, originals=[self.original])
        self.assertEqual(chosen, [self.copy])

    def test_files_outside_the_rewrite_dir_are_never_deleted(self) -> None:
        sneaky = self.rewrite_dir / ".." / ".." / ".." / "My Film" / "shot.blend"
        chosen = pack.rewritten_copies_to_delete(
            [self.original, sneaky, self.project], self.rewrite_dir, originals=[]
        )
        self.assertEqual(chosen, [])

    def test_an_original_is_never_deleted_even_inside_the_rewrite_dir(self) -> None:
        chosen = pack.rewritten_copies_to_delete([self.copy], self.rewrite_dir, originals=[self.copy])
        self.assertEqual(chosen, [])

    def test_a_link_in_the_rewrite_dir_to_a_project_file_is_kept(self) -> None:
        link = self.rewrite_dir / "ab" / "link.blend"
        link.symlink_to(self.original)
        self.assertEqual(pack.rewritten_copies_to_delete([link], self.rewrite_dir, originals=[]), [])

    def test_unrecorded_files_stay(self) -> None:
        other = self.rewrite_dir / "ab" / "someone-else.blend"
        other.write_bytes(b"x")
        removed = pack.remove_rewritten_copies([self.copy], self.rewrite_dir, originals=[self.original])
        self.assertEqual(removed, [self.copy])
        self.assertFalse(self.copy.exists())
        self.assertTrue(other.exists())
        self.assertTrue(self.original.exists())


class RenderShotTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        sys.modules.setdefault("bpy", types.ModuleType("bpy"))
        import render_shot

        cls.rs = render_shot

    def test_parse_frames_merges_and_sorts(self) -> None:
        self.assertEqual(self.rs.parse_frames("3,5-10,11"), [(3, 3), (5, 11)])
        self.assertEqual(self.rs.parse_frames("10-12, 1-3,4"), [(1, 4), (10, 12)])

    def test_parse_frames_rejects_junk(self) -> None:
        for bad in ("", "a", "1-", "5-3", "1,,2", "1-2-3"):
            with self.assertRaises(ValueError, msg=bad):
                self.rs.parse_frames(bad)

    def test_gpu_backends_by_platform(self) -> None:
        self.assertEqual(self.rs.pick_gpu_backends("darwin"), ["METAL"])
        self.assertEqual(self.rs.pick_gpu_backends("win32"), ["OPTIX", "CUDA"])

    def test_mac_uses_every_metal_listed_device_as_before(self) -> None:
        devices = [("Apple M3 Max (GPU)", "METAL"), ("Apple M3 Max (CPU)", "CPU")]
        self.assertEqual(self.rs.devices_to_use("darwin", "METAL", devices), ["Apple M3 Max (GPU)", "Apple M3 Max (CPU)"])

    def test_render_pc_uses_only_the_backend_devices(self) -> None:
        devices = [("RTX 3090", "OPTIX"), ("Ryzen 9", "CPU")]
        self.assertEqual(self.rs.devices_to_use("win32", "OPTIX", devices), ["RTX 3090"])

    def test_version_error_on_minor_mismatch(self) -> None:
        error, warning = self.rs.blender_version_problem("5.3.0", (5, 2, 0))
        self.assertEqual(error, "Render PC has Blender 5.2, this Mac has 5.3.")
        self.assertIsNone(warning)

    def test_version_warning_on_patch_mismatch(self) -> None:
        error, warning = self.rs.blender_version_problem("5.3.0", (5, 3, 1))
        self.assertIsNone(error)
        self.assertIsNotNone(warning)

    def _run_main_with(self, config: dict, run_error: BaseException | None = None) -> tuple[int | None, str]:
        """Runs render_shot.main with a stub bpy; returns (exit code or None, printed text)."""
        import contextlib
        import io
        import json as _json

        bpy = sys.modules["bpy"]
        bpy.app = types.SimpleNamespace(version=(5, 3, 0))
        bpy.context = types.SimpleNamespace(preferences=types.SimpleNamespace(addons={}))
        with tempfile.TemporaryDirectory() as tmp:
            config_path = Path(tmp) / "config.json"
            config_path.write_text(_json.dumps(config), encoding="utf-8")
            out = io.StringIO()
            code: int | None = None

            def fake_run(cfg, frames=None):
                if run_error is not None:
                    raise run_error

            with mock.patch.object(self.rs, "run_from_config", side_effect=fake_run), contextlib.redirect_stdout(out):
                try:
                    self.rs.main(["blender", "--", "--config", str(config_path)])
                except SystemExit as exc:
                    code = exc.code
        return code, out.getvalue()

    def test_any_failure_prints_one_error_line_and_exits_1(self) -> None:
        code, text = self._run_main_with(
            {"mode": "final"}, run_error=ValueError("Scene not found in .blend file: 'Nope'\nmore detail")
        )
        self.assertEqual(code, 1)
        errors = [line for line in text.splitlines() if line.startswith("[shotreview] error:")]
        self.assertEqual(errors, ["[shotreview] error: Scene not found in .blend file: 'Nope' more detail"])

    def test_non_value_errors_name_their_type(self) -> None:
        code, text = self._run_main_with({"mode": "final"}, run_error=KeyError("frameStart"))
        self.assertEqual(code, 1)
        self.assertIn("[shotreview] error: KeyError: 'frameStart'", text)

    def test_unreadable_config_is_an_error_line(self) -> None:
        import contextlib
        import io

        sys.modules["bpy"].app = types.SimpleNamespace(version=(5, 3, 0))
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit) as raised:
            self.rs.main(["blender", "--", "--config", "/nonexistent/shotreview-config.json"])
        self.assertEqual(raised.exception.code, 1)
        self.assertTrue(out.getvalue().startswith("[shotreview] error: "))

    def test_version_mismatch_keeps_exit_code_3(self) -> None:
        code, text = self._run_main_with({"mode": "final", "expectBlender": "5.2.0"})
        self.assertEqual(code, 3)
        self.assertEqual(text.count("[shotreview] error:"), 1)

    def test_success_exits_normally(self) -> None:
        code, text = self._run_main_with({"mode": "final"})
        self.assertIsNone(code)
        self.assertNotIn("error:", text)

    def test_no_expectation_no_check(self) -> None:
        self.assertEqual(self.rs.blender_version_problem(None, (5, 2, 0)), (None, None))
        self.assertEqual(self.rs.blender_version_problem("5.3.0", (5, 3, 0)), (None, None))


if __name__ == "__main__":
    unittest.main()
