# -*- coding: utf-8 -*-

import os
import tempfile
from unittest import TestCase
from unittest.mock import patch

from app.helper.assrt import Assrt, AssrtError
from app.subtitle import Subtitle
from app.utils import commons
from app.utils.types import MediaType


class FakeResponse:
    def __init__(self, status_code=200, payload=None, content=b"", headers=None):
        self.status_code = status_code
        self._payload = payload or {}
        self.content = content
        self.headers = headers or {}

    def json(self):
        return self._payload


class FakeRequest:
    def __init__(self, responses):
        self.responses = list(responses)
        self.gets = []

    def get_res(self, url, params=None, **kwargs):
        self.gets.append({"url": url, "params": params, "kwargs": kwargs})
        return self.responses.pop(0)


class FakeConfig:
    def __init__(self, temp_path, subtitle_config):
        self._temp_path = temp_path
        self._subtitle_config = subtitle_config

    def get_temp_path(self):
        return self._temp_path

    def get_config(self, key=None):
        if key == "subtitle":
            return self._subtitle_config
        if key is None:
            return {"subtitle": self._subtitle_config}
        return None


class FakeAssrt:
    def __init__(self):
        self.search_calls = []
        self.detail_calls = []
        self.downloads = [{"url": "https://file.assrt.test/movie.srt?api=1", "filename": "movie.srt"}]

    def is_configured(self):
        return True

    def search_subtitles(self, item):
        self.search_calls.append(item)
        return [{"id": 602333, "native_name": "Movie"}]

    def get_downloads(self, subtitle_id):
        self.detail_calls.append(subtitle_id)
        return self.downloads


class AssrtClientTest(TestCase):
    def test_manual_search_merges_three_queries_before_detail_and_never_drops_late_hits(self):
        original = "Harry Potter and the Philosopher's Stone"
        file = original + " (2001) - 2160p BluRay"
        item = {"file": "/movies/" + file + ".mkv", "year": 2001, "title": original,
                "name": original, "aliases": [original, "哈利·波特与魔法石"]}
        requests, details = [], []

        def respond(url, params):
            if url.endswith("/detail"):
                details.append(str(params["id"]))
                rows = [{"filename": "title.srt", "url": "https://file0.assrt.net/title.srt", "subtype": 5}]
            else:
                q = params["q"]
                requests.append((q, params.get("is_file")))
                if q == file:
                    rows = [{"id": i, "sub_name": original + " 2001"} for i in range(1, 6)]
                elif q == original + " 2001":
                    rows = [{"fileid": "2", "sub_name": original}, {"id": 6, "sub_name": original}]
                else:
                    rows = [{"id": 7, "sub_name": "哈利·波特1：魔法石国配特效字幕", "lang": {"desc": "简 繁"}},
                            {"id": 8, "sub_name": "哈利·波特与魔法石2025年"},
                            {"id": 9, "sub_name": "哈利波特与密室 2002"},
                            {"id": 10, "sub_name": "哈利·波特2：魔法石 2001"}]
            return FakeResponse(payload={"status": 0, "sub": {"subs": rows}})

        request = FakeRequest([])
        request.get_res = respond
        rows = Assrt("token", request=request, strict=True).search_candidates(item, downloadable_only=True)
        self.assertCountEqual(requests, [(file, 1), (original + " 2001", None), ("哈利波特与魔法石 2001", None)])
        self.assertCountEqual(details, list("1234567"))
        self.assertEqual([r["id"] for r in rows], [7, 1, 2, 3, 4, 5, 6])
        self.assertEqual({r["format"] for r in rows}, {"srt"})

    def test_partial_failure_preserves_file_results_but_all_failures_surface(self):
        api = Assrt("token", strict=True)
        item = {"file": "Example.mkv", "title": "Example", "aliases": ["示例"], "year": 2001}

        def query(q, is_file, item):
            if not is_file:
                raise AssrtError()
            return [{"id": 1}, {"id": 2}]

        def detail(sid):
            if sid == 2:
                raise AssrtError()
            return [{"filename": "Example.srt", "url": "https://file0.assrt.net/1"}]

        with patch.object(api, "_Assrt__search_one", side_effect=query), \
                patch.object(api, "get_subtitle_detail", side_effect=detail):
            rows = api.search_candidates(item, downloadable_only=True)
            self.assertEqual([r["id"] for r in rows], [1])
            self.assertTrue(api.partial)
            with self.assertRaises(AssrtError):
                api.search_subtitles({**item, "file": ""}, merge=True)

    def test_episode_queries_and_title_only_fallback(self):
        request = FakeRequest([FakeResponse(payload={"status": 0}) for _ in range(4)])
        item = {"title": "Example", "name": "示例剧", "episode_code": "S02E01"}
        self.assertEqual(Assrt("token", request=request).search_subtitles(item, merge=True), [])
        self.assertCountEqual([x["params"]["q"] for x in request.gets],
                              ["Example S02E01", "示例剧 S02E01", "Example", "示例剧"])

    def test_search_uses_file_basename_with_file_matching(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [
                        {"id": 602333, "native_name": "Movie", "videoname": "Movie.2024.1080p"}
                    ]
                }
            })
        ])
        assrt = Assrt(token="token-123", request=request)

        result = assrt.search_subtitles({
            "file": "/media/Movies/Movie.2024.1080p",
            "name": "Movie",
            "year": 2024,
        })

        self.assertEqual(result[0]["id"], 602333)
        self.assertEqual(request.gets[0]["url"], "https://api.assrt.net/v1/sub/search")
        self.assertEqual(request.gets[0]["params"]["token"], "token-123")
        self.assertEqual(request.gets[0]["params"]["q"], "Movie.2024.1080p")
        self.assertEqual(request.gets[0]["params"]["is_file"], 1)
        self.assertEqual(request.gets[0]["params"]["no_muxer"], 1)

    def test_search_falls_back_to_title_and_normalizes_fileid(self):
        request = FakeRequest([
            FakeResponse(payload={"status": 0, "sub": {"subs": []}}),
            FakeResponse(payload={"status": 0, "sub": {"subs": []}}),
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [
                        {
                            "fileid": "730913",
                            "m_langn": ["langeng"],
                            "sub_name": "Obsession.2025.eng.srt",
                        },
                        {
                            "fileid": "730890",
                            "m_langn": ["langeng", "langchs", "langcht"],
                            "sub_name": "Obsession.2025.chs.cht.eng.rar",
                        },
                    ]
                }
            }),
        ])
        assrt = Assrt(token="token-123", request=request)

        result = assrt.search_subtitles({
            "file": "/media/Obsession (2026) - 2160p WEB-DL HDR10 DV",
            "name": "Obsession",
            "title": "Obsession",
            "year": 2026,
        })

        self.assertEqual([call["params"]["q"] for call in request.gets], [
            "Obsession (2026) - 2160p WEB-DL HDR10 DV",
            "Obsession 2026",
            "Obsession",
        ])
        self.assertEqual(result[0]["id"], "730890")
        self.assertEqual(result[1]["id"], "730913")

    def test_search_filters_disclosure_day_false_positive_from_the_west_wing(self):
        west_wing_results = [{
            "fileid": "236949",
            "sub_name": "白宫风云/白宫西翼",
            "videoname": "the west wing web 720p",
        }, {
            "fileid": "90798",
            "sub_name": "The West Wing/白宫风云/白宫西厢",
            "videoname": "白宫风云",
        }]
        request = FakeRequest([
            FakeResponse(payload={"status": 0, "sub": {"subs": west_wing_results}}),
            FakeResponse(payload={"status": 0, "sub": {"subs": []}}),
            FakeResponse(payload={"status": 0, "sub": {"subs": west_wing_results}}),
        ])
        assrt = Assrt(token="token-123", request=request)

        result = assrt.search_subtitles({
            "file": "/media/Disclosure Day (2026) - 2160p WEB-DL HDR10 DV",
            "name": "Disclosure Day",
            "title": "Disclosure Day",
            "year": 2026,
        })

        self.assertEqual(result, [])
        self.assertEqual([call["params"]["q"] for call in request.gets], [
            "Disclosure Day (2026) - 2160p WEB-DL HDR10 DV",
            "Disclosure Day 2026",
            "Disclosure Day",
        ])

    def test_search_continues_after_irrelevant_filename_results(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {"subs": [{
                    "fileid": "236949",
                    "sub_name": "白宫风云/白宫西翼",
                    "videoname": "the west wing web 720p",
                }]},
            }),
            FakeResponse(payload={
                "status": 0,
                "sub": {"subs": [{
                    "fileid": "800001",
                    "sub_name": "Disclosure.Day.2026.简英双语.srt",
                    "videoname": "Disclosure.Day.2026.2160p.WEB-DL",
                }]},
            }),
        ])
        assrt = Assrt(token="token-123", request=request)

        result = assrt.search_subtitles({
            "file": "/media/Disclosure Day (2026) - 2160p WEB-DL HDR10 DV",
            "name": "Disclosure Day",
            "title": "Disclosure Day",
            "year": 2026,
        })

        self.assertEqual([item["id"] for item in result], ["800001"])
        self.assertEqual([call["params"]["q"] for call in request.gets], [
            "Disclosure Day (2026) - 2160p WEB-DL HDR10 DV",
            "Disclosure Day 2026",
        ])

    def test_search_accepts_localized_title_and_adjacent_release_year(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {"subs": [{
                    "fileid": "730890",
                    "sub_name": "痴迷.Obsessed.2025.简繁英.rar",
                    "videoname": "痴迷 2025",
                }]},
            }),
        ])
        assrt = Assrt(token="token-123", request=request)

        result = assrt.search_subtitles({
            "file": "/media/痴迷 (2026) - 2160p WEB-DL",
            "name": "痴迷",
            "title": "Obsessed",
            "year": 2026,
        })

        self.assertEqual([item["id"] for item in result], ["730890"])

    def test_search_rejects_same_title_with_clearly_different_year(self):
        old_release = [{
            "fileid": "100001",
            "sub_name": "Disclosure.Day.2016.srt",
            "videoname": "Disclosure Day 2016",
        }]
        request = FakeRequest([
            FakeResponse(payload={"status": 0, "sub": {"subs": old_release}}),
            FakeResponse(payload={"status": 0, "sub": {"subs": old_release}}),
            FakeResponse(payload={"status": 0, "sub": {"subs": old_release}}),
        ])
        assrt = Assrt(token="token-123", request=request)

        result = assrt.search_subtitles({
            "file": "/media/Disclosure Day (2026) - 2160p WEB-DL",
            "name": "Disclosure Day",
            "title": "Disclosure Day",
            "year": 2026,
        })

        self.assertEqual(result, [])

    def test_detail_prefers_supported_filelist_downloads(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [{
                        "id": 602333,
                        "url": "https://file.assrt.test/archive.rar?api=1",
                        "filename": "archive.rar",
                        "filelist": [
                            {"f": "readme.txt", "url": "https://file.assrt.test/readme.txt"},
                            {"f": "movie.zh.ass", "url": "https://file.assrt.test/movie.zh.ass?api=1"},
                        ],
                    }]
                }
            })
        ])
        assrt = Assrt(token="token-123", request=request)

        downloads = assrt.get_downloads(602333)

        self.assertEqual(downloads, [{
            "url": "https://file.assrt.test/movie.zh.ass?api=1",
            "filename": "movie.zh.ass",
        }])
        self.assertEqual(request.gets[0]["url"], "https://api.assrt.net/v1/sub/detail")
        self.assertEqual(request.gets[0]["params"]["id"], 602333)

    def test_detail_prefers_chinese_filelist_downloads(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [{
                        "id": 730890,
                        "url": "https://file.assrt.test/archive.rar?api=1",
                        "filename": "archive.rar",
                        "filelist": [
                            {"f": "Obsession.2025.eng.srt", "url": "https://file.assrt.test/eng.srt"},
                            {"f": "Obsession.2025.简中.srt", "url": "https://file.assrt.test/chs.srt"},
                            {"f": "Obsession.2025.繁中.srt", "url": "https://file.assrt.test/cht.srt"},
                        ],
                    }]
                }
            })
        ])
        assrt = Assrt(token="token-123", request=request)

        downloads = assrt.get_downloads(730890)

        self.assertEqual(downloads[0], {
            "url": "https://file.assrt.test/chs.srt",
            "filename": "Obsession.2025.简中.srt",
        })

    def test_detail_preserves_parent_language_metadata_for_each_download(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [{
                        "id": 693422,
                        "lang": {
                            "desc": "英 简 双语",
                            "langlist": {
                                "langdou": True,
                                "langeng": True,
                                "langchs": True,
                            },
                        },
                        "filelist": [{
                            "f": "Spotlight.2015.ass",
                            "url": "https://file.assrt.test/spotlight.ass",
                        }],
                    }]
                }
            })
        ])
        assrt = Assrt(token="token-123", request=request)

        downloads = assrt.get_downloads(693422)

        self.assertEqual(downloads[0]["language"], {
            "desc": "英 简 双语",
            "flags": ["langchs", "langdou", "langeng"],
        })

    def test_search_candidates_enriches_results_with_detail_metadata(self):
        request = FakeRequest([
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [
                        {
                            "fileid": "730890",
                            "sub_name": "痴迷.Obsession.2025.简繁英.rar",
                            "m_langn": ["langeng", "langchs", "langcht"],
                        },
                        {
                            "fileid": "730913",
                            "sub_name": "痴迷.Obsession.2025.eng.srt",
                            "m_langn": ["langeng"],
                        },
                    ]
                }
            }),
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [{
                        "id": 730890,
                        "filename": "Obsession.2025.rar",
                        "subtype": "srt",
                        "down_count": 42,
                        "view_count": 120,
                        "vote_score": 8,
                        "upload_time": "2026-07-01 12:00:00",
                        "filelist": [
                            {"f": "Obsession.2025.简中.srt"},
                            {"f": "Obsession.2025.繁中.srt"},
                        ],
                    }]
                }
            }),
            FakeResponse(payload={
                "status": 0,
                "sub": {
                    "subs": [{
                        "id": 730913,
                        "filename": "Obsession.2025.eng.srt",
                        "subtype": "srt",
                        "down_count": 5,
                        "view_count": 9,
                        "vote_score": 2,
                    }]
                }
            }),
        ])
        assrt = Assrt(token="token-123", request=request)

        candidates = assrt.search_candidates({
            "file": "/media/Obsession (2026) - 2160p WEB-DL HDR10 DV",
            "name": "Obsession",
            "title": "Obsession",
            "year": 2026,
        })

        self.assertEqual(len(candidates), 2)
        self.assertEqual(candidates[0]["id"], "730890")
        self.assertEqual(candidates[0]["name"], "痴迷.Obsession.2025.简繁英.rar")
        self.assertEqual(candidates[0]["download_count"], 42)
        self.assertEqual(candidates[0]["view_count"], 120)
        self.assertEqual(candidates[0]["vote_score"], 8)
        self.assertEqual(candidates[0]["format"], "srt")
        self.assertEqual(candidates[0]["files"], [
            "Obsession.2025.简中.srt",
            "Obsession.2025.繁中.srt",
        ])
        self.assertEqual(request.gets[1]["params"]["id"], "730890")
        self.assertEqual(request.gets[2]["params"]["id"], "730913")


class SubtitleAssrtIntegrationTest(TestCase):
    def tearDown(self):
        commons.INSTANCES.clear()

    def test_download_subtitle_uses_assrt_and_writes_media_adjacent_subtitle(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            fake_assrt = FakeAssrt()
            fake_download = FakeRequest([
                FakeResponse(
                    status_code=200,
                    content=b"1\n00:00:01,000 --> 00:00:02,000\nhello\n",
                    headers={"content-disposition": 'filename="movie.srt"'},
                )
            ])
            subtitle_config = {
                "server": "assrt",
                "assrt": {
                    "token": "token-123",
                },
            }
            media_base = os.path.join(temp_dir, "Movie.2024")

            with patch("app.subtitle.Config", return_value=FakeConfig(temp_dir, subtitle_config)), \
                    patch("app.subtitle.OpenSubtitles"), \
                    patch("app.subtitle.Assrt", return_value=fake_assrt, create=True), \
                    patch("app.subtitle.RequestUtils", return_value=fake_download):
                commons.INSTANCES.clear()
                success, message = Subtitle().download_subtitle([{
                    "type": MediaType.MOVIE,
                    "file": media_base,
                    "file_ext": ".mkv",
                    "name": "Movie",
                    "title": "Movie",
                    "year": 2024,
                    "season": None,
                    "episode": None,
                    "bluray": False,
                    "imdbid": "tt1234567",
                }])

            self.assertTrue(success, message)
            self.assertEqual(fake_assrt.detail_calls, [602333])
            output_path = os.path.join(temp_dir, "Movie.2024.assrt.srt")
            self.assertTrue(os.path.exists(output_path))
            with open(output_path, "rb") as subtitle_file:
                self.assertIn(b"hello", subtitle_file.read())

    def test_download_subtitle_can_use_selected_assrt_subtitle_id_without_searching(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            fake_assrt = FakeAssrt()
            fake_download = FakeRequest([
                FakeResponse(
                    status_code=200,
                    content=b"1\n00:00:01,000 --> 00:00:02,000\nselected\n",
                    headers={"content-disposition": 'filename="movie.srt"'},
                )
            ])
            subtitle_config = {
                "server": "assrt",
                "assrt": {
                    "token": "token-123",
                },
            }
            media_base = os.path.join(temp_dir, "Movie.2024")

            with patch("app.subtitle.Config", return_value=FakeConfig(temp_dir, subtitle_config)), \
                    patch("app.subtitle.OpenSubtitles"), \
                    patch("app.subtitle.Assrt", return_value=fake_assrt, create=True), \
                    patch("app.subtitle.RequestUtils", return_value=fake_download):
                commons.INSTANCES.clear()
                success, message = Subtitle().download_subtitle([{
                    "type": MediaType.MOVIE,
                    "file": media_base,
                    "file_ext": ".mkv",
                    "name": "Movie",
                    "title": "Movie",
                    "year": 2024,
                    "season": None,
                    "episode": None,
                    "bluray": False,
                    "imdbid": "tt1234567",
                }], assrt_subtitle_id="999001")

            self.assertTrue(success, message)
            self.assertEqual(fake_assrt.search_calls, [])
            self.assertEqual(fake_assrt.detail_calls, ["999001"])
            output_path = os.path.join(temp_dir, "Movie.2024.assrt.srt")
            self.assertTrue(os.path.exists(output_path))
            with open(output_path, "rb") as subtitle_file:
                self.assertIn(b"selected", subtitle_file.read())

    def test_download_selected_assrt_subtitle_keeps_source_and_language_specific_names(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            fake_assrt = FakeAssrt()
            fake_assrt.downloads = [
                {"url": "https://file.assrt.test/chs.srt", "filename": "Obsession.2025.简中.srt"},
                {"url": "https://file.assrt.test/cht.srt", "filename": "Obsession.2025.繁中.srt"},
                {"url": "https://file.assrt.test/eng.srt", "filename": "Obsession.2025.eng.srt"},
            ]
            fake_download = FakeRequest([
                FakeResponse(status_code=200, content=b"simplified"),
                FakeResponse(status_code=200, content=b"traditional"),
                FakeResponse(status_code=200, content=b"english"),
            ])
            subtitle_config = {
                "server": "assrt",
                "assrt": {
                    "token": "token-123",
                },
            }
            media_base = os.path.join(temp_dir, "Obsession.2026")

            with patch("app.subtitle.Config", return_value=FakeConfig(temp_dir, subtitle_config)), \
                    patch("app.subtitle.OpenSubtitles"), \
                    patch("app.subtitle.Assrt", return_value=fake_assrt, create=True), \
                    patch("app.subtitle.RequestUtils", return_value=fake_download):
                commons.INSTANCES.clear()
                success, message = Subtitle().download_subtitle([{
                    "type": MediaType.MOVIE,
                    "file": media_base,
                    "file_ext": ".mkv",
                    "name": "Obsession",
                    "title": "Obsession",
                    "year": 2026,
                    "season": None,
                    "episode": None,
                    "bluray": False,
                    "imdbid": "tt1234567",
                }], assrt_subtitle_id="730890")

            self.assertTrue(success, message)
            self.assertIn("3 个字幕", message)
            expected_files = {
                "Obsession.2026.zh-CN.assrt.srt": b"simplified",
                "Obsession.2026.zh-TW.assrt.srt": b"traditional",
                "Obsession.2026.eng.assrt.srt": b"english",
            }
            self.assertEqual(set(os.listdir(temp_dir)), set(expected_files.keys()))
            for file_name, expected_content in expected_files.items():
                with open(os.path.join(temp_dir, file_name), "rb") as subtitle_file:
                    self.assertEqual(subtitle_file.read(), expected_content)

    def test_download_selected_assrt_subtitle_normalizes_generic_chinese_tag(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            fake_assrt = FakeAssrt()
            fake_assrt.downloads = [
                {"url": "https://file.assrt.test/movie.zh.ass", "filename": "movie.zh.ass"},
            ]
            fake_download = FakeRequest([
                FakeResponse(status_code=200, content=b"ass subtitle"),
            ])
            subtitle_config = {
                "server": "assrt",
                "assrt": {
                    "token": "token-123",
                },
            }
            media_base = os.path.join(temp_dir, "Movie.2024")

            with patch("app.subtitle.Config", return_value=FakeConfig(temp_dir, subtitle_config)), \
                    patch("app.subtitle.OpenSubtitles"), \
                    patch("app.subtitle.Assrt", return_value=fake_assrt, create=True), \
                    patch("app.subtitle.RequestUtils", return_value=fake_download):
                commons.INSTANCES.clear()
                success, message = Subtitle().download_subtitle([{
                    "type": MediaType.MOVIE,
                    "file": media_base,
                    "file_ext": ".mkv",
                    "name": "Movie",
                    "title": "Movie",
                    "year": 2024,
                    "season": None,
                    "episode": None,
                    "bluray": False,
                    "imdbid": "tt1234567",
                }], assrt_subtitle_id="730891")

            self.assertTrue(success, message)
            self.assertTrue(os.path.exists(os.path.join(temp_dir, "Movie.2024.zh-CN.assrt.ass")))

    def test_download_assrt_uses_api_language_and_file_specific_region_names(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            fake_assrt = FakeAssrt()
            simplified_bilingual = {
                "desc": "英 简 双语",
                "flags": ["langchs", "langdou", "langeng"],
            }
            simplified = {
                "desc": "简",
                "flags": ["langchs"],
            }
            fake_assrt.downloads = [
                {
                    "url": "https://file.assrt.test/spotlight.ass",
                    "filename": "聚焦.Spotlight.2015.ass",
                    "language": simplified_bilingual,
                },
                {
                    "url": "https://file.assrt.test/tw.srt",
                    "filename": "台.srt",
                    "language": simplified,
                },
                {
                    "url": "https://file.assrt.test/hk.srt",
                    "filename": "港.srt",
                    "language": simplified,
                },
            ]
            fake_download = FakeRequest([
                FakeResponse(status_code=200, content=b"bilingual"),
                FakeResponse(status_code=200, content=b"taiwan"),
                FakeResponse(status_code=200, content=b"hong-kong"),
            ])
            subtitle_config = {
                "server": "assrt",
                "assrt": {
                    "token": "token-123",
                },
            }
            media_base = os.path.join(temp_dir, "Spotlight.2015")

            with patch("app.subtitle.Config", return_value=FakeConfig(temp_dir, subtitle_config)), \
                    patch("app.subtitle.OpenSubtitles"), \
                    patch("app.subtitle.Assrt", return_value=fake_assrt, create=True), \
                    patch("app.subtitle.RequestUtils", return_value=fake_download):
                commons.INSTANCES.clear()
                success, message = Subtitle().download_subtitle([{
                    "type": MediaType.MOVIE,
                    "file": media_base,
                    "file_ext": ".mkv",
                    "name": "Spotlight",
                    "title": "Spotlight",
                    "year": 2015,
                    "season": None,
                    "episode": None,
                    "bluray": False,
                    "imdbid": "tt1895587",
                }])

            self.assertTrue(success, message)
            self.assertEqual(set(os.listdir(temp_dir)), {
                "Spotlight.2015.zh-CN.assrt.ass",
                "Spotlight.2015.zh-TW.assrt.srt",
                "Spotlight.2015.zh-TW.assrt.1.srt",
            })
