import io
import stat
import struct
import zipfile
import zlib
from unittest import TestCase
from unittest.mock import call, patch

import requests

from app.helper.assrt import Assrt
from app.subtitle_archive import MAX_BYTES, MAX_ENTRIES, SubtitleArchive
from app.subtitle_candidates import AssrtDownload, CandidateSource
from app.subtitle_files import SubtitleError


SRT = b"1\n00:00:01,000 --> 00:00:02,000\nTest\n"
ASS = b"[Events]\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Test\n"
DIRECT = "https://file1.assrt.net/member"
PARENT = "https://file1.assrt.net/pack"
MEMBER = "Test.S01E02.chs.ass"


def zip_pack(rows):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name, content in rows:
            archive.writestr(name, content)
    return data.getvalue()


def rar(rows):
    # Minimal RAR 4 store records. Payloads are synthetic test subtitles.
    def block(kind, flags, body):
        header = struct.pack("<BHH", kind, flags, len(body) + 7) + body
        return struct.pack("<H", zlib.crc32(header) & 65535) + header

    data = b"Rar!\x1a\x07\x00" + block(0x73, 0, bytes(6))
    for name, content in rows:
        path = name.encode()
        header = struct.pack("<IIBIIBBHI", len(content), len(content), 3, zlib.crc32(content),
                             0, 20, 0x30, len(path), 0o100644)
        data += block(0x74, 0x8000, header + path) + content
    return data + block(0x7b, 0x4000, b"")


class AssrtArchiveTest(TestCase):
    def setUp(self):
        self.source = CandidateSource()
        self.source.base_url = None
        self.source.api = Assrt("test")
        self.detail = {"filename": "Test.zip", "url": PARENT, "filelist": [{"f": MEMBER, "url": DIRECT}]}
        details = patch.object(self.source.api, "get_subtitle_detail", return_value=[self.detail])
        details.start()
        self.addCleanup(details.stop)
        fetch = patch("app.subtitle_candidates._fetch")
        self.fetch = fetch.start()
        self.addCleanup(fetch.stop)

    def options(self, key=None):
        return list(self.source.options("123", "S01E02", "Test S01", key))

    def test_previews_without_downloading_and_skips_parent_on_success(self):
        option, = self.options()
        self.assertEqual(option[1:], (MEMBER, ".zh-CN", ".ass"))
        self.fetch.assert_not_called()
        self.fetch.return_value = ASS
        self.assertEqual(self.options(option[0]), [ASS])
        self.fetch.assert_called_once_with(DIRECT, None)

    def test_fallback_only_matches_selected_file_when_zip_is_actually_rar(self):
        option, = self.options()
        self.fetch.side_effect = [SubtitleError("missing", 502), rar([
            ("Test.S01E01.chs.ass", ASS + b"wrong episode"),
            ("test/Test.S01E02.cht.ass", ASS + b"wrong language"),
            ("folder/" + MEMBER, ASS),
        ])]
        self.assertEqual(self.options(option[0]), [ASS])
        self.assertEqual(self.fetch.call_args_list, [call(DIRECT, None), call(PARENT, None)])

    def test_timeout_or_invalid_response_uses_fresh_parent_url(self):
        key = self.options()[0][0]
        self.detail["url"] = PARENT + "?fresh"
        for failure in (requests.Timeout(), b"<html>error</html>", b""):
            with self.subTest(failure=failure):
                self.fetch.side_effect = [failure, zip_pack([("sub/" + MEMBER, ASS)])]
                self.assertEqual(self.options(key), [ASS])
                self.fetch.assert_called_with(PARENT + "?fresh", None)

    def test_never_substitutes_a_different_or_ambiguous_member(self):
        option, = self.options()
        for rows in ([("other.ass", ASS)], [("a/" + MEMBER, ASS), ("b/" + MEMBER, ASS)],
                     [("a/../" + MEMBER, ASS)], [(MEMBER, SRT)]):
            with self.subTest(names=[n for n, _ in rows]):
                self.fetch.side_effect = [SubtitleError("gone", 502), zip_pack(rows)]
                with self.assertRaises(SubtitleError):
                    self.options(option[0])

    def test_standalone_rar_filters_episodes_and_rejects_changed_contents(self):
        self.detail.pop("filelist")
        self.detail["filename"] = "season.RAR"
        self.fetch.return_value = rar([("Test.S01E01.chs.ass", ASS), (MEMBER, ASS)])
        option, = self.options()
        self.assertEqual(option[1], MEMBER)
        self.assertEqual(self.options(option[0]), [ASS])
        self.fetch.return_value = rar([(MEMBER, ASS + b"changed")])
        self.assertEqual(self.options(option[0]), [])

    def test_search_includes_rar_even_without_member_links(self):
        self.detail.pop("filelist")
        self.detail["filename"] = "Test.rar"
        with patch.object(self.source.api, "search_subtitles", return_value=[{"id": 123}]):
            rows = self.source.api.search_candidates({"name": "Test"}, downloadable_only=True)
        self.assertEqual([r["id"] for r in rows], [123])
        self.fetch.assert_not_called()

    def test_fallback_uses_only_its_own_parent_and_never_retries_the_same_url(self):
        api = self.source.api
        other = {"url": "https://file0.assrt.net/other", "filelist": [{"f": "other.srt", "url": DIRECT}]}
        with patch.object(api, "get_subtitle_detail", return_value=[other, self.detail]):
            items = api.get_downloads("123")
        self.assertEqual({d["filename"]: d["archive_url"] for d in items},
                         {"other.srt": other["url"], MEMBER: PARENT})
        self.detail["url"] = DIRECT
        self.fetch.side_effect = SubtitleError("missing", 502)
        with self.assertRaisesRegex(SubtitleError, "missing"):
            self.options(self.options()[0][0])
        self.fetch.assert_called_once_with(DIRECT, None)

    def test_direct_url_returning_the_whole_pack_cannot_save_archive_bytes(self):
        self.fetch.return_value = rar([(MEMBER, ASS)])
        self.assertEqual(self.options(self.options()[0][0]), [ASS])
        self.fetch.assert_called_once_with(DIRECT, None)

    def test_oversized_member_is_not_selected(self):
        with patch("app.subtitle_archive.MAX_BYTES", 1024):
            data = zip_pack([(MEMBER, ASS + b"x" * 2048)])
            with self.assertRaises(SubtitleError):
                SubtitleArchive(data).matching(MEMBER)

    def test_no_archive_is_opened_when_selection_is_stale(self):
        key = self.options()[0][0]
        self.detail["filelist"][0]["f"] = "other.S01E02.chs.ass"
        self.assertEqual(self.options(key), [])
        self.fetch.assert_not_called()

    def test_archive_identification_and_integrity(self):
        for blob in (b"<html>", b"PK\x03\x04broken", b"Rar!\x1a\x07\x00broken", b"X" * (MAX_BYTES + 1)):
            with self.subTest(signature=blob[:8]), self.assertRaises(SubtitleError):
                SubtitleArchive(blob).matching(MEMBER)
        broken = rar([(MEMBER, ASS)]).replace(b",,Test", b",,Fail")
        with self.assertRaises(SubtitleError):
            SubtitleArchive(broken).matching(MEMBER)

    def test_no_traversal_links_or_excessive_entries(self):
        link = zipfile.ZipInfo("link.ass")
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        data = zip_pack([(link, ASS), ("../escape.ass", ASS), ("/tmp/absolute.ass", ASS),
                         ("C:\\bad.ass", ASS), ("pack.rar", b"nested"), ("sub/Test.srt", SRT)])
        self.assertEqual(list(SubtitleArchive(data).members), ["sub/Test.srt"])
        for pack in (rar, zip_pack):
            with self.subTest(pack=pack.__name__), self.assertRaises(SubtitleError):
                SubtitleArchive(pack([(str(i) + ".txt", b"x") for i in range(MAX_ENTRIES + 1)]))

    def test_only_matching_zip_path_is_used_when_member_includes_a_directory(self):
        d = {"url": DIRECT, "filename": "zh/" + MEMBER, "archive_url": PARENT}
        self.fetch.side_effect = [SubtitleError("missing"), zip_pack([
            ("other/" + MEMBER, ASS + b"other"), ("zh/" + MEMBER, ASS)])]
        self.assertEqual(AssrtDownload(d, None).read(d["filename"]), ASS)
