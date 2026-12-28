import json
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock

from app.library_specs import index_tracks, source_specs
from app.version_specs import release_specs
from web.backend.companion import shelf_spec
from web.backend.film_detail import _versions
from web.backend.library import search_shelf, shelf


def audio(codec, **fields):
    return dict(Type="Audio", Codec=codec, **fields)


class StreamSpecsTest(TestCase):
    def test_server_values_win_and_dtsx_keeps_the_actual_carrier(self):
        video = dict(Type="Video", Codec="hevc", DisplayTitle="4K HEVC HDR", Width=3840, Height=1600,
                     VideoRangeType="HDR10", BitDepth=10, RealFrameRate=23.976025, BitRate=13391939)
        track = audio("dts", Profile="DTS-HD MA + DTS:X", AudioSpatialFormat="DTSX",
                      Channels=8, ChannelLayout="7.1", BitRate=4051121, IsDefault=True, Language="eng")
        file = next(_versions({"MediaStreams": [video, track]}, "Film.720p.SDR.AAC.8bit.mkv", "", False))
        self.assertEqual((file["resolution"], file["bit_depth"], file["range"]), ("4K", 10, "HDR10"))
        self.assertEqual((file["frame_rate"], file["video_bitrate"]), (23.976, 13391939))
        self.assertEqual((file["sound"], file["carrier"]), ("dtsx", "ma"))
        self.assertTrue(file["lossless_surround"])
        self.assertEqual(file["default_audio"], file["best_audio"])
        self.assertIn("DTS-HD MA", file["best_audio"])
        self.assertEqual(file["specs"]["res"], "2160p")
        self.assertEqual(file["specs"]["codec"], "HEVC · 10 bit")
        self.assertIn("同默认音轨", file["specs"]["audio"])
        self.assertFalse(file["inferred"])

    def test_stream_index_is_not_the_position_and_rank_does_not_change_default(self):
        streams = [audio("truehd", Index=3, Profile="TrueHD Atmos", Channels=8, IsDefault=True),
                   audio("aac", Index=8, Channels=2, Language="zho", BitRate=192000)]
        spec = source_specs({"DefaultAudioStreamIndex": 8}, streams, "Film.DV.TrueHD.mkv")
        self.assertIn("AAC", spec["default_audio"])
        self.assertIn("TrueHD", spec["best_audio"])
        best, default = spec["audio_tracks"]
        self.assertTrue(default["is_default"] and best["is_best"])
        self.assertFalse(best["is_default"] or default["is_best"])
        self.assertEqual((spec["sound"], spec["carrier"]), ("atmos", "thd"))
        self.assertTrue(spec["lossless_surround"])
        self.assertIn("range", spec["inferred"])

    def test_poster_matches_best_main_track_without_changing_mono_default(self):
        streams = [audio("flac", Index=1, ChannelLayout="mono", IsDefault=True, Language="eng"),
                   audio("flac", Index=2, ChannelLayout="mono", Language="eng"),
                   audio("truehd", Index=3, Profile="Dolby TrueHD + Dolby Atmos", ChannelLayout="7.1"),
                   audio("ac3", Index=4, Channels=6),
                   audio("ac3", Index=5, Title="Commentary by screenwriter", Channels=2),
                   audio("ac3", Index=6, Title="Isolated Score", Channels=6)]
        version = next(_versions({"MediaStreams": streams}, "", "", False))
        self.assertEqual((version["sound"], version["carrier"]), ("atmos", "thd"))
        self.assertEqual([t["index"] for t in version["audio_tracks"] if t["is_default"]], [1])
        self.assertEqual([t["index"] for t in version["audio_tracks"] if t["is_best"]], [3])
        self.assertIn("FLAC · 1.0", version["default_audio"])
        self.assertIn("TrueHD · Dolby Atmos · 7.1", version["best_audio"])
        snapshot = {"film": {"type": "Movie"}}
        item = dict(Type="Movie", Id="film", MediaStreams=streams)
        index_tracks(snapshot, Mock(return_value={"Items": [item], "TotalRecordCount": 1}), Mock())
        cached, = json.loads(snapshot["film"]["shelf_specs"])
        for field in ("sound", "carrier", "default_audio", "best_audio"):
            self.assertEqual(cached[field], version[field])

    def test_extras_never_supply_a_poster_mark_or_qualify_for_surround(self):
        extras = [audio("truehd", Channels=8, Title="Isolated Music", IsDefault=True),
                  audio("dtsma", Channels=6, Title="独立配乐"),
                  audio("ac3", Channels=6, IsCommentary=True)]
        for main in ([], [audio("flac", Channels=1)]):
            spec = source_specs({}, extras + main, "Film.TrueHD.Atmos.mkv")
            self.assertEqual((spec["sound"], spec["carrier"]), ("", ""))
            self.assertEqual([t["codec"] for t in spec["audio_tracks"] if t["is_best"]],
                             ["FLAC"] if main else [])
            self.assertTrue(spec["audio_tracks"][0]["is_default"])
            self.assertFalse(spec["lossless_surround"])

    def test_old_shelf_uses_only_the_selected_versions_best_track(self):
        cached = [
            dict(resolution="4K", effect="hdr", sound="", carrier="", default_audio="英语 · FLAC · 1.0",
                 best_audio="英语 · TrueHD · Dolby Atmos · 7.1 · 无损 · 2.71 Mbps"),
            dict(resolution="1080p", sound="atmos", carrier="ddp", default_audio="DD+ · Dolby Atmos",
                 best_audio="英语 · TrueHD · 7.1"),
            dict(resolution="720p", sound="dd", carrier="dd", default_audio="Dolby Digital",
                 best_audio="FLAC · 5.1"),
        ]
        row = SimpleNamespace(ITEM_ID="film", ID=1, TMDBID="213", ITEM_TYPE="Movie", TITLE="North by Northwest",
                              ORGIN_TITLE="", YEAR="1959", SHELF_SPECS=json.dumps(cached))
        choices = shelf([row], "Jellyfin", ["Movie"])["items"][0]["choices"]
        self.assertEqual([(c["sound"], c["carrier"]) for c in choices],
                         [("atmos", "thd"), ("thd", "thd"), ("", "")])
        self.assertEqual(shelf_spec(row), dict(resolution="4K", effect="HDR10", sound="atmos", carrier="thd"))
        item = search_shelf([row], "Jellyfin", ["Movie"], dict(resolution="1080p"))["items"][0]
        self.assertEqual(item["version_count"], 3)
        self.assertEqual((item["sound"], item["carrier"]), ("thd", "thd"))
        self.assertEqual(item["default_audio"], cached[1]["default_audio"])
        self.assertEqual(json.loads(row.SHELF_SPECS), cached)

    def test_lossless_and_channel_count_must_belong_to_one_main_track(self):
        streams = [audio("flac", Channels=2), audio("eac3", AudioSpatialFormat="DolbyAtmos", Channels=6),
                   audio("truehd", Channels=8, IsCommentary=True)]
        spec = source_specs({}, streams, "")
        self.assertFalse(spec["lossless_surround"])
        self.assertIsNone(spec["default_audio"])
        self.assertEqual((spec["sound"], spec["carrier"]), ("atmos", "ddp"))
        self.assertIn("DD+", spec["best_audio"])
        self.assertFalse(spec["audio_tracks"][1]["lossless"])
        self.assertFalse(spec["audio_tracks"][2]["is_best"])

    def test_multiple_defaults_unknowns_and_ties(self):
        for code in ("pcm_s24le", "flac", "alac", "truehd"):
            with self.subTest(codec=code):
                tracks = [audio(code, Channels=6), audio(code, Channels=6, IsDefault=True)]
                v = source_specs({}, tracks, "")
                self.assertTrue(v["lossless_surround"])
                self.assertTrue(v["audio_tracks"][1]["is_best"])
                tracks[0]["IsDefault"] = True
                self.assertIsNone(source_specs({}, tracks, "")["default_audio"])
        x = source_specs({}, [audio("dts", AudioSpatialFormat="DTSX", Channels=8)], "")
        self.assertIsNone(x["audio_tracks"][0]["lossless"])
        self.assertFalse(x["lossless_surround"])
        self.assertEqual(x["carrier"], "")
        inferred = source_specs({}, None, "film.2160p.HEVC.HDR10.TrueHD.Atmos.7.1.mkv")
        self.assertEqual(inferred["basis"], "filename")
        self.assertEqual(inferred["audio_tracks"], [])
        self.assertFalse(inferred["lossless_surround"])

    def test_embedded_label_fallback_cannot_override_explicit_flags(self):
        spec = source_specs({}, [
            dict(Type="Video", VideoRangeType="DOVIInvalid", VideoRange="SDR", Codec="h264",
                 DisplayTitle="1080p HDR", AverageFrameRate=24),
            audio("eac3", AudioSpatialFormat="None", Title="Old TrueHD", DisplayTitle="DD+ Atmos 5.1"),
            dict(Type="Subtitle", Language="eng", DisplayTitle="中文")], "Film.DV.x265.mkv")
        self.assertEqual((spec["range"], spec["codec"], spec["frame_rate"]), ("SDR", "H264", 24))
        self.assertEqual((spec["sound"], spec["carrier"]), ("ddp", "ddp"))
        self.assertFalse(spec["chinese"])
        self.assertEqual(spec["audio_tracks"][0]["channels"], 6)

    def test_shelf_cache_is_private_and_filter_precedes_pagination(self):
        shows = {"s": {"type": "Series"}}
        items = [dict(Type="Episode", Id=str(n), SeriesId="s", ParentIndexNumber=1, IndexNumber=n,
                      Path="/private/film.mkv", MediaStreams=[
                          dict(Type="Video", DisplayTitle="4K HEVC HDR10"),
                          audio(codec, Channels=6, IsDefault=True, Title="hidden", Path="/private",
                                DisplayTitle="sensitive", DeliveryUrl="https://example.test/link")])
                 for n, codec in enumerate(("aac", "truehd"), 1)]
        index_tracks(shows, Mock(return_value={"Items": items, "TotalRecordCount": 2}), Mock())
        packed = shows["s"]["shelf_specs"]
        for private in ("private", "hidden", "sensitive", "DeliveryUrl", "audio_tracks"):
            self.assertNotIn(private, packed)
        self.assertEqual([v["lossless_surround"] for v in json.loads(packed)], [False, True])
        row = SimpleNamespace(ITEM_ID="s", ID=1, TMDBID="12", ITEM_TYPE="Series", TITLE="Film",
                              ORGIN_TITLE="", YEAR="2004", SHELF_SPECS=packed)
        result = search_shelf([row], "Emby", ["Movie"], dict(resolution="4K", lossless_surround="true"))
        self.assertEqual(result["total"], 1)
        self.assertIn("TrueHD", result["items"][0]["best_audio"])
        item = result["items"][0]
        self.assertEqual(item["version_count"], 1)
        self.assertEqual((item["season"], item["spec_episode"], item["sound"], item["carrier"]),
                         (1, 2, "thd", "thd"))

    def test_release_claims_share_one_comparison_vocabulary(self):
        example = "Title.2160p.BluRay.DV.HDR10.HEVC.10bit.DTS-X.7.1.CHS"
        spec = release_specs({"torrent_name": example, "audio_tags": ["DTS:X"]})
        self.assertEqual(spec, {"basis": "release", "res": "2160p", "hdr": "DV / HDR10",
                                "source": "UHD Blu-ray", "codec": "HEVC · 10 bit",
                                "audio": "DTS:X 7.1", "subs": "标注简中"})
        self.assertEqual(release_specs({"torrent_name": "film.unknown"})["hdr"], "")
        self.assertEqual(release_specs({"torrent_name": "Film.DDP5.1", "audio_tags": ["DD+"]})["audio"], "DD+ 5.1")
        self.assertEqual(release_specs({"torrent_name": "Film.AAC.5.1", "audio_tags": ["AAC", "DTS"]})["audio"],
                         "AAC / DTS")
