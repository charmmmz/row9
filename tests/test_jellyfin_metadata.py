from unittest import TestCase
from unittest.mock import patch

from app.media import jellyfin_metadata as metadata


class JellyfinMetadataTest(TestCase):
    def setUp(self):
        metadata._metadata.clear()
        self.addCleanup(metadata._metadata.clear)

    def test_etag_reuse_and_invalidation_with_no_time_expiry(self):
        item = {"Id": "m", "Etag": "v1", "Overview": "One"}

        def read(scope="server"):
            return metadata.film_metadata(item, "m", "MOV", "1", scope)

        with patch.object(metadata, "_project", wraps=metadata._project) as project:
            self.assertEqual(read(), read())
            self.assertEqual(project.call_count, 1)
            item["Overview"] = "Two"
            self.assertEqual(read("another")["overview"], "Two")
            item["Etag"] = "v2"
            self.assertEqual(read()["overview"], "Two")
            del item["Etag"]
            self.assertEqual(read()["overview"], "Two")
            item["Overview"] = "Three"
            self.assertEqual(read()["overview"], "Three")
            self.assertEqual(project.call_count, 5)

    def test_blank_values_are_omitted_and_other_titles_are_rejected(self):
        def read(**values):
            return metadata.film_metadata(values, "m", "MOV", "42", "server")
        self.assertIsNone(read(Id="other", Name="Wrong"))
        self.assertIsNone(read(Type="Episode", Overview="Wrong"))
        self.assertIsNone(read(ProviderIds={"Tmdb": "41"}, Name="Wrong"))
        self.assertEqual(read(Name=" Title ", Overview=" ", ProductionYear=0, RunTimeTicks=0,
                              Genres=[None, " ", "Drama", "Drama"], People=[{}, None],
                              ProductionLocations=["France"], PremiereDate="2010-01-03T00:00:00Z",
                              ImageTags={"Primary": "?private"}, CommunityRating=8.2),
                         {"title": "Title", "genres": ["Drama"], "year": "2010", "countries": ["France"],
                          "premiere": "2010-01-03", "library_rating": 8.2})

    def test_movie_and_series_use_the_items_own_logo_tag(self):
        for kind, item_type in (("TV", "Series"), ("MOV", "Movie")):
            for tag in ("one", "two", "invalid?tag"):
                item = {"Id": kind, "Type": item_type, "Name": "Title", "Etag": tag, "ImageTags": {"Logo": tag},
                        "ParentLogoImageTag": "unrelated"}
                result = metadata.film_metadata(item, kind, kind, "local", "server")
                expected = None if "?" in tag else f"/mediaserver/image?item_id={kind}&image_type=Logo&tag={tag}"
                self.assertEqual(result.get("logo"), expected)
