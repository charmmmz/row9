# -*- coding: utf-8 -*-

from unittest import TestCase
from unittest.mock import patch
from pathlib import Path

from app.mobile_playback import build_mobile_playback, normalize_emby_session


class MobilePlaybackTest(TestCase):
    def test_jellyfin_sessions_use_headers_and_only_matching_viewer(self):
        from app.mediaserver.client.jellyfin import Jellyfin
        with patch.object(Jellyfin, "get_admin_user", return_value="admin"), \
                patch("app.mediaserver.client.jellyfin.requests.get") as get:
            client = Jellyfin({"host": "https://jellyfin.invalid", "api_key": "test-key"})
            get.return_value.status_code = 200
            get.return_value.json.return_value = [
                {"UserId": "abc-def", "NowPlayingItem": {"Name": "Other"}},
                {"UserId": "aabbccdd-0000-1122-3344-0123456789ab",
                 "NowPlayingItem": {"Id": "bad&key=1", "Name": "My film"}},
            ]
            class Server:
                get_playing_sessions = client.get_playing_sessions

                @staticmethod
                def get_type():
                    return "Jellyfin"

            server = Server()
            result = build_mobile_playback(server, user_id="AABBCCDD0000112233440123456789AB")
            row, = result["result"]
            self.assertEqual((row["title"], row["server"], row["image"]), ("My film", "jellyfin", ""))
            get.assert_called_once_with("https://jellyfin.invalid/Sessions", headers=client.auth_headers("test-key"),
                                        timeout=(2, 3), allow_redirects=False)
            self.assertFalse(build_mobile_playback(server, user_id="abcdef")["result"])
            get.return_value.status_code = 503
            self.assertEqual(client.get_playing_sessions(), [])
            with self.assertRaises(ConnectionError):
                client.get_playing_sessions(strict=True)

    def test_completion_check_reads_the_viewers_copy_and_rejects_invalid_ids(self):
        from app.mediaserver.client.jellyfin import Jellyfin
        from app.mediaserver.client.emby import Emby
        for client_type in (Jellyfin, Emby):
            with self.subTest(server=client_type.__name__), patch(client_type.__module__ + ".RequestUtils") as requests:
                client = object.__new__(client_type)
                client._host, client._apikey, client._user = "https://server/", "token", "admin"
                get = requests.return_value.get_res
                get.return_value.status_code = 200
                movie = {"Type": "Movie", "Id": "movie1"}
                get.return_value.json.return_value = {"Items": [movie]} if client_type is Jellyfin else movie
                self.assertEqual(client.viewer_movie("viewer", "movie1"), movie)
                if client_type is Jellyfin:
                    self.assertEqual(get.call_args.args[0], client._host + "Users/viewer/Items")
                    params = get.call_args.kwargs["params"]
                    self.assertEqual(params["Ids"], "movie1")
                    self.assertTrue(params["EnableUserData"])
                    self.assertIn("ProviderIds", params["Fields"].split(","))
                else:
                    self.assertEqual(get.call_args.args[0], client._host + "emby/Users/viewer/Items/movie1")
                for ids in [("viewer", "../other"), ("invalid/user", "movie1")]:
                    with self.assertRaises(ValueError):
                        client.viewer_movie(*ids)
                self.assertEqual(get.call_count, 1)
                if client_type is Emby:
                    get.return_value.status_code = 503
                    self.assertEqual(client.get_playing_sessions(), [])
                    with self.assertRaises(ConnectionError):
                        client.get_playing_sessions(strict=True)

    def test_emby_session_normalizes_progress_percent_and_title(self):
        session = {
            "Id": "session-1",
            "UserName": "Charm",
            "DeviceName": "Apple TV",
            "Client": "Emby",
            "PlayState": {"PositionTicks": 6000000000, "IsPaused": False},
            "NowPlayingItem": {
                "Id": "item-1",
                "Name": "Movie",
                "RunTimeTicks": 36000000000,
                "MediaType": "Video"
            }
        }

        result = normalize_emby_session(session, image_resolver=lambda item_id: "poster-url")

        self.assertEqual(result["session_id"], "session-1")
        self.assertEqual(result["server"], "emby")
        self.assertEqual(result["title"], "Movie")
        self.assertEqual(result["position_seconds"], 600)
        self.assertEqual(result["duration_seconds"], 3600)
        self.assertEqual(result["progress"], 16.7)
        self.assertEqual(result["state"], "playing")
        self.assertEqual(result["image"], "poster-url")

    def test_emby_session_marks_paused_state(self):
        session = {
            "Id": "session-1",
            "UserName": "Charm",
            "DeviceName": "Apple TV",
            "Client": "Emby",
            "PlayState": {"PositionTicks": 0, "IsPaused": True},
            "NowPlayingItem": {"Id": "item-1", "Name": "Movie", "RunTimeTicks": 0}
        }

        result = normalize_emby_session(session)

        self.assertEqual(result["state"], "paused")
        self.assertEqual(result["progress"], 0)

    def test_build_mobile_playback_returns_empty_result_without_sessions(self):
        response = build_mobile_playback(media_server=FakeMediaServer([]), user_id="viewer")

        self.assertEqual(response["code"], 0)
        self.assertEqual(response["result"], [])

    def test_build_mobile_playback_normalizes_media_server_sessions(self):
        response = build_mobile_playback(media_server=FakeMediaServer([
            {"UserId": "other", "NowPlayingItem": {"Name": "Other"}},
            {"NowPlayingItem": {"Name": "Unknown"}},
            {
                "Id": "session-1",
                "UserId": "viewer",
                "UserName": "Charm",
                "DeviceName": "Apple TV",
                "Client": "Emby",
                "PlayState": {"PositionTicks": 10000000, "IsPaused": False},
                "NowPlayingItem": {"Id": "item-1", "Name": "Movie", "RunTimeTicks": 20000000}
            }
        ]), user_id="viewer")

        self.assertEqual(response["code"], 0)
        self.assertEqual(len(response["result"]), 1)
        self.assertEqual(response["result"][0]["title"], "Movie")
        self.assertEqual(response["result"][0]["progress"], 50)

    def test_apiv1_exposes_mobile_playback_endpoint(self):
        source = (Path(__file__).resolve().parents[1] / "web" / "apiv1.py").read_text(encoding="utf-8")

        self.assertIn("@mobile.route('/playback/now')", source)
        self.assertIn("build_mobile_playback", source)


class FakeMediaServer:
    def __init__(self, sessions):
        self.sessions = sessions

    @staticmethod
    def get_type():
        return "emby"

    def get_playing_sessions(self):
        return self.sessions

    @staticmethod
    def get_image_by_id(item_id, image_type):
        return "image-%s-%s" % (item_id, image_type)
