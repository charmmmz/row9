import hashlib
import json
import sqlite3
import struct
import tempfile
import threading
import time
from contextlib import closing
from io import BytesIO
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from PIL import Image, ImageDraw
from flask import Response

from app.media.framing import (CachedFrame, FrameCache, attach_frame, contrast_region, detect, face_region,
                               hybrid_region, portrait_region, semantic_region)


def image_bytes(size=(160, 90), color="gray"):
    stream = BytesIO()
    Image.new("RGB", size, color).save(stream, "JPEG")
    return stream.getvalue()


class SmartFramingTest(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cache = FrameCache(Path(tmp.name) / "frames.sqlite3", "http://ml:3003")
        self.addCleanup(self.cache._worker.shutdown)

    def test_group_bounds_ignore_background_faces_and_weak_hits(self):
        answer = {"imageWidth": 1000, "imageHeight": 500, "facial-recognition": {
            "boxes": [[120, 300, 210, 390], [620, 80, 700, 160], [0, 0, 20, 23], [750, 0, 940, 220]],
            "scores": [.83, .9, .92, .57]}}
        self.assertEqual(face_region(answer), [.07, .06, .75, .86])
        answer["facial-recognition"]["scores"] = [0] * 4
        self.assertIsNone(face_region(answer))
        answer["facial-recognition"] = {"boxes": [[230, -140, 720, 410]], "scores": [.61]}
        self.assertEqual(face_region(answer), [.18, 0, .77, .9])

    def test_small_face_exception_is_limited_to_a_single_confident_detection(self):
        # Actual 780px preview of Forrest Gump: 27px wide, just below the old 3.5% cutoff.
        small = [519, 162, 546, 200]
        result = {"imageWidth": 780, "imageHeight": 439}

        def region(boxes, scores):
            return face_region({**result, "facial-recognition": {"boxes": boxes, "scores": scores}})

        self.assertEqual(region([small], [.8588867]), [.61538, .26902, .75, .53558])
        self.assertIsNone(region([small], [.79]))
        self.assertIsNone(region([[519, 162, 530, 200]], [.95]))
        self.assertIsNone(region([[519, 162, 546, 177]], [.95]))
        self.assertIsNone(region([small, [210, 70, 235, 100]], [.86, .92]))
        lead = [150, 70, 220, 145]
        self.assertEqual(region([lead, small], [.76, .86]), region([lead], [.76]))

    def test_distant_group_needs_two_similar_faces_and_one_strong_detection(self):
        # Wild Horse Nine, from the detector's 780 x 439 preview.
        left, right = [243, 278, 260, 302], [357, 293, 373, 314]

        def group(a, b, scores=(.8164, .7241)):
            return face_region({"imageWidth": 780, "imageHeight": 439,
                                "facial-recognition": {"boxes": [a, b], "scores": scores}})

        self.assertEqual(group(left, right), [.26154, .53326, .52821, .79526])
        self.assertEqual(group(right, left, (.7241, .8164)), group(left, right))
        self.assertIsNone(group(left, right, (.79, .77)))
        self.assertIsNone(group(left, right, (.83, .69)))
        self.assertIsNone(group(left, [357, 80, 373, 101]))
        self.assertIsNone(group(left, [357, 293, 370, 314]))
        self.assertIsNone(group(left, [357, 260, 373, 310]))

    def test_portrait_prefers_one_face_and_leaves_chin_and_hair_in_the_circle(self):
        result = {"imageWidth": 200, "imageHeight": 300, "facial-recognition": {
            "boxes": [[58, 130, 142, 230], [0, 40, 47, 97], [4, 20, 190, 205]],
            "scores": [.86, .99, .48]}}
        l, t, r, b = portrait_region(result)
        side = (b - t) * 300
        self.assertAlmostEqual(side, (r - l) * 200, delta=.005)
        self.assertAlmostEqual((l + r) / 2, .5)
        self.assertAlmostEqual((130 + 36 - t * 300) / side, .42, places=4)
        self.assertGreater(b * 300, 230)
        self.assertLess(t * 300, 130)
        result["facial-recognition"] = {"boxes": [[165, 260, 200, 300]], "scores": [.9]}
        self.assertEqual(portrait_region(result), [.5, .66667, 1, 1])
        result["facial-recognition"] = {"boxes": [[12, 40, 20, 51], [float('nan'), 0, 200, 200]],
                                       "scores": [.95, .9]}
        self.assertIsNone(portrait_region(result))

    def portrait_cache(self, endpoint="http://ml:3003"):
        cache = FrameCache(self.cache.path, endpoint, "/run/test.sock", portrait=True)
        self.addCleanup(cache._worker.shutdown)
        return cache

    def test_portrait_uses_detection_only_and_reuses_the_crop_and_no_face_results(self):
        data = image_bytes((185, 278))
        other = image_bytes((185, 278), color="black")
        cache = self.portrait_cache()
        box = [.1, .2, .9, .73237]
        with patch("app.media.framing.portrait_cache", return_value=cache), \
                patch("app.media.framing.detect", side_effect=[box, None]) as ml, \
                patch("app.media.framing.semantic_region") as focus, \
                patch("app.media.framing.contrast_region") as contrast:
            self.assertIsNone(self.portrait_cache(endpoint="").lookup(data))
            self.assertIsNone(self.analyze(self.cache, data))
            ml.assert_not_called()
            response = attach_frame(Response(data), data, portrait=True)
            self.assertEqual(response.data, data)
            self.assertEqual(json.loads(response.headers["X-Row9-Frame"]), box)
            self.assertTrue(ml.call_args.kwargs["portrait"])
            self.assertEqual(self.portrait_cache().lookup(data), box)
            for _ in range(2):
                response = attach_frame(Response(other), other, portrait=True)
                self.assertNotIn("X-Row9-Frame", response.headers)
                self.assertEqual(response.data, other)
            self.assertEqual(ml.call_count, 2)
            focus.assert_not_called()
            contrast.assert_not_called()

    def test_slow_portrait_analysis_is_deduplicated_and_available_on_next_load(self):
        data = image_bytes((185, 278))
        cache = self.portrait_cache()
        box = [.1, .2, .9, .73237]
        release = threading.Event()

        def cold(*args, **kwargs):
            release.wait(3)
            return box

        with patch("app.media.framing.detect", side_effect=cold) as ml:
            try:
                self.assertIsNone(cache.lookup(data))
                self.assertIsNone(cache.lookup(data))
            finally:
                release.set()
            cache._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(cache.lookup(data), box)
            ml.assert_called_once()

    def test_portrait_outage_falls_back_and_retries_early(self):
        cache = self.portrait_cache()
        with patch("app.media.framing.detect", side_effect=ValueError) as ml:
            for tone in ["black", "white"]:
                self.assertIsNone(cache.lookup(image_bytes((185, 185), tone)))
            ml.assert_called_once()
            with closing(sqlite3.connect(cache.path)) as db:
                self.assertLessEqual(db.execute("SELECT max(expires) FROM framing").fetchone()[0], time.time() + 300)

    def test_detection_only_sends_preview_without_credentials_or_redirects(self):
        with patch("app.media.framing.requests.Session") as session:
            client = session.return_value.__enter__.return_value
            client.post.return_value = Mock(status_code=200, json=lambda: {
                "imageWidth": 200, "imageHeight": 100, "facial-recognition": {"boxes": [], "scores": []}})
            self.assertIsNone(detect(Image.new("RGB", (200, 100)), "http://ml:3003/"))
            self.assertFalse(client.trust_env)
            self.assertEqual(client.post.call_args.args, ("http://ml:3003/predict",))
            args = client.post.call_args.kwargs
            self.assertFalse(args["allow_redirects"])
            self.assertEqual(set(json.loads(args["data"]["entries"])["facial-recognition"]), {"detection"})
            result = {"imageWidth": 185, "imageHeight": 278,
                      "facial-recognition": {"boxes": [[48, 130, 128, 228]], "scores": [.93]}}
            client.post.return_value = Mock(status_code=200, json=lambda: result)
            crop = detect(Image.new("RGB", (185, 278)), "http://ml:3003", portrait=True)
            self.assertEqual(crop, portrait_region(result))
            self.assertEqual(client.post.call_args.kwargs["data"], args["data"])

    def test_nonblocking_and_deduplicated_with_persistent_results(self):
        started, release = threading.Event(), threading.Event()
        box = [.25, .1, .7, .9]

        def sample(*_, portrait):
            self.assertFalse(portrait)
            started.set()
            release.wait(3)
            return box

        data = image_bytes()
        with patch("app.media.framing.detect", side_effect=sample) as inference, \
                patch("app.media.framing.frame_cache", return_value=self.cache):
            self.assertIsNone(self.cache.lookup(data))
            self.assertTrue(started.wait(2))
            response = attach_frame(Response(data), data)
            self.assertNotIn("X-Row9-Frame", response.headers)
            self.assertEqual(response.data, data)
            release.set()
            self.cache._worker.submit(lambda: None).result(timeout=3)
            ready = attach_frame(Response(data), data)
            self.assertEqual(json.loads(ready.headers["X-Row9-Frame"]), box)
            self.assertEqual(ready.data, data)
            self.assertIn("private", ready.headers["Cache-Control"])
            inference.assert_called_once()
            other = FrameCache(self.cache.path, self.cache.endpoint)
            self.addCleanup(other._worker.shutdown)
            self.assertEqual(other.lookup(data), box)
            self.assertIsNone(other.lookup(image_bytes(color="white")))
            other._worker.shutdown()

    def test_no_face_fallback_and_offline_detector(self):
        photo = Image.new("RGB", (480, 280), "black")
        draw = ImageDraw.Draw(photo)
        for x in range(330, 450, 17):
            draw.line((x, 20, x, 140), fill="white", width=6)
        l, t, r, b = contrast_region(photo)
        self.assertGreater(l + r, 1)
        self.assertLess(t + b, 1)
        with patch("app.media.framing.detect", side_effect=ValueError) as ml:
            for data in [b"broken", image_bytes((90, 160)), image_bytes(), image_bytes(color="white")]:
                self.assertIsNone(self.cache.lookup(data))
            self.cache._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(self.cache.lookup(image_bytes()), [0, 0, 1, 1])
            ml.assert_called_once()

    def test_storage_failure_does_not_break_images(self):
        with patch("app.media.framing.frame_cache", side_effect=OSError):
            self.assertEqual(attach_frame(Response(b"still"), b"still").data, b"still")

    def test_semantics_can_expand_but_never_crop_face_groups(self):
        faces = [.30, .25, .70, .75]
        self.assertEqual(hybrid_region(faces, [.4, .4, .6, .6], True), faces)
        self.assertEqual(hybrid_region(faces, [0, 0, 1, 1], True), [.19, .14, .81, .86])
        self.assertEqual(hybrid_region(faces, [.4, .1, .95, .6], True), [.3, .1, .92, .75])
        self.assertEqual(hybrid_region([0, 0, 1, 1], [.2, .1, .8, .9], False), [.15, .075, .85, .925])

    def test_local_framing_protocol_is_bounded_and_checks_the_box(self):
        with patch("app.media.framing.socket.socket") as sock:
            client = sock.return_value.__enter__.return_value
            stream = client.makefile.return_value.__enter__.return_value
            image = Image.new("RGB", (480, 270), "red")
            stream.read.return_value = struct.pack("!4f", .25, 0, .75, 1)
            self.assertEqual(semantic_region(image, "/run/test.sock", True), (.25, 0, .75, 1))
            self.assertEqual(client.sendall.call_args.args[0], b"R9F1\x01" + b"\xff\0\0" * 384 ** 2)
            stream.read.assert_called_once_with(16)
            for box in [(0, 0, .8, float("nan")), (-.1, 0, 1, 1), (.7, 0, .3, 1)]:
                stream.read.return_value = struct.pack("!4f", *box)
                with self.assertRaises(ValueError):
                    semantic_region(image, "/run/test.sock", False)

    def hybrid_cache(self):
        cache = FrameCache(self.cache.path, self.cache.endpoint, "/run/test.sock")
        self.addCleanup(cache._worker.shutdown)
        return cache

    def analyze(self, cache, data):
        self.assertIsNone(cache.lookup(data))
        cache._worker.submit(lambda: None).result(timeout=3)
        return cache.lookup(data)

    def test_hybrid_uses_independent_cache_and_no_face_blend(self):
        hybrid = self.hybrid_cache()
        data = image_bytes()
        with patch("app.media.framing.detect", return_value=None) as detect_faces, \
                patch("app.media.framing.semantic_region", return_value=(.2, .1, .8, .9)) as focus:
            self.assertEqual(self.analyze(self.cache, data), [0, 0, 1, 1])
            focus.assert_not_called()
            expected = [.15, .075, .85, .925]
            self.assertEqual(self.analyze(hybrid, data), expected)
            self.assertEqual(self.hybrid_cache().lookup(data), expected)
            self.assertEqual(hybrid.lookup(data, with_faces=True), CachedFrame(expected))
            hybrid._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(detect_faces.call_count, 2)
            self.assertEqual(self.cache.lookup(data), [0, 0, 1, 1])
            focus.assert_called_once()
            self.assertIs(focus.call_args.args[-1], False)

    def test_detail_reuses_group_before_semantic_expansion_and_accepts_older_cache(self):
        data = image_bytes()
        faces = [.30, .25, .70, .75]
        hybrid = self.hybrid_cache()
        with patch("app.media.framing.detect", return_value=faces) as detect_faces, \
                patch("app.media.framing.semantic_region", return_value=[0, 0, 1, 1]) as focus, \
                patch("app.media.framing.frame_cache", return_value=hybrid):
            scene = self.analyze(hybrid, data)
            self.assertNotEqual(scene, faces)
            ready = attach_frame(Response(data), data)
            self.assertEqual(json.loads(ready.headers["X-Row9-Frame"]), scene)
            self.assertEqual(json.loads(ready.headers["X-Row9-Faces"]), faces)
            detect_faces.assert_called_once()
            with closing(sqlite3.connect(hybrid.path)) as db, db:
                db.execute("DELETE FROM framing WHERE digest LIKE 'faces:%'")
            old = attach_frame(Response(data), data)
            self.assertEqual(json.loads(old.headers["X-Row9-Frame"]), scene)
            self.assertNotIn("X-Row9-Faces", old.headers)
            self.assertTrue(old.cache_control.no_store)
            hybrid._worker.submit(lambda: None).result(timeout=3)
            updated = attach_frame(Response(data), data)
            self.assertEqual(json.loads(updated.headers["X-Row9-Faces"]), faces)
            self.assertEqual(updated.cache_control.max_age, 300)
            self.assertEqual(hybrid.lookup(data, with_faces=True), CachedFrame(scene, faces))
            self.assertEqual(detect_faces.call_count, 2)
            focus.assert_called_once()

    def seed_legacy_faces(self, cache, data, group=None):
        key = "hybrid-v1:True:" + hashlib.sha256(data).hexdigest()
        scene = [.15383, .27506, .90494, .79794]
        expiry = int(time.time()) + 80 * 86400
        with closing(cache._open()) as db, db:
            db.executemany("INSERT INTO framing VALUES (?,?,?)", [
                (key, json.dumps(scene), expiry), ("faces:" + key, json.dumps(group), expiry)])
        return scene

    def test_pre_group_cache_only_rechecks_an_empty_face_list(self):
        cache = self.hybrid_cache()
        data, known = image_bytes(), image_bytes(color="black")
        group = [.26154, .53326, .52821, .79526]
        previous = self.seed_legacy_faces(cache, data, [])
        other = self.seed_legacy_faces(cache, known, group)
        with patch("app.media.framing.detect", return_value=group) as detect_faces, \
                patch("app.media.framing.semantic_region", return_value=group):
            self.assertEqual(cache.lookup(known, with_faces=True), CachedFrame(other, group))
            self.assertEqual(cache.lookup(data, with_faces=True), CachedFrame(previous, faces_pending=True))
            cache._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(self.hybrid_cache().lookup(data, with_faces=True), CachedFrame(group, group))
            detect_faces.assert_called_once()

    def test_legacy_negative_rechecked_once_and_recovered_crop_survives_reopening(self):
        cache = self.hybrid_cache()
        data = image_bytes()
        old = self.seed_legacy_faces(cache, data)
        faces = [.61538, .26902, .75, .53558]
        release = threading.Event()

        def recovered(*args, **kwargs):
            release.wait(3)
            return faces

        with patch("app.media.framing.detect", side_effect=recovered) as check, \
                patch("app.media.framing.semantic_region", return_value=faces) as focus, \
                patch("app.media.framing.frame_cache", return_value=cache):
            try:
                self.assertEqual(cache.lookup(data), old)  # discovery prefetch
                self.assertEqual(cache.lookup(data, with_faces=True), CachedFrame(old, faces_pending=True))
                self.assertTrue(attach_frame(Response(data), data).cache_control.no_store)
            finally:
                release.set()
            cache._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(self.hybrid_cache().lookup(data, with_faces=True), CachedFrame(faces, faces))
            ready = attach_frame(Response(data), data)
            self.assertEqual(json.loads(ready.headers["X-Row9-Frame"]), faces)
            self.assertEqual(json.loads(ready.headers["X-Row9-Faces"]), faces)
            check.assert_called_once()
            focus.assert_called_once()
            self.assertTrue(focus.call_args.args[-1])

    def test_failed_recheck_retries_and_confirmed_negative_keeps_scene_without_repeating(self):
        cache = self.hybrid_cache()
        data = image_bytes()
        scene = self.seed_legacy_faces(cache, data)
        pending = CachedFrame(scene, faces_pending=True)
        with patch("app.media.framing.detect", side_effect=[TimeoutError(), None]) as check, \
                patch("app.media.framing.semantic_region") as focus:
            self.assertEqual(cache.lookup(data, with_faces=True), pending)
            cache._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(cache.lookup(data, with_faces=True), pending)
            check.assert_called_once()
            cache._retry_after = 0
            self.assertEqual(cache.lookup(data, with_faces=True), pending)
            cache._worker.submit(lambda: None).result(timeout=3)
            reopened = self.hybrid_cache()
            self.assertEqual(reopened.lookup(data, with_faces=True), CachedFrame(scene))
            reopened._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(check.call_count, 2)
            focus.assert_not_called()

    def test_worker_outage_keeps_face_guard_and_retries(self):
        hybrid = self.hybrid_cache()
        faces = [.4, .2, .7, .6]
        data = image_bytes()
        with patch("app.media.framing.detect", return_value=faces), \
                patch("app.media.framing.semantic_region", side_effect=[TimeoutError(), (.3, .1, .75, .6)]) as focus:
            self.assertEqual(self.analyze(hybrid, data), faces)
            self.assertEqual(self.analyze(hybrid, image_bytes(color="black")), faces)
            self.assertEqual(focus.call_count, 1)
            with closing(sqlite3.connect(hybrid.path)) as db:
                self.assertLessEqual(db.execute("SELECT max(expires) FROM framing").fetchone()[0], time.time() + 300)
                db.execute("UPDATE framing SET expires=0")
                db.commit()
            hybrid._semantic_retry_after = 0
            self.assertEqual(self.analyze(hybrid, data), [.3, .1, .75, .6])
            self.assertIs(focus.call_args.args[-1], True)

    def test_old_scene_is_available_during_one_backfill_and_after_a_detector_failure(self):
        hybrid = self.hybrid_cache()
        data = image_bytes()
        with patch("app.media.framing.detect", return_value=None), \
                patch("app.media.framing.semantic_region", return_value=(.2, .2, .8, .8)):
            scene = self.analyze(hybrid, data)
        with closing(sqlite3.connect(hybrid.path)) as db, db:
            db.execute("DELETE FROM framing WHERE digest LIKE 'faces:%'")
        release = threading.Event()

        def unavailable(*args, **kwargs):
            release.wait(3)
            raise TimeoutError()

        with patch("app.media.framing.detect", side_effect=unavailable) as detect_faces, \
                patch("app.media.framing.semantic_region") as focus:
            try:
                for _ in range(3):
                    self.assertEqual(hybrid.lookup(data, with_faces=True), CachedFrame(scene, faces_pending=True))
            finally:
                release.set()
            hybrid._worker.submit(lambda: None).result(timeout=3)
            self.assertEqual(hybrid.lookup(data, with_faces=True), CachedFrame(scene, faces_pending=True))
            detect_faces.assert_called_once()
            focus.assert_not_called()

    def test_failed_detector_does_not_count_as_no_faces(self):
        with patch("app.media.framing.detect", side_effect=ValueError), \
                patch("app.media.framing.semantic_region") as focus:
            self.assertEqual(self.analyze(self.hybrid_cache(), image_bytes()), [0, 0, 1, 1])
            focus.assert_not_called()
