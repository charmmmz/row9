from unittest import TestCase

from app.download_state import DownloadState, torrent_state


class DownloadStateTests(TestCase):
    def test_remaining_bytes_and_missing_metadata_block_completion(self):
        for qb, row in ((True, dict(state="forcedUP", progress=1, amount_left=1)),
                        (False, dict(status=6, percentDone=1, leftUntilDone=10)),
                        (False, dict(status=6, percentDone=1, metadataPercentComplete=.8))):
            self.assertIsNone(torrent_state(row, qb=qb).activity)

    def test_qb_queue_controls_and_timeline_have_different_completion_rules(self):
        cases = [
            ("forcedMetaDL", 1, "Metadata", False, "running"),
            ("queuedDL", 0, "Queued", False, "queued"),
            ("stoppedDL", .2, "Stoped", False, "paused"),
            ("stoppedUP", 1, "Stoped", True, "complete"),
            ("queuedUP", 1, "Queued", True, "complete"),
            ("checkingUP", 1, "Checking", True, None),
            ("moving", 1, "Checking", True, None),
            ("missingFiles", .7, "Error", False, "download_error"),
            ("uploading", .99999, "Downloading", False, None),
            ("uploading", 1, "Seeding", True, "complete"),
            ("unknown", .5, "Downloading", False, None),
        ]
        for code, fraction, queue, complete, activity in cases:
            with self.subTest(code=code, fraction=fraction):
                state = torrent_state({"state": code, "progress": fraction}, qb=True)
                self.assertEqual((state.state, state.complete, state.activity), (queue, complete, activity))

    def test_transmission_status_and_metadata(self):
        cases = [
            (0, .1, "Stoped", "paused"),
            (1, 1, "Checking", None),
            (3, .2, "Queued", "queued"),
            (4, .345, "Downloading", "running"),
            (5, 1, "Queued", "complete"),
            (6, 1, "Seeding", "complete"),
        ]
        for code, fraction, queue, activity in cases:
            with self.subTest(code=code):
                state = torrent_state({"status": code, "percentDone": fraction}, qb=False)
                self.assertEqual((state.state, state.activity, state.percent), (queue, activity, fraction * 100))
        pending = torrent_state({"status": 4, "metadataPercentComplete": .2}, qb=False)
        self.assertEqual((pending.state, pending.metadata, pending.complete), ("Metadata", True, False))
        self.assertEqual(torrent_state({"status": 4, "error": 3}, qb=False).activity, "download_error")

    def test_mobile_input_is_percent_and_supports_legacy_completion_labels(self):
        for value in (1, 99.99, None, "unknown"):
            self.assertFalse(DownloadState.from_mobile({"progress": value}).complete)
        self.assertTrue(DownloadState.from_mobile({"progress": "100"}).complete)
        for state in ("Finished", "Complete", "Completed", "Seeding", "seed_pending"):
            self.assertTrue(DownloadState.from_mobile({"state": state}).complete)
