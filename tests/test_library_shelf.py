import json
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app.library_specs import index_tracks, source_specs
from app.mediaserver.media_server import MediaServer
from web.backend.film_detail import _versions
from web.backend.library import shelf


class SpecTest(TestCase):
    def test_version_exposes_track_names_and_caption_metadata_without_paths(self):
        streams = [
            {"Type": "Audio", "Title": "Director’s commentary", "IsCommentary": True},
            {"Type": "Audio", "Title": "/private/example.mkv", "IsDefault": True, "Codec": "ac3"},
            {"Type": "Subtitle", "DisplayTitle": "English", "Language": "eng", "Codec": "subrip",
             "IsHearingImpaired": True, "Path": "/private/text.srt"},
            {"Type": "Subtitle", "DisplayTitle": "English", "Codec": "hdmv_pgs_subtitle",
             "IsCommentary": True},
            {"Type": "Subtitle", "Language": "chi", "IsExternal": True,
             "Path": "/private/Film.zh-CN.assrt.srt", "Codec": "SRT"},
        ]
        version = next(_versions({"MediaStreams": streams}, "", "", False))
        first, second = version["audio_tracks"]
        self.assertEqual(first["title"], "Director’s commentary")
        self.assertTrue(first["commentary"])
        self.assertTrue(second["is_default"])
        self.assertNotIn("private", json.dumps(version))
        english, commentary, chinese = version["subtitles"]
        self.assertEqual((english["language"], english["format"], english["sdh"]), ("eng", "SRT", True))
        self.assertTrue(commentary["commentary"])
        self.assertEqual(commentary["format"], "PGS")
        self.assertEqual(chinese["language"], "zh-CN")

    def test_unprobed_files_are_not_reported_as_having_no_subtitles(self):
        info = {"MediaSources": [
            {"MediaStreams": []},
            {"MediaStreams": [{"Type": "Video", "Codec": "hevc"}]},
        ]}
        pending, scanned = _versions(info, "", "", False)
        self.assertIsNone(pending["subtitles"])
        self.assertIsNone(pending["chinese"])
        self.assertEqual(scanned["subtitles"], [])
        self.assertFalse(scanned["chinese"])

    def test_subtitle_language_variants_preserve_unknown_and_chinese(self):
        for language, expected in [("zh_CN", True), ("ZH_Hant", True), ("en-US", False),
                                   ("und-Latn", None), ("mul", None), ("", None)]:
            with self.subTest(language=language):
                streams = [{"Type": "Subtitle", "Language": language}]
                self.assertIs(source_specs({}, streams, "")["chinese"], expected)

    def test_marks_use_the_actual_stream_and_keep_atmos_carrier(self):
        audio = {"Type": "Audio", "Codec": "truehd", "DisplayTitle": "English Dolby Atmos"}
        streams = [{"Type": "Video", "Width": 3840, "VideoRangeType": "DOVIWithHDR10"}, audio,
                   {"Type": "Subtitle", "DisplayTitle": "English", "Language": "eng"}]
        v = source_specs({}, streams, "/HDR10/Film.1080p.mkv")
        self.assertEqual((v["resolution"], v["effect"], v["sound"], v["carrier"]),
                         ("4K", "vision", "atmos", "thd"))
        self.assertFalse(v["chinese"])
        for code, effect in (("HDR10", "hdr"), ("HDR10+", "plus"), ("HDR10Plus", "plus"),
                             ("SDR", "sdr"), ("HDR", ""), ("HLG", "")):
            streams[0]["VideoRangeType"] = code
            self.assertEqual(source_specs({}, streams, "")["effect"], effect)
        self.assertFalse(source_specs({}, None, "Film.IMAX.mkv")["enhanced"])
        self.assertTrue(source_specs({}, None, "Film.IMAX.Enhanced.mkv")["enhanced"])
        self.assertEqual(source_specs({}, None, "https://host/Film.4K.mkv?secret")["resolution"], "")

    def test_no_path_or_stream_data_in_snapshot_and_unknown_subtitles(self):
        rows = {"m": {"type": "Movie"}, "tv": {"type": "Series"}}
        movie = {"Type": "Movie", "Id": "m", "UserData": {"Played": True}, "MediaSources": [
            {"Path": "/private/test.mkv", "Size": 2**30, "MediaStreams": [
                {"Type": "Video", "Height": 1080},
                {"Type": "Audio", "Profile": "DTS-HD MA", "Language": "eng"},
                {"Type": "Subtitle", "Language": "und"}]},
            {"Path": "/private/test.4K.REMUX.mkv", "DirectStreamUrl": "secret"}]}
        ep = {"Type": "Episode", "SeriesId": "tv", "Id": "e", "ParentIndexNumber": 2, "IndexNumber": 5,
              "IndexNumberEnd": 7,
              "MediaStreams": [{"Type": "Audio", "Profile": "DTS:X"},
                               {"Type": "Subtitle", "Language": "zho", "IsExternal": True}]}
        fetch = Mock(side_effect=[{"TotalRecordCount": 2, "Items": [movie]},
                                  {"TotalRecordCount": 2, "Items": [ep]}])
        index_tracks(rows, fetch, Mock())
        self.assertEqual([c.args[0]["StartIndex"] for c in fetch.call_args_list], [0, 1])
        self.assertFalse(fetch.call_args.args[0]["EnableUserData"])
        for raw in ("private", "secret", "Played", "UserData"):
            self.assertNotIn(raw, str(rows))
        first, other = json.loads(rows["m"]["shelf_specs"])
        self.assertEqual((first["resolution"], first["sound"], first["size"]), ("1080p", "ma", "1.0 GB"))
        self.assertIsNone(first["chinese"])
        self.assertIsNone(other["chinese"])
        self.assertEqual((other["resolution"], other["source"]), ("4K", "原盘封装"))
        v = json.loads(rows["tv"]["shelf_specs"])[0]
        self.assertEqual((v["season"], v["episode"], v["sound"], v["chinese"]), (2, 5, "dtsx", True))
        self.assertEqual([s["episode"] for s in json.loads(rows["tv"]["shelf_specs"])], [5, 6, 7])

    def test_repeated_page_aborts_before_overwriting_previous_metadata(self):
        row = {"m": {"type": "Movie", "shelf_specs": "old"}}
        fetch = Mock(return_value={"Items": [{"Id": "m", "Type": "Movie"}], "TotalRecordCount": 2})
        with self.assertRaises(ValueError):
            index_tracks(row, fetch, Mock())
        self.assertEqual(row["m"]["shelf_specs"], "old")

    def test_group_by_type_and_provider_only_and_count_copies_per_episode(self):
        def row(i, mid, choices, kind="Movie"):
            return SimpleNamespace(ID=i, ITEM_TYPE=kind, ITEM_ID=str(i), TITLE="Demo", ORGIN_TITLE=None,
                                   YEAR="2000", TMDBID=mid, PATH="/private/film.4K.mkv",
                                   SHELF_SPECS=json.dumps(choices) if choices else None)
        items = [row(11, "3", [{"resolution": "4K"}]), row(12, "3", [{"resolution": "1080p"}]),
                 row(14, "3", [{"season": 1, "episode": 1}, {"season": 1, "episode": 2},
                               {"season": 2, "episode": 3}, {"season": 2, "episode": 3}], "Series"),
                 row(19, "", None), row(20, "", None)]
        result = shelf(items, "Jellyfin", ["Movie"])
        self.assertTrue(result["needsIndex"])
        self.assertEqual(len(result["items"]), 4)
        movie, show = result["items"][:2]
        self.assertEqual([v["count"] for v in movie["choices"]], [2, 2])
        self.assertEqual(show["seasons"], {1: 2, 2: 1})
        self.assertEqual([v["count"] for v in show["choices"]], [2, 1])
        self.assertNotIn("private", str(result))

    def test_incomplete_track_scan_cannot_replace_last_snapshot(self):
        server = Mock(server_type="Jellyfin")
        server.get_medias_count.return_value = {"MovieCount": 1}
        server.get_libraries.return_value = [{"id": "lib"}]
        server.get_items.return_value = [{"type": "Movie", "id": "m"}]
        server.library_tracks.return_value = {"Items": [], "TotalRecordCount": 1}
        service = object.__new__(type(MediaServer()))
        service._server, service.progress, service.mediadb = server, Mock(), Mock()
        with patch("app.mediaserver.media_server.ExceptionUtils.exception_traceback"):
            self.assertIsNone(service.sync_mediaserver(include_specs=True))
        service.mediadb.sync_snapshot.assert_not_called()
        service.progress.end.assert_called_once_with("mediasync")
        server.library_tracks.return_value = {"Items": [{"Type": "Movie", "Id": "m"}], "TotalRecordCount": 1}
        service.mediadb.sync_snapshot.return_value = {"total_count": 1}
        with patch("app.activity_monitor.library_synced"):
            self.assertEqual(service.sync_mediaserver(include_specs=True), {"total_count": 1})
        self.assertTrue(next(iter(service.mediadb.sync_snapshot.call_args.kwargs["items"]))["shelf_specs"])
