from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest import TestCase
from unittest.mock import Mock, call, patch

from app.downloader.client.qbittorrent import Qbittorrent, qbittorrentapi


class FakeQbittorrentApiClient:
    def __init__(self, response):
        self.response = response
        self.kwargs = None

    def torrents_add(self, **kwargs):
        self.kwargs = kwargs
        return self.response


class QbittorrentClientTest(TestCase):
    @patch("app.downloader.client.qbittorrent.time")
    @patch.object(qbittorrentapi, "Client")
    def test_readers_share_reconnect_and_back_off_after_repeated_outages(self, factory, clock):
        api = factory.return_value
        clock.monotonic.return_value = 0
        api.auth_log_in.side_effect = [qbittorrentapi.APIConnectionError(), TimeoutError(), None]
        client = Qbittorrent({"qbhost": "qbittorrent", "qbport": 8080})
        clock.monotonic.return_value = 10
        self.assertEqual(client.get_torrents(), ([], True))
        clock.monotonic.return_value = 19
        self.assertFalse(client.get_status())
        self.assertEqual(api.auth_log_in.call_count, 2)
        api.torrents_info.assert_not_called()

        started, release = Event(), Event()

        def version():
            started.set()
            self.assertTrue(release.wait(5))
            return "v5.3.2"

        api.app_version.side_effect = version
        api.torrents_info.return_value = [{"hash": "a" * 40}]
        clock.monotonic.return_value = 20
        with ThreadPoolExecutor(max_workers=2) as pool:
            downloading = pool.submit(client.get_downloading_torrents)
            self.assertTrue(started.wait(5))
            completed = pool.submit(client.get_completed_torrents)
            release.set()
            self.assertEqual(downloading.result(), api.torrents_info.return_value)
            self.assertEqual(completed.result(), api.torrents_info.return_value)
        self.assertEqual(api.auth_log_in.call_count, 3)
        self.assertEqual(client.ver, "v5.3.2")

    @patch("app.downloader.client.qbittorrent.time")
    @patch.object(qbittorrentapi, "Client")
    def test_rejected_logins_are_not_retried_by_polling(self, factory, clock):
        for error in (qbittorrentapi.LoginFailed(), qbittorrentapi.HTTP403Error()):
            with self.subTest(error=type(error).__name__):
                api = factory.return_value
                api.reset_mock()
                api.auth_log_in.side_effect = error
                clock.monotonic.return_value = 0
                client = Qbittorrent({"qbhost": "qbittorrent", "qbport": 8080})
                clock.monotonic.return_value = 3600
                self.assertEqual(client.get_torrents(), ([], True))
                self.assertFalse(client.get_status())
                api.auth_log_in.assert_called_once()
                api.torrents_info.assert_not_called()

    def test_add_uses_downloaders_initial_state_field(self):
        for version, field, values in (("v5.3.1", "stopped", ("true", "false")),
                                       ("v4.6.7", "is_paused", (True, False))):
            for paused, value in zip((True, False), values):
                with self.subTest(version=version, paused=paused):
                    client = self.build_client("Ok.")
                    client.ver = version
                    self.assertTrue(client.add_torrent(b"torrent", is_paused=paused))
                    params = client.qbc.kwargs
                    self.assertEqual({k: params[k] for k in ("stopped", "is_paused") if k in params},
                                     {field: value})

    def test_add_checks_json_result_from_qbittorrent_53(self):
        for failures in (0, 1):
            client = self.build_client('{"failure_count":%d}' % failures)
            client.ver = "v5.3.1"
            self.assertEqual(client.add_torrent(b"torrent"), failures == 0)

    def test_v5_start_stop_use_only_requested_hashes(self):
        client = self.build_client("")
        client.qbc = Mock()
        client.qbc._post.return_value.ok = True
        client.ver = "v5.3.1"
        digest = "d" * 40
        self.assertTrue(client.stop_torrents(digest))
        self.assertTrue(client.start_torrents([digest, "b" * 40]))
        self.assertFalse(client.start_torrents([]))
        self.assertEqual(client.qbc.mock_calls, [
            call._post(_name="torrents", _method="stop", data={"hashes": digest}),
            call._post(_name="torrents", _method="start", data={"hashes": digest + "|" + "b" * 40}),
        ])

    def test_v4_uses_legacy_controls(self):
        client = self.build_client("")
        client.qbc = Mock()
        client.ver = "v4.6.7"
        client.stop_torrents("a" * 40)
        client.start_torrents("a" * 40)
        client.qbc.torrents_pause.assert_called_once_with(torrent_hashes="a" * 40)
        client.qbc.torrents_resume.assert_called_once_with(torrent_hashes="a" * 40)
        client.qbc._post.assert_not_called()

    def build_client(self, response):
        client = object.__new__(Qbittorrent)
        client.qbc = FakeQbittorrentApiClient(response)
        client._auto_management = False
        return client

    def test_add_torrent_accepts_legacy_ok_response(self):
        self.assertTrue(self.build_client("Ok.").add_torrent("magnet:?xt=urn:btih:test"))

    def test_add_torrent_accepts_empty_success_response(self):
        self.assertTrue(self.build_client("").add_torrent("magnet:?xt=urn:btih:test"))

    def test_add_torrent_rejects_explicit_failure_response(self):
        self.assertFalse(self.build_client("Fails.").add_torrent("magnet:?xt=urn:btih:test"))

