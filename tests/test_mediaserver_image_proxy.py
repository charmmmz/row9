# -*- coding: utf-8 -*-

from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.framing import CachedFrame
from web.main import App


class FakeConfig:
    def __init__(self, server="emby"):
        self.server = server

    def get_config(self, section):
        if section == "security":
            return {"api_key": "mobile-api-key"}
        if section == "media":
            return {"media_server": self.server}
        if section == self.server:
            return {
                "host": f"https://{self.server}.example",
                "api_key": f"{self.server}-api-key"
            }
        return {}


class MediaServerImageProxyTest(TestCase):
    def setUp(self):
        App.config["TESTING"] = True
        self.client = App.test_client()

    def test_only_authenticated_backdrops_opt_into_framing(self):
        params = "/mediaserver/image?item_id=movie-1&image_type="
        public = "/tmdb/image?url=https://image.tmdb.org/t/p/original/a.jpg"
        headers = {"Authorization": "mobile-api-key"}
        with patch("web.main.Config", return_value=FakeConfig()), \
                patch("web.security.Config", return_value=FakeConfig()), \
                patch("web.main.RequestUtils") as network, \
                patch("web.main.tmdb_cache") as tmdb, \
                patch("app.media.framing.frame_cache") as cache:
            network.return_value.get_res.return_value = Mock(
                status_code=200, content=b"still", headers={"content-type": "image/jpeg"})
            tmdb.return_value.image.return_value = ("image/jpeg", b"still")
            cache.return_value.lookup.return_value = CachedFrame([0.1, 0, 0.8, 0.9], [0.2, 0.1, 0.7, 0.5])
            for url in (params + "Backdrop&framing=1", public + "&framing=1"):
                self.assertEqual(self.client.get(url).get_json()["code"], 403)
            for url in (params + "Primary&framing=1", params + "Backdrop", public):
                response = self.client.get(url, headers=headers)
                self.assertNotIn("X-Row9-Frame", response.headers)
            cache.assert_not_called()
            for url in (params + "Backdrop&framing=1", public + "&framing=1"):
                response = self.client.get(url, headers=headers)
                self.assertEqual(response.data, b"still")
                self.assertEqual(response.headers["X-Row9-Frame"], "[0.1,0,0.8,0.9]")
                self.assertEqual(response.headers["X-Row9-Faces"], "[0.2,0.1,0.7,0.5]")
                self.assertIn("private", response.headers["Cache-Control"])

    def test_portrait_framing_requires_auth_and_uses_only_small_tmdb_photos(self):
        public = "/tmdb/image?url=https://image.tmdb.org/t/p/original/person.jpg"
        headers = {"Authorization": "mobile-api-key"}
        with patch("web.main.Config", return_value=FakeConfig()), \
                patch("web.security.Config", return_value=FakeConfig()), \
                patch("web.main.tmdb_cache") as tmdb, \
                patch("app.media.framing.portrait_cache") as portraits, \
                patch("app.media.framing.frame_cache") as stills:
            tmdb.return_value.image.return_value = ("image/jpeg", b"portrait")
            portraits.return_value.lookup.return_value = [.1, .2, .9, .73237]
            self.assertEqual(self.client.get(public + "&framing=portrait").get_json()["code"], 403)
            invalid = public.replace("image.tmdb.org", "outside.invalid")
            self.assertEqual(self.client.get(invalid + "&framing=portrait", headers=headers).status_code, 400)
            tmdb.assert_not_called()
            self.assertNotIn("X-Row9-Frame", self.client.get(public).headers)
            tmdb.return_value.image.assert_called_once_with("https://image.tmdb.org/t/p/original/person.jpg")
            portraits.assert_not_called()
            response = self.client.get(public + "&framing=portrait", headers=headers)
            tmdb.return_value.image.assert_called_with("https://image.tmdb.org/t/p/w185/person.jpg")
            portraits.return_value.lookup.assert_called_once_with(b"portrait")
            stills.assert_not_called()
            self.assertEqual(response.data, b"portrait")
            self.assertEqual(response.headers["X-Row9-Frame"], "[0.1,0.2,0.9,0.73237]")
            self.assertNotIn("X-Row9-Faces", response.headers)
            self.assertIn("private", response.headers["Cache-Control"])

    def test_mobile_api_key_can_load_media_server_image(self):
        upstream = Mock(
            status_code=200,
            content=b"image-bytes",
            headers={"content-type": "image/jpeg"}
        )

        for server, items_path in (("emby", "emby/Items"), ("jellyfin", "Items")):
            with self.subTest(server=server), \
                    patch("web.main.Config", return_value=FakeConfig(server)), \
                    patch("web.security.Config", return_value=FakeConfig(server)), \
                    patch("web.main.RequestUtils") as request_utils:
                request_utils.return_value.get_res.return_value = upstream

                response = self.client.get(
                    "/mediaserver/image?item_id=movie-1&image_type=Primary",
                    headers={"Authorization": "mobile-api-key"}
                )

                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.data, b"image-bytes")
                self.assertEqual(response.headers.get("content-type"), "image/jpeg")
                expected_params = {"maxWidth": 780, "quality": 88}
                if server == "jellyfin":
                    headers = request_utils.call_args.kwargs.get("headers") or {}
                    authorization = headers.get("Authorization", "")
                    self.assertTrue(authorization.startswith("MediaBrowser "), authorization)
                    self.assertIn('Token="jellyfin-api-key"', authorization)
                else:
                    expected_params["api_key"] = "emby-api-key"
                request_utils.return_value.get_res.assert_called_once_with(
                    url=f"https://{server}.example/{items_path}/movie-1/Images/Primary",
                    params=expected_params
                )

    def test_only_backdrops_can_request_larger_bounded_sizes(self):
        for server in ("jellyfin", "emby"):
            with self.subTest(server=server), \
                    patch("web.main.Config", return_value=FakeConfig(server)), \
                    patch("web.security.Config", return_value=FakeConfig(server)), \
                    patch("web.main.RequestUtils") as network:
                get = network.return_value.get_res
                get.return_value = Mock(status_code=200, content=b"image", headers={})
                for kind, size, expected in [
                    ("Backdrop", None, 1600), ("Backdrop", "w1920", 1920),
                    ("Backdrop", "w2560", 2560), ("Backdrop", "w3840", 3840),
                    ("Backdrop", "w99999", 1600), ("Primary", "w3840", 780),
                ]:
                    query = dict(item_id="movie-1", image_type=kind, tag="abc", size=size)
                    response = self.client.get("/mediaserver/image", query_string=query,
                                               headers={"Authorization": "mobile-api-key"})
                    self.assertEqual(response.status_code, 200)
                    self.assertEqual(get.call_args.kwargs["params"]["maxWidth"], expected)

    def test_anonymous_request_cannot_load_media_server_image(self):
        with patch("web.security.Config", return_value=FakeConfig()), \
                patch("web.main.RequestUtils") as request_utils:
            response = self.client.get(
                "/mediaserver/image?item_id=movie-1&image_type=Primary"
            )

        self.assertEqual(response.get_json()["code"], 403)
        request_utils.assert_not_called()
