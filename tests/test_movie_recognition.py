"""Run the actual file lookup and destination logic with offline TMDB responses."""
import inspect
import pickle
import time
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import Mock, patch

from app.filetransfer import FileTransfer
from app.helper.meta_helper import CACHE_EXPIRE_TIMESTAMP_STR, MetaHelper
from app.media import Media
from app.media.meta import MetaInfo
from app.movie_cut import movie_cut
from app.utils.types import MediaType
from tests.cases.movie_filenames import MOVIE_FILES


class MovieRecognitionTest(TestCase):
    def setUp(self):
        words = patch("app.media.meta.metainfo.WordsHelper")
        words.start().return_value.process.side_effect = lambda text: (text, [], {})
        self.addCleanup(words.stop)
        self.media = object.__new__(Media)
        self.media.tmdb = Mock()
        self.media.meta = Mock()
        self.media.meta.get_meta_data_by_key.return_value = {}
        self.media.search = Mock()
        self.media.search.movies.side_effect = self.movies
        self.media.search.tv_shows.return_value = []
        self.media.get_tmdb_info = Mock(side_effect=self.details)
        self.entries = {
            # Year, title, original title, alternate titles
            31743: (1987, "Hachiko", "ハチ公物語", ["Hachiko Monogatari"]),
            30238: (2005, "Earthlings", "Earthlings", []),
            556984: (2020, "The Trial of the Chicago 7", "The Trial of the Chicago 7", []),
            76170: (2013, "The Wolverine", "The Wolverine", []),
            2080: (2009, "X-Men Origins: Wolverine", "X-Men Origins: Wolverine", []),
            152742: (2013, "The Best Offer", "La migliore offerta", []),
            1146302: (2023, "Sly", "Sly", []),
            1891: (1980, "The Empire Strikes Back", "The Empire Strikes Back",
                   ["Star Wars: Episode V - The Empire Strikes Back"]),
            11: (1977, "Star Wars", "Star Wars", ["Star Wars: Episode IV - A New Hope"]),
            101: (1994, "Léon: The Professional", "Léon", []),
        }

    def details(self, mtype, tmdbid, **kwargs):
        self.assertEqual(mtype, MediaType.MOVIE)
        year, title, original, aliases = self.entries[int(tmdbid)]
        return dict(id=int(tmdbid), title=title, original_title=original, media_type=mtype,
                    release_date=f"{year}-01-01", alternative_titles={"titles": [{"title": n} for n in aliases]})

    def movies(self, query):
        return [self.details(MediaType.MOVIE, mid) for mid, row in self.entries.items()
                if not query.get("year") or str(row[0]) == str(query["year"])]

    def test_expired_rush_entry_is_a_miss_on_the_first_lookup(self):
        self.entries[96721] = (2013, "Rush", "Rush", [])
        cache = self.media.meta = object.__new__(inspect.getclosurevars(MetaHelper).nonlocals["cls"])
        cache._tmdb_cache_expire = True
        key = "[电影]Rush-2013-None"
        with TemporaryDirectory() as tmp:
            source = Path(tmp) / "Rush 2013 2160p UHD Blu-ray Remux HEVC DV TrueHD 7.1 Atmos-HDT.mkv"
            source.touch()
            for file in (True, False):
                cache._meta_data = {key: {"id": 96721, "type": MediaType.MOVIE, CACHE_EXPIRE_TIMESTAMP_STR: 1}}
                self.media.search.movies.reset_mock()
                def lookup():
                    if file:
                        return self.media.get_media_info_on_files([str(source)])[str(source)]
                    return self.media.get_media_info(source.name)

                self.assertEqual(lookup().tmdb_id, 96721)
                self.assertEqual(lookup().tmdb_id, 96721)
                self.media.search.movies.assert_called_once_with({"query": "Rush", "year": "2013"})

    def test_cache_save_prunes_expired_records_and_preserves_current_values(self):
        cache = object.__new__(inspect.getclosurevars(MetaHelper).nonlocals["cls"])
        cache._tmdb_cache_expire = True
        cache._meta_data = {str(i): {"id": i, CACHE_EXPIRE_TIMESTAMP_STR: 1} for i in range(80)}
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "tmdb.dat"
            cache._meta_path = str(path)
            cache.update_meta_data({"missing": {"id": 0}, "film": {"id": 42}})
            cache.save_meta_data()
            self.assertEqual(list(pickle.loads(path.read_bytes())), ["film"])
            self.assertEqual(cache.get_meta_data_by_key("missing")["id"], 0)
            self.assertNotIn("12", cache._meta_data)
            cache.modify_meta_data("film", "Renamed")
            cache.save_meta_data()
            original = path.read_bytes()
            self.assertEqual(pickle.loads(original)["film"]["title"], "Renamed")
            with patch("app.helper.meta_helper.pickle.dump", side_effect=OSError):
                with self.assertRaises(OSError):
                    cache.save_meta_data(force=True)
            self.assertEqual(path.read_bytes(), original)
            cache._tmdb_cache_expire = False
            cache._meta_data["old"] = {"id": 3, CACHE_EXPIRE_TIMESTAMP_STR: 1}
            self.assertEqual(cache.get_meta_data_by_key("old")["id"], 3)
            self.assertGreater(cache._meta_data["old"][CACHE_EXPIRE_TIMESTAMP_STR], time.time())

    def test_actual_files_from_review_resolve_to_the_correct_movies(self):
        with TemporaryDirectory() as tmp:
            for case in MOVIE_FILES:
                with self.subTest(filename=case.filename):
                    path = Path(tmp) / "movie" / case.folder / case.filename
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.touch()
                    self.media.search.movies.reset_mock()
                    movie = self.media.get_media_info_on_files([str(path)])[str(path)]
                    self.assertEqual(movie.tmdb_id, case.tmdb_id)
                    self.assertEqual(movie.type, MediaType.MOVIE)
                    self.assertEqual(movie.part, case.part)
                    query = self.media.search.movies.call_args_list[0].args[0]
                    self.assertEqual(query["query"], case.name)
                    if case.folder:
                        self.assertEqual(query["year"], str(self.entries[case.tmdb_id][0]))

    def test_bilingual_title_tries_translation_before_relaxing_the_year(self):
        case = next(c for c in MOVIE_FILES if c.tmdb_id == 152742)
        self.media.search.movies.side_effect = lambda q: self.movies(q) if q["query"] == "The Best Offer" else []
        result = self.media.get_media_info(case.filename)
        self.assertEqual(result.tmdb_id, case.tmdb_id)
        self.assertEqual([c.args[0] for c in self.media.search.movies.call_args_list],
                         [{"query": "La Migliore Offerta", "year": "2013"},
                          {"query": "The Best Offer", "year": "2013"}])

    def test_yearless_alias_preserves_the_movie_type_in_mixed_search(self):
        case = next(c for c in MOVIE_FILES if c.tmdb_id == 31743)
        self.media.search.multi.return_value = [
            {"id": case.tmdb_id, "title": "Hachiko", "original_title": "ハチ公物語", "media_type": "movie"}
        ]
        result = self.media.get_media_info(case.filename)
        self.assertEqual((result.type, result.tmdb_id), (MediaType.MOVIE, case.tmdb_id))

    def test_accent_fallback_requires_year_and_one_match_and_prefers_exact_title(self):
        search = self.media._Media__search_movie_by_name
        self.assertFalse(search("Leon The Professional", None))
        self.assertFalse(self.media._Media__search_tmdb("Leon The Professional", MediaType.MOVIE, "1993"))
        self.entries[201] = (1994, "León: The Professional", "Other", [])
        self.assertFalse(search("Leon The Professional", "1994"))
        self.entries[202] = (1994, "Leon: The Professional", "Other", [])
        self.assertEqual(search("Leon The Professional", "1994")["id"], 202)

    def test_movie_cut_uses_explicit_markers_not_titles_paths_or_technical_specs(self):
        for marker, expected in (("Final.Cut", "Final Cut"), ("DIRECTORS_CUT", "Director's Cut"),
                                 ("Director’s Cut", "Director's Cut"), ("extended-edition", "Extended Edition"),
                                 ("Redux", "Redux"), ("Theatrical.Cut", "Theatrical Cut"),
                                 ("UNRATED", "Unrated"), ("导演剪辑版", "Director's Cut")):
            with self.subTest(marker=marker):
                cut = movie_cut(f"Film.2000.[{marker}].1080p.mkv")
                self.assertEqual((cut["name"], cut["matched"]), (expected, marker))
        for name in ("The.Final.Cut.2004.mkv", "Uncut.Gems.2019.mkv", "My.Final.Cut.2000.mkv",
                     "/Film.Final.Cut/Film.2000.DC.4K.REMUX.DV.mkv", "Film.Reduxed.mkv",
                     "Film.2000.Final.Cut.Redux.mkv", "Film.2000.Extended.Unrelated.mkv", ""):
            self.assertIsNone(movie_cut(name, "My Final Cut"), name)
        self.assertIsNone(movie_cut("[group].The.Final.Cut.2004.mkv", "The Final Cut"))
        self.assertEqual(movie_cut("The.Final.Cut.2004.Director.s.Cut.mkv", "The Final Cut")["name"],
                         "Director's Cut")

    @patch("app.filetransfer.Media")
    def test_cut_in_destination_is_optional_and_independent_of_edition(self, handler):
        transfer = object.__new__(FileTransfer)
        transfer.media = Mock()
        transfer.media.get_episode_title.return_value = ""
        handler.return_value.get_tmdb_en_title.return_value = "Earthlings"
        transfer._movie_dir_rmt_format = "{original_title} ({year})"
        for token in ("Final.Cut.", ""):
            with patch("app.media.meta.metainfo.WordsHelper") as words:
                words.return_value.process.side_effect = lambda text: (text.replace("Final.Cut.", ""), [], {})
                movie = MetaInfo(f"Earthlings.2005.{token}2160p.BluRay.mkv", mtype=MediaType.MOVIE)
            movie.set_tmdb_info(self.details(MediaType.MOVIE, 30238))
            transfer._movie_file_rmt_format = "{original_title}-{part} ({year}) - {cut} - {videoFormat} {edition}"
            folder, name = transfer.get_moive_dest_path(movie)
            self.assertEqual(folder, "Earthlings (2005)")
            self.assertEqual(name, folder + (" - Final Cut" if token else "") + " - 2160p BluRay")
            transfer._movie_file_rmt_format = "{title} - {edition}"
            self.assertEqual(transfer.get_moive_dest_path(movie)[1], "Earthlings - BluRay")

    def test_split_files_never_share_a_destination_even_without_a_part_placeholder(self):
        transfer = object.__new__(FileTransfer)
        transfer.media = Mock()
        transfer.media.get_episode_title.return_value = ""
        transfer._movie_dir_rmt_format = "{original_title} ({year})"
        for template in ("{original_title} ({year})", "{original_title}-{part} ({year}) - {videoFormat}",
                         "{original_title}_{part}", "{original_name}"):
            transfer._movie_file_rmt_format = template
            with self.subTest(template=template), patch("app.filetransfer.Media") as handler:
                handler.return_value.get_tmdb_en_title.return_value = "Earthlings"
                for case in (c for c in MOVIE_FILES if c.tmdb_id == 30238):
                    movie = MetaInfo(case.filename, mtype=MediaType.MOVIE)
                    movie.set_tmdb_info(self.details(MediaType.MOVIE, case.tmdb_id))
                    folder, name = transfer.get_moive_dest_path(movie)
                    self.assertEqual(folder, "Earthlings (2005)")
                    self.assertEqual(name.lower().count(case.part), 1)
