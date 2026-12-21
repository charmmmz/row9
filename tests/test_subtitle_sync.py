"""Offline checks for the shared timing worker and its two refresh clients."""

import json
import os
import random
import shutil
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from unittest import TestCase, skipUnless
from unittest.mock import Mock, patch

from app import subtitle_sync as sync
from app.mediaserver.client.emby import Emby
from app.mediaserver.client.jellyfin import Jellyfin
from app.subtitle_files import SubtitleError


class SubtitleSync(TestCase):
    def test_compare_times_measures_consecutive_groups_and_never_guesses_for_missing_cues(self):
        from app.subtitle_offset import compare_times
        rows = [(1, 2), (1, 2), (8, 10), (12, 14)]

        def cues(pairs):
            return "".join(f"{i}\r\n00:00:{a:02},000 --> 00:00:{b:02},000\r\n"
                           "文字 00:00:00,888\r\n\r\n" for i, (a, b) in enumerate(pairs)).encode("utf-16")

        before = cues(rows)
        after = cues([(2, 3), (2, 3), (8, 10), (11, 13)])
        self.assertEqual(compare_times(before, after, ".srt"), {
            "total": 4, "changed": 3, "resized": 0, "min_ms": -1000, "max_ms": 1000,
            "segments": [{"first": 1, "start_ms": 1000, "count": 2, "offset_ms": 1000},
                         {"first": 3, "start_ms": 8000, "count": 1, "offset_ms": 0},
                         {"first": 4, "start_ms": 12000, "count": 1, "offset_ms": -1000}],
        })
        self.assertIsNone(compare_times(before, cues(rows[:3]), ".srt"))
        self.assertIsNone(compare_times(b"bad", b"bad", ".srt"))
        self.assertEqual(compare_times(before, before, ".srt")["changed"], 0)
        drift = compare_times(cues([(0, 1)] * 15), cues([(i, i + 1) for i in range(15)]), ".srt")
        self.assertNotIn("segments", drift)
        self.assertEqual((drift["max_ms"], drift["changed"]), (14000, 14))

    def test_compare_times_excludes_comments_and_detects_duration_changes(self):
        from app.subtitle_offset import compare_times
        original = ("Dialogue: 0,0:00:02.00,0:00:03.50,Default,,0,0,0,,字幕\n"
                    "Comment: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,注释").encode("utf-8-sig")
        result = original.replace(b"02.00", b"01.05").replace(b"03.50", b"03.45")
        for ext in (".ass", ".ssa"):
            self.assertEqual(compare_times(original, result, ext), {
                "total": 1, "changed": 1, "resized": 1, "min_ms": -950, "max_ms": -50})

    def test_manual_adjustment_preserves_encoding_text_and_cue_duration(self):
        from app.subtitle_offset import shifted
        srt = "1\r\n00:00:59,500 --> 00:01:01,021\r\n原文 00:00:01,000\r\n"
        for codec in ["utf-16", "utf-8-sig", "gb18030"]:
            self.assertEqual(shifted(srt.encode(codec), ".srt", 1240).decode(codec),
                             srt.replace("00:00:59,500", "00:01:00,740")
                             .replace("00:01:01,021", "00:01:02,261"))
        ass = b"Dialogue: 0,0:01:02.50,0:01:04.70,Default,,0,0,0,,sample"
        for ext in (".ass", ".ssa"):
            self.assertIn(b"0:01:01.64,0:01:03.84", shifted(ass, ext, -860))
            with self.assertRaises(SubtitleError):
                shifted(ass, ext, 19)
        with self.assertRaises(SubtitleError):
            shifted(srt.encode(), ".srt", -60000)
        with self.assertRaises(SubtitleError):
            shifted(srt.encode() + b"\n00:bad --> 0", ".srt", 150)

    original = "1\n00:00:01,000 --> 00:00:02,000\n简体中文\n".encode()
    corrected = original.replace(b"00:00:0", b"00:00:1")

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name).resolve()
        self.video = self.folder / "Film 电影.mkv"
        self.video.write_bytes(b"video")
        self.sub = self.video.with_suffix(".zh-CN.srt")
        self.sub.write_bytes(self.original)
        self.output = self.video.with_suffix(".校时版.zh-CN.srt")
        self.patch(sync, "Config").return_value.get_config_path.return_value = str(self.folder)
        self.refresh = self.patch(sync, "_refresh")
        self.patch(sync, "_recent", sync.OrderedDict())
        self.addCleanup(self.wait)

    def patch(self, obj, name, *args, **kwargs):
        p = patch.object(obj, name, *args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def wait(self, timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            with sync._lock:
                if not sync._active:
                    return
            time.sleep(0.01)
        self.fail("timing queue did not finish")

    def enqueue(self, sub=None):
        return sync.submit(self.video, sub or self.sub, item_id="episode-123", server="Jellyfin")

    def fake(self, *, code=0, output=None, hook=None, **report):
        self.patch(sync, "available", return_value=True)

        def run(args, **options):
            self.assertEqual(args[:2], ["lapse", str(self.video)])
            self.assertIn("--no-sidecar", args)
            self.assertIn("--no-backup", args)
            self.assertNotIn("--force", args)
            self.assertNotEqual(Path(args[2]).parent, self.folder)
            target = Path(args[args.index("--output") + 1])
            self.assertEqual(target.parent, Path(options["cwd"]))
            if hook:
                hook()
            target.write_bytes(output if output is not None else self.corrected)
            data = {"mode": "auto/shifted", "offset_ms": 10000, "confidence": .93, "verdict": "solid",
                    "written": True, "unchanged": False, **report}
            return subprocess.CompletedProcess(args, code, json.dumps(data).encode())

        return self.patch(sync.subprocess, "run", side_effect=run)

    def test_serial_worker_deduplicates_and_rechecks_waiting_file(self):
        started, release = threading.Event(), threading.Event()
        proc = self.fake(hook=lambda: (started.set(), release.wait(4)))
        other = self.video.with_suffix(".zh-TW.srt")
        other.write_bytes(self.original)
        self.assertIsNone(sync.status(self.video, self.sub))
        self.assertEqual(self.enqueue(), {"state": "queued"})
        try:
            self.assertTrue(started.wait(2))
            self.assertEqual(self.enqueue(), {"state": "running"})
            self.assertEqual(self.enqueue(other), {"state": "queued"})
            self.assertEqual(self.enqueue(other), {"state": "queued"})
            other.write_bytes(b"replacement")
            self.assertIsNone(sync.status(self.video, other))
        finally:
            release.set()
        self.wait()
        self.assertEqual(proc.call_count, 1)
        self.assertEqual(self.refresh.call_count, 1)
        self.assertEqual(self.refresh.call_args.args[0].item_id, "episode-123")
        self.assertEqual(self.sub.read_bytes(), self.original)
        self.assertEqual(self.output.read_bytes(), self.corrected)
        self.assertEqual(self.video.read_bytes(), b"video")
        sync._recent.clear()
        self.assertEqual(self.enqueue(), {"state": "synced", "confidence": .93,
                                          "offset_ms": 10000, "output": self.output.name})
        self.output.write_bytes(b"changed outside Row 9")
        self.assertIsNone(sync.status(self.video, self.sub))
        self.assertEqual(self.enqueue()["state"], "queued")
        self.wait()
        result = sync.status(self.video, self.sub)
        self.assertEqual((self.folder / result["output"]).read_bytes(), self.corrected)
        self.assertEqual(self.output.read_bytes(), b"changed outside Row 9")

    def test_stopping_running_and_queued_work_never_publishes_or_cancels_a_retry(self):
        started, release = threading.Event(), threading.Event()
        proc = self.fake(hook=lambda: (started.set(), release.wait(4)))
        second = self.video.with_suffix(".zh-TW.srt")
        second.write_bytes(self.original)
        first_key = sync.pair_key(self.video, self.sub)
        self.enqueue()
        try:
            self.assertTrue(started.wait(2))
            self.enqueue(second)
            second_key = sync.pair_key(self.video, second)
            old = sync.stop_token(first_key)
            with self.assertRaises(SubtitleError):
                sync.stop(first_key, sync.stop_token(second_key))
            sync.stop(first_key, old)
            sync.stop(second_key, sync.stop_token(second_key))
            self.assertEqual(sync.status(self.video, self.sub)["state"], "stopping")
        finally:
            release.set()
        self.wait()
        self.assertEqual(proc.call_count, 1)
        self.assertEqual(sync.status(self.video, self.sub)["state"], "stopped")
        self.assertEqual(sync.status(self.video, second)["state"], "stopped")
        self.assertFalse(self.output.exists())
        self.refresh.assert_not_called()
        self.enqueue()
        with self.assertRaises(SubtitleError):
            sync.stop(first_key, old)
        self.wait()
        self.assertTrue(self.output.exists())

    def test_review_timeout_and_noop_never_publish_even_if_cli_writes(self):
        for i, (fields, state) in enumerate([
            (dict(code=3, verdict="unsure"), "review"),
            (dict(code=2, verdict="nothing"), "review"),
            (dict(verdict="unsure"), "review"),
            (dict(output=b"corrupted"), "review"),
            (dict(offset_ms=40), "aligned"),
            (dict(output=self.original), "aligned"),
            (dict(written=False, unchanged=True), "aligned"),
            (dict(code=1), "failed"),
            (dict(written=False), "failed"),
            (dict(hook=lambda: (_ for _ in ()).throw(subprocess.TimeoutExpired("lapse", 1))), "failed"),
        ]):
            with self.subTest(fields=fields):
                sub = self.video.with_suffix(f".zh-CN.{i}.srt")
                sub.write_bytes(self.original)
                self.fake(**fields)
                self.enqueue(sub)
                self.wait()
                self.assertEqual(sync.status(self.video, sub)["state"], state)
                self.assertEqual(sub.read_bytes(), self.original)
        self.assertFalse(list(self.folder.glob("*.校时版*")))
        self.refresh.assert_not_called()

    def test_safe_copy_even_when_original_has_another_link_and_refresh_fails(self):
        self.fake(mode="auto/recut")
        self.refresh.side_effect = RuntimeError("offline")
        backup = self.folder / "keep.srt"
        os.link(self.sub, backup)
        trap = self.folder / "unrelated"
        trap.write_bytes(b"private")
        self.output.symlink_to(trap)
        self.enqueue()
        self.wait()
        result = sync.status(self.video, self.sub)
        self.assertEqual(result["state"], "synced")
        self.assertNotIn("offset_ms", result)
        self.assertEqual((self.folder / result["output"]).read_bytes(), self.corrected)
        self.assertEqual(backup.read_bytes(), self.original)
        self.assertTrue(self.sub.samefile(backup))
        self.assertTrue(self.output.is_symlink())
        self.assertEqual(trap.read_bytes(), b"private")

    def test_replaced_video_or_subtitle_is_not_a_target(self):
        for target in (self.video, self.sub):
            self.fake(hook=lambda: target.write_bytes(b"changed"))
            self.enqueue()
            self.wait()
            self.assertIsNone(sync.status(self.video, self.sub))
            self.assertFalse(self.output.exists())
            target.write_bytes(b"video" if target == self.video else self.original)
        self.refresh.assert_not_called()

    def test_binding_to_the_exact_sibling_and_real_server_item(self):
        proc = self.fake()
        other = self.video.with_suffix(".4K.zh.srt")
        other.write_bytes(self.original)
        self.video.with_suffix(".4K.mkv").touch()
        self.enqueue(other)
        self.wait()
        self.assertEqual(sync.status(self.video, other)["state"], "failed")
        self.output.write_bytes(self.corrected)
        for f in [self.output, self.folder / "Wrong.srt", self.video.with_suffix(".zh.sup")]:
            with self.assertRaises(SubtitleError):
                self.enqueue(f)
        link = self.video.with_suffix(".zho.ass")
        link.symlink_to(self.sub)
        with self.assertRaises(SubtitleError):
            self.enqueue(link)
        with self.assertRaises(SubtitleError):
            sync.submit(self.video, self.sub, item_id="../Library", server="Jellyfin")
        proc.assert_not_called()

    def test_missing_binary_and_full_queue(self):
        self.patch(sync.shutil, "which", return_value=None)
        self.assertFalse(sync.available())
        self.assertEqual(self.enqueue(), {"state": "failed"})
        proc = self.fake()
        self.patch(sync, "_MAX_JOBS", 0)
        self.assertEqual(self.enqueue(), {"state": "failed"})
        self.assertIsNone(sync.status(self.video, self.sub))
        proc.assert_not_called()

    def test_reference_cache_is_per_video_and_does_not_reuse_another_subtitles_result(self):
        proc = self.fake()
        other = self.video.with_suffix(".zho.srt")
        other.write_bytes(self.original)
        with patch.dict(os.environ, {"LAPSE_CACHE": "inherited"}):
            self.enqueue()
            self.wait()
            result = sync.run_background(self.video, other, item_id="episode-123", server="Jellyfin",
                                         expected=sync.pair_key(self.video, other), stopped=threading.Event())
            self.assertEqual(result, "synced")
            self.assertEqual(os.environ["LAPSE_CACHE"], "inherited")
        self.assertEqual(proc.call_count, 2)
        first, second = proc.call_args_list
        path = Path(first.kwargs["env"]["LAPSE_CACHE"])
        self.assertEqual(path.parent, self.folder / "cache" / "lapse")
        self.assertEqual(second.kwargs["env"]["LAPSE_CACHE"], str(path))
        self.assertNotIn("--no-cache", second.args[0])
        self.assertNotEqual(sync.status(self.video, self.sub)["output"], sync.status(self.video, other)["output"])

        original = self.video.stat()
        new = self.folder / "replacement"
        new.write_bytes(b"other")
        os.utime(new, ns=(original.st_atime_ns, original.st_mtime_ns))
        new.replace(self.video)
        self.assertNotEqual(sync._reference_cache(self.video), path)

    def test_invalid_reference_directory_falls_back_without_touching_symlink(self):
        outside = self.folder / "elsewhere"
        outside.mkdir()
        (self.folder / "cache").mkdir()
        (self.folder / "cache" / "lapse").symlink_to(outside, target_is_directory=True)
        proc = self.fake()
        self.enqueue()
        self.wait()
        self.assertIn("--no-cache", proc.call_args.args[0])
        self.assertEqual(self.output.read_bytes(), self.corrected)
        self.assertEqual(list(outside.iterdir()), [])

    def test_reference_pruning_keeps_recent_and_active_entries_and_unrelated_files(self):
        self.patch(sync, "_next_trim", 0)
        self.patch(sync, "_MAX_REFERENCES", 2)
        root = self.folder / "cache" / "lapse"
        old, recent, current = [root / (n * 64) for n in "abc"]
        for stamp, directory in enumerate((current, old, recent), start=1):
            directory.mkdir(parents=True)
            (directory / ("0" * 16 + ".spans")).write_bytes(b"cache")
            os.utime(directory, (stamp, stamp))
        keep = root / "other.sqlite3"
        keep.write_bytes(b"unrelated")
        sync._trim_references(root, current)
        self.assertEqual(set(root.iterdir()), {current, recent, keep})

    @skipUnless(shutil.which("lapse") and shutil.which("ffmpeg"), "requires bundled media tools")
    def test_real_cli_with_embedded_reference(self):
        self.assertTrue(sync.available())
        # Unevenly spaced cues avoid a false periodic match. No film or network needed.
        rng = random.Random(17)
        def timestamp(ms):
            return f"00:{ms // 60000:02}:{ms // 1000 % 60:02},{ms % 1000:03}"

        ref, original = [], []
        for index in range(1, 151):
            start = index * 4200 + rng.randrange(50, 1900)
            end = start + rng.randrange(600, 2200)
            for cues, shift, line in [(ref, 12000, "Reference"), (original, 0, "中文")]:
                cues.append(f"{index}\n{timestamp(start+shift)} --> {timestamp(end+shift)}\n{line}\n\n")
        expected = "".join(ref).replace("Reference", "中文").encode()
        reference = self.folder / "reference.srt"
        reference.write_text("".join(ref))
        self.sub.write_text("".join(original))
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=1:duration=650",
                        "-i", str(reference), "-map", "0:v", "-map", "1:s", "-c:v", "mpeg4", "-c:s", "srt",
                        "-metadata:s:s:0", "language=eng", str(self.video)], timeout=45, check=True)
        self.enqueue()
        self.wait(60)
        result = sync.status(self.video, self.sub)
        self.assertEqual(result["state"], "synced", result)
        self.assertEqual(result["offset_ms"], 12000)
        self.assertEqual(self.output.read_bytes(), expected)
        self.assertEqual(self.sub.read_text(), "".join(original))

        # A different file and shift must reuse the embedded timing, not the first offset.
        spans, = (self.folder / "cache" / "lapse").glob("*/*.spans")
        stored = spans.read_bytes()
        self.assertTrue(stored)
        os.utime(spans, (1, 1))
        sync._recent.clear()
        second = self.video.with_suffix(".zho.srt")
        from app.subtitle_offset import shifted
        second.write_bytes(shifted(self.sub.read_bytes(), ".srt", 5000))
        self.enqueue(second)
        self.wait(60)
        result = sync.status(self.video, second)
        self.assertEqual(result["state"], "synced", result)
        self.assertEqual(result["offset_ms"], 7000)
        self.assertEqual((self.folder / result["output"]).read_bytes(), expected)
        self.assertGreater(spans.stat().st_mtime, 1)
        self.assertEqual(spans.read_bytes(), stored)


class RefreshItem(TestCase):
    def test_only_selected_movie_or_episode_is_refreshed_without_redirects(self):
        for client, path in [(Jellyfin, "Items/film-12/Refresh"), (Emby, "emby/Items/film-12/Refresh")]:
            with self.subTest(client=client), patch(client.__module__ + ".RequestUtils") as request:
                api = object.__new__(client)
                api._apikey, api._host = "private", "http://nas/"
                post = request.return_value.post_res
                post.return_value = Mock(status_code=204)
                self.assertFalse(api.refresh_item("../Library"))
                self.assertTrue(api.refresh_item("film-12"))
                post.assert_called_once()
                self.assertEqual(post.call_args.args[0].split("?")[0], api._host + path)
                self.assertNotIn("private", post.call_args.args[0])
                self.assertFalse(post.call_args.kwargs["allow_redirects"])
                post.return_value = Mock(status_code=302)
                self.assertFalse(api.refresh_item("film-12"))
