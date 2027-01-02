"""Douban remains the search identity even when its details use other providers."""
from unittest import TestCase
from unittest.mock import patch

from app.media import DouBan
from app.media.douban import douban_poster
from app.media.tmdbv3api.as_obj import AsObj
from app.utils.types import MediaType
from web.backend.film_detail import catalog
from web.backend.film_search import search_films


class DoubanSearchTest(TestCase):
    thumbnail = "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2313912703.jpg?sa_ct=1&sa_cv=x+y%2Fz"
    large = "https://img3.doubanio.com/view/photo/l/public/p2313912703.webp"

    def setUp(self):
        self.source = {
            "id": "26184352", "type": "movie", "year": "2015", "title": "生为蓝调",
            "original_title": "Born to Be Blue", "intro": "豆瓣简介", "rating": {"value": 7.6},
            "actors": [{"name": "伊桑·霍克"}], "cover_url": self.thumbnail,
            "cover": {"image": {"large": {"url": self.large}}},
        }
        self.candidate = dict(id=327528, original_title="Born to Be Blue", release_date="2015-09-13")
        self.tmdb = dict(self.candidate, title="Born to Be Blue", imdb_id="tt2133196", original_language="en",
                         vote_average=6.548, runtime=97, backdrop_path="/blue.jpg", overview="TMDB description",
                         credits={"cast": [{"id": 569, "name": "Ethan Hawke", "character": "Chet Baker",
                                            "profile_path": "/ethan.jpg"}]})
        self.mock("web.backend.film_detail.DouBan").return_value.get_douban_detail.return_value = self.source
        self.media = self.mock("web.backend.film_detail.Media").return_value
        self.media.tmdb.language = "en-US"
        self.media.search.movies.return_value = [AsObj(**self.candidate)]
        self.media.get_tmdb_info.return_value = AsObj(**self.tmdb)
        self.reverse = self.mock("web.backend.film_detail.douban_ratings").return_value.get
        self.reverse.return_value = "26184352", 7.4

    def mock(self, name):
        mock = patch(name)
        self.addCleanup(mock.stop)
        return mock.start()

    def test_signed_search_thumbnail_and_missing_artwork_need_no_detail_calls(self):
        rows = [dict(type_name=MediaType.MOVIE.value, target=self.source),
                dict(type_name=MediaType.MOVIE.value, target={"id": "12", "title": "Other", "year": "2015"})]
        with patch.object(DouBan().doubanapi, "search", return_value={"items": rows}):
            films, _ = search_films("born to be blue", "douban", 1)
        self.assertEqual(films[0]["image"], self.thumbnail)
        self.assertEqual(films[0]["key"], "MOV:DB:26184352")
        self.assertEqual(films[0]["rating"]["display"], "7.6")
        self.assertEqual(films[1]["image"], "")
        self.media.search.movies.assert_not_called()
        self.reverse.assert_not_called()
        self.assertEqual(douban_poster(dict(cover="bad", pic=[], cover_url="https://other.invalid/")), "")

    def test_confirmed_detail_keeps_source_rating_and_adds_artwork_and_credits(self):
        row = catalog("MOV", "DB:26184352", portraits=True)
        self.media.search.movies.assert_called_once_with({"query": "Born to Be Blue", "year": "2015"})
        self.reverse.assert_called_once_with("tt2133196", "movie")
        self.assertEqual((row["title"], row["vote"], row["overview"]), ("生为蓝调", 7.6, "豆瓣简介"))
        self.assertNotIn("tmdbid", row)
        self.assertEqual(row["tmdb_rating"]["display"], "6.5")
        self.assertEqual(row["tmdb_rating"]["url"], "https://www.themoviedb.org/movie/327528")
        self.assertEqual(row["image"], self.large)
        self.assertTrue(row["backdrop"].endswith("/w1280/blue.jpg"))
        self.assertIn("id=327528", row["logo"])
        self.assertEqual(row["people"][0]["character"], "Chet Baker")
        self.assertTrue(row["people"][0]["image"].endswith("/w185/ethan.jpg"))
        self.assertEqual(row["cast"], ["Ethan Hawke"])
        self.assertNotIn("image", catalog("MOV", "DB:26184352")["people"][0])

    def test_wrong_subject_missing_identity_or_unavailable_service_retains_douban(self):
        for result in (("777", 7), (None, None), TimeoutError()):
            with self.subTest(result=result):
                self.reverse.side_effect = [result]
                row = catalog("MOV", "DB:26184352", portraits=True)
                self.assertEqual((row["image"], row["cast"], row["vote"]), (self.large, ["伊桑·霍克"], 7.6))
                self.assertTrue({"imdb_id", "tmdb_rating", "people", "backdrop", "logo"}.isdisjoint(row))
        self.media.search.movies.side_effect = ConnectionError()
        self.assertEqual(catalog("MOV", "DB:26184352")["image"], self.large)
        self.assertEqual(catalog("MOV", "DB:26184352", logo_only=True), {"logo": None})

    def test_ambiguous_titles_and_wrong_year_do_not_fetch_arbitrary_candidates(self):
        for rows in ([self.candidate, dict(self.candidate, id=991)],
                     [dict(self.candidate, release_date="2016-01-01")],
                     [dict(self.candidate, original_title="Other")]):
            self.media.search.movies.return_value = rows
            self.assertNotIn("tmdb_rating", catalog("MOV", "DB:26184352"))
        self.media.get_tmdb_info.assert_not_called()

    def test_explicit_imdb_requires_consistent_kind_and_id(self):
        self.source["imdb_id"] = "tt2133196"
        self.media.find.find_by_imdbid.return_value = {"tv_results": [self.candidate]}
        self.assertNotIn("backdrop", catalog("MOV", "DB:26184352"))
        self.media.find.find_by_imdbid.return_value = {"movie_results": [self.candidate]}
        self.assertIn("backdrop", catalog("MOV", "DB:26184352"))
        self.media.get_tmdb_info.return_value = dict(self.tmdb, imdb_id="tt0000001")
        self.assertNotIn("backdrop", catalog("MOV", "DB:26184352"))
        self.media.search.movies.assert_not_called()
        self.reverse.assert_not_called()

    def test_tv_matching_stays_in_tv_namespace(self):
        self.source.update(type="tv", original_title="Blue Series")
        tv = dict(id=202, original_name="Blue Series", first_air_date="2015-01-01")
        self.media.search.tv_shows.return_value = [tv]
        self.media.get_tmdb_info.return_value = dict(tv, external_ids={"imdb_id": "tt1234567"}, vote_average=8)
        row = catalog("TV", "DB:26184352")
        self.media.search.tv_shows.assert_called_once_with({"query": "Blue Series", "first_air_date_year": "2015"})
        self.reverse.assert_called_once_with("tt1234567", "tv")
        self.assertEqual(row["tmdb_rating"]["url"], "https://www.themoviedb.org/tv/202")
        self.media.search.movies.assert_not_called()
