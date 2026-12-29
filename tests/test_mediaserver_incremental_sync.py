import datetime
import json
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import scoped_session, sessionmaker

import app.db.media_db as media_db_module
from app.db.media_db import MediaDb
from app.db.models import BaseMedia, MEDIASYNCITEMS, MEDIASYNCSTATISTIC
from app.mediaserver.client.emby import Emby
from app.mediaserver.client.jellyfin import Jellyfin
from app.mediaserver.client.plex import Plex
from app.mediaserver.media_server import MediaServer
from app.mediaserver.webhook_event import WebhookEvent
from app.utils.types import MediaServerType
from web.main import App


class FakeResponse:
    def __init__(self, payload=None, status_code=200):
        self._payload = payload or {}
        self.status_code = status_code

    def json(self):
        return self._payload


class FakeRequest:
    def __init__(self, response):
        self.response = response
        self.calls = []

    def get_res(self, url, params=None):
        self.calls.append((url, params))
        return self.response


class EmbyBatchItemsTest(TestCase):
    @staticmethod
    def build_client():
        client = object.__new__(Emby)
        client._host = "http://emby.local:8096/"
        client._apikey = "api-key"
        return client

    def test_emby_film_episodes_only_requests_the_selected_season(self):
        client = self.build_client()
        request = FakeRequest(FakeResponse({"Items": []}))
        with patch("app.mediaserver.client.emby.RequestUtils", return_value=request):
            self.assertEqual(client.film_episodes("show-1", 3), {"Items": []})
            url, params = request.calls[0]
            self.assertTrue(url.endswith("/emby/Shows/show-1/Episodes"))
            self.assertEqual(params["Season"], 3)
            self.assertFalse(params["EnableUserData"])
            self.assertFalse(params["EnableImages"])
            self.assertIn("MediaSources", params["Fields"])
            client.film_episodes("show-1", 3, images=True)
            self.assertNotIn("Overview", params["Fields"])
            self.assertEqual(request.calls[1], (url, {**params, "EnableImages": True,
                                                      "Fields": params["Fields"] + ",Overview",
                                                      "EnableImageTypes": "Primary", "ImageTypeLimit": 1}))
            client.film_episodes("show-1", None)
            self.assertFalse(request.calls[2][1]["EnableImages"])
            self.assertNotIn("Fields", request.calls[2][1])
            request.response = FakeResponse(status_code=500)
            with self.assertRaises(RuntimeError):
                client.film_episodes("show-1", 3)

    def test_get_items_uses_one_recursive_batch_request_with_required_fields(self):
        request = FakeRequest(FakeResponse({
            "Items": [
                {
                    "Id": "movie-1",
                    "ParentId": "folder-1",
                    "Type": "Movie",
                    "Name": "Movie",
                    "OriginalTitle": "Original Movie",
                    "ProductionYear": 2026,
                    "DateCreated": "2026-07-26T12:30:00.0000000Z",
                    "ProviderIds": {"Tmdb": "10", "Imdb": "tt10"},
                    "Path": "/media/movie.mkv"
                },
                {"Id": "folder-1", "Type": "Folder", "Name": "Folder"}
            ]
        }))
        client = self.build_client()

        with patch("app.mediaserver.client.emby.RequestUtils", return_value=request):
            items = list(client.get_items("library-1"))

        self.assertEqual(len(items), 1)
        self.assertEqual(items[0], {
            "id": "movie-1",
            "library": "folder-1",
            "type": "Movie",
            "title": "Movie",
            "originalTitle": "Original Movie",
            "year": 2026,
            "tmdbid": "10",
            "imdbid": "tt10",
            "path": "/media/movie.mkv",
            "dateCreated": "2026-07-26T12:30:00.0000000Z",
            "json": str({
                "Id": "movie-1",
                "ParentId": "folder-1",
                "Type": "Movie",
                "Name": "Movie",
                "OriginalTitle": "Original Movie",
                "ProductionYear": 2026,
                "DateCreated": "2026-07-26T12:30:00.0000000Z",
                "ProviderIds": {"Tmdb": "10", "Imdb": "tt10"},
                "Path": "/media/movie.mkv"
            })
        })
        self.assertEqual(len(request.calls), 1)
        url, params = request.calls[0]
        self.assertEqual(url, "http://emby.local:8096/emby/Items")
        self.assertEqual(params["ParentId"], "library-1")
        self.assertTrue(params["Recursive"])
        self.assertEqual(params["IncludeItemTypes"], "Movie,Series")
        self.assertIn("ProductionYear", params["Fields"])
        self.assertIn("OriginalTitle", params["Fields"])
        self.assertIn("DateCreated", params["Fields"])
        self.assertFalse(params["EnableImages"])
        self.assertFalse(params["EnableUserData"])

    def test_get_items_raises_when_batch_snapshot_is_incomplete(self):
        request = FakeRequest(FakeResponse(status_code=500))
        client = self.build_client()

        with patch("app.mediaserver.client.emby.RequestUtils", return_value=request):
            with self.assertRaisesRegex(RuntimeError, "HTTP状态：500"):
                list(client.get_items("library-1"))


class JellyfinBatchItemsTest(TestCase):
    @staticmethod
    def build_client():
        client = object.__new__(Jellyfin)
        client._host = "http://jellyfin.local:8096/"
        client._apikey = "api-key"
        client._user = "admin-1"
        return client

    def test_refresh_reports_distinct_movie_files_and_disc_directories_on_the_correct_volume(self):
        client = self.build_client()
        request = Mock()
        request.get_res.return_value = FakeResponse([{"Locations": [
            "/media-01/movies/外语电影", "/media-02/movies/外语电影", "/same/movies",
        ]}])
        request.post_res.return_value = FakeResponse(status_code=204)
        movie = {"target_path": "/media-01/library/movies",
                 "directory": "/media-01/library/movies/外语电影/The Empire Strikes Back (1980)",
                 "filename": "The Empire Strikes Back (1980) DV.mkv"}
        other = {"target_path": "/same/movies", "directory": "/same/movies/Léon (1994)"}
        with patch.object(client, "_request", return_value=request):
            self.assertTrue(client.refresh_library_by_items([movie, other, movie]))
        request.get_res.assert_called_once_with(client._host + "Library/VirtualFolders", params=None)
        request.post_res.assert_called_once_with(
            client._host + "Library/Media/Updated", allow_redirects=False,
            json={"Updates": [
                {"Path": "/media-01/movies/外语电影/The Empire Strikes Back (1980)/The Empire Strikes Back (1980) DV.mkv",
                 "UpdateType": "Created"},
                {"Path": "/same/movies/Léon (1994)", "UpdateType": "Created"},
            ]},
        )

    def test_refresh_never_sends_a_library_root_unmapped_or_ambiguous_path(self):
        client = self.build_client()
        request = Mock()
        request.get_res.return_value = FakeResponse([{"Locations": [
            "/media-01/movies/外语电影", "/media-02/movies", "/media-02/library/movies",
        ]}])
        root = "/media-01/library/movies"
        items = [{"target_path": root, "directory": folder} for folder in (
            None, root, root + "/外语电影", root + "/外语电影/../film", root + "-other/外语电影/film",
        )]
        for prefix in ("media-02", "media-03"):
            library = f"/{prefix}/library/movies"
            items.append({"target_path": library, "directory": library + "/外语电影/film"})
        for name in ("", ".", "..", "../other.mkv", "/movies/film.mkv", "sub/film.mkv"):
            items.append({"target_path": root, "directory": root + "/外语电影/film", "filename": name})
        with patch.object(client, "_request", return_value=request):
            self.assertFalse(client.refresh_library_by_items(items))
        request.post_res.assert_not_called()

    def test_directory_notification_failure_never_triggers_a_full_scan(self):
        client = self.build_client()
        request = Mock()
        items = [{"target_path": "/movies", "directory": "/movies/Arrival (2016)"}]
        with patch.object(client, "_request", return_value=request):
            request.get_res.return_value = FakeResponse(status_code=503)
            self.assertFalse(client.refresh_library_by_items(items))
            request.post_res.assert_not_called()
            request.get_res.return_value = FakeResponse([{"Locations": ["/movies"]}])
            request.post_res.side_effect = [None, FakeResponse(status_code=403), TimeoutError()]
            for _ in range(3):
                self.assertFalse(client.refresh_library_by_items(items))
        self.assertEqual([c.args[0] for c in request.post_res.call_args_list],
                         [client._host + "Library/Media/Updated"] * 3)

    def test_jellyfin_film_episodes_does_not_turn_an_error_into_an_empty_list(self):
        client = self.build_client()
        request = FakeRequest(FakeResponse({"Items": []}))
        with patch.object(client, "_request", return_value=request):
            self.assertEqual(client.film_episodes("show-1", 2), {"Items": []})
            url, params = request.calls[0]
            self.assertTrue(url.endswith("/Shows/show-1/Episodes"))
            self.assertEqual(params["Season"], 2)
            self.assertFalse(params["EnableUserData"])
            self.assertFalse(params["EnableImages"])
            self.assertIn("MediaStreams", params["Fields"])
            client.film_episodes("show-1", 2, images=True)
            self.assertNotIn("Overview", params["Fields"])
            self.assertEqual(request.calls[1], (url, {**params, "EnableImages": True,
                                                      "Fields": params["Fields"] + ",Overview",
                                                      "EnableImageTypes": "Primary", "ImageTypeLimit": 1}))
            client.film_episodes("show-1", None)
            self.assertFalse(request.calls[2][1]["EnableImages"])
            self.assertNotIn("Fields", request.calls[2][1])
            request.response = None
            with self.assertRaises(RuntimeError):
                client.film_episodes("show-1", 2)

    def test_get_items_batches_details_and_preserves_series_in_separate_folders(self):
        movie = {
            "Id": "movie-1",
            "ParentId": "library-1",
            "Type": "Movie",
            "Name": "Movie",
            "OriginalTitle": "Original Movie",
            "ProductionYear": 2026,
            "ProviderIds": {"Tmdb": "10", "Imdb": "tt10"},
            "Path": "/media/movie.mkv",
            "DateCreated": "2026-12-06T09:00:00Z",
        }
        folders = [
            {"Id": "folder-1", "Type": "Folder"},
            {"Id": "folder-2", "Type": "Folder"},
        ]
        series = {"Type": "Series", "Name": "Series", "ProviderIds": {"Tmdb": "20"}}
        request = Mock()
        request.get_res.side_effect = [
            FakeResponse({"Items": [movie, *folders], "TotalRecordCount": 3}),
            FakeResponse({"Items": [{**series, "Id": "series-1"}], "TotalRecordCount": 1}),
            FakeResponse({"Items": [{**series, "Id": "series-2"}], "TotalRecordCount": 1}),
        ]
        client = self.build_client()
        with patch.object(client, "_request", return_value=request):
            items = list(client.get_items("library-1"))

        self.assertEqual(items[0], {
            "id": "movie-1",
            "library": "library-1",
            "type": "Movie",
            "title": "Movie",
            "originalTitle": "Original Movie",
            "year": 2026,
            "tmdbid": "10",
            "imdbid": "tt10",
            "path": "/media/movie.mkv",
            "dateCreated": "2026-12-06T09:00:00Z",
            "json": str(movie),
        })
        self.assertEqual([(item["id"], item["tmdbid"]) for item in items[1:]],
                         [("series-1", "20"), ("series-2", "20")])
        self.assertEqual(len(request.get_res.call_args_list), 3)
        for call, parent in zip(request.get_res.call_args_list, ("library-1", "folder-1", "folder-2")):
            self.assertEqual(call.args, ("http://jellyfin.local:8096/Users/admin-1/Items",))
            self.assertEqual(call.kwargs["params"]["ParentId"], parent)
            self.assertFalse(call.kwargs["params"]["Recursive"])
            self.assertIn("ProviderIds", call.kwargs["params"]["Fields"])
            self.assertIn("Etag", call.kwargs["params"]["Fields"])
            self.assertNotIn("MediaStreams", call.kwargs["params"]["Fields"])

    def test_sync_preserves_previous_snapshot_if_a_nested_folder_is_incomplete(self):
        client = self.build_client()
        request = Mock()
        request.get_res.side_effect = [
            FakeResponse({"MovieCount": 1, "SeriesCount": 1}),
            FakeResponse([{"ItemId": "library-1", "Name": "Library"}]),
            FakeResponse({
                "Items": [{"Id": "movie-1", "Type": "Movie"}, {"Id": "folder-1", "Type": "Folder"}],
                "TotalRecordCount": 2,
            }),
            FakeResponse({"Items": [], "TotalRecordCount": 1}),
        ]
        mediaserver = object.__new__(type(MediaServer()))
        mediaserver._server = client
        mediaserver.mediadb = Mock()
        mediaserver.progress = Mock()

        with patch.object(client, "_request", return_value=request):
            self.assertIsNone(mediaserver.sync_mediaserver())
        mediaserver.mediadb.sync_snapshot.assert_not_called()


class PlexItemsTest(TestCase):
    def test_get_items_maps_added_at_to_date_created(self):
        item = Mock(
            key="/library/metadata/1",
            librarySectionID=1,
            type="movie",
            title="Movie",
            year=2026,
            addedAt=datetime.datetime(2026, 7, 26, 12, 30, 0),
        )
        section = Mock()
        section.all.return_value = [item]
        client = object.__new__(Plex)
        client._plex = Mock()
        client._plex.library.sectionByID.return_value = section

        items = [entry for entry in client.get_items("1") if entry]

        self.assertEqual(items[0]["dateCreated"], "2026-07-26T12:30:00")


class MediaDbSnapshotTest(TestCase):
    def setUp(self):
        self.original_engine = media_db_module._Engine
        self.original_session = media_db_module._Session
        self.engine = create_engine("sqlite:///:memory:")
        self.session_factory = scoped_session(sessionmaker(bind=self.engine,
                                                           autoflush=True,
                                                           autocommit=False))
        BaseMedia.metadata.create_all(self.engine)
        media_db_module._Engine = self.engine
        media_db_module._Session = self.session_factory
        self.db = MediaDb()

    def tearDown(self):
        MediaDb._date_created_backfill_required = False
        self.session_factory.remove()
        self.engine.dispose()
        media_db_module._Engine = self.original_engine
        media_db_module._Session = self.original_session

    @staticmethod
    def item(item_id, item_type, title, year, tmdbid=None, date_created=None):
        return {
            "id": item_id,
            "library": "library-1",
            "type": item_type,
            "title": title,
            "originalTitle": title,
            "year": year,
            "tmdbid": tmdbid,
            "imdbid": None,
            "path": "/media/%s" % item_id,
            "dateCreated": date_created,
        }

    def test_sync_snapshot_applies_add_update_delete_in_one_server_scope(self):
        first = self.db.sync_snapshot("Emby", [
            self.item("movie-1", "Movie", "Old Title", 2025, "1"),
            self.item("series-1", "Series", "Series", 2024, "2")
        ])
        self.db.insert("Jellyfin", self.item("jellyfin-1", "Movie", "Keep", 2020))

        original_movie = self.db.session.query(MEDIASYNCITEMS).filter(
            MEDIASYNCITEMS.SERVER == "Emby",
            MEDIASYNCITEMS.ITEM_ID == "movie-1"
        ).one()
        original_database_id = original_movie.ID

        second = self.db.sync_snapshot("Emby", [
            self.item("movie-1", "Movie", "New Title", 2026, "1"),
            self.item("movie-2", "Movie", "New Movie", 2026, "3")
        ])

        self.assertEqual(first, {
            "total_count": 2,
            "movie_count": 1,
            "tv_count": 1,
            "added_count": 2,
            "updated_count": 0,
            "deleted_count": 0,
            "unchanged_count": 0
        })
        self.assertEqual(second, {
            "total_count": 2,
            "movie_count": 2,
            "tv_count": 0,
            "added_count": 1,
            "updated_count": 1,
            "deleted_count": 1,
            "unchanged_count": 0
        })

        emby_items = self.db.session.query(MEDIASYNCITEMS).filter(
            MEDIASYNCITEMS.SERVER == "Emby"
        ).order_by(MEDIASYNCITEMS.ITEM_ID).all()
        self.assertEqual([item.ITEM_ID for item in emby_items], ["movie-1", "movie-2"])
        self.assertEqual(emby_items[0].ID, original_database_id)
        self.assertEqual(emby_items[0].TITLE, "New Title")
        self.assertEqual(emby_items[0].YEAR, "2026")
        self.assertEqual(
            self.db.session.query(MEDIASYNCITEMS).filter(
                MEDIASYNCITEMS.SERVER == "Jellyfin"
            ).count(),
            1
        )

        statistics = self.db.session.query(MEDIASYNCSTATISTIC).filter(
            MEDIASYNCSTATISTIC.SERVER == "Emby"
        ).one()
        self.assertEqual(statistics.TOTAL_COUNT, "2")
        self.assertEqual(statistics.MOVIE_COUNT, "2")
        self.assertEqual(statistics.TV_COUNT, "0")

    def test_exists_matches_tmdb_and_title_only_on_the_selected_server(self):
        self.db.sync_snapshot("Emby", [self.item("emby-1", "Movie", "Legacy Movie", 2026, "1")])
        self.db.sync_snapshot("Jellyfin", [
            self.item("jellyfin-1", "Movie", "Current Movie", 2026, "2"),
            self.item("jellyfin-2", "Movie", "Title Only", 2024),
        ])

        self.assertFalse(self.db.exists("Jellyfin", "Legacy Movie", 2026, 1))
        self.assertTrue(self.db.exists("Emby", "Legacy Movie", 2026, 1))
        self.assertTrue(self.db.exists("Jellyfin", "Translated Movie", None, 2))
        self.assertFalse(self.db.exists("Jellyfin", "Current Movie", 2026, 1))
        self.assertTrue(self.db.exists("Jellyfin", "Title Only", 2024, 3))
        self.assertFalse(self.db.exists("Jellyfin", "Title Only", 2026, None))

    def test_film_rows_are_scoped_to_server_type_and_provider(self):
        self.db.sync_snapshot("Emby", [self.item("other", "Movie", "A", 2024, "1")])
        self.db.sync_snapshot("Jellyfin", [
            self.item("low", "Movie", "A", 2024, "1"),
            self.item("high", "Movie", "A", 2024, "1"),
            self.item("series", "Series", "A", 2024, "1"),
            self.item("remake", "Movie", "A", 2024, "2"),
            self.item("legacy", "Movie", "A", 2024),
        ])
        def ids(mid, item):
            return {r.ITEM_ID for r in self.db.film_rows("Jellyfin", ["Movie"], mid, item)}

        self.assertEqual(ids("1", "remake"), {"low", "high"})
        self.assertEqual(ids("1", "legacy"), {"low", "high", "legacy"})
        self.assertEqual(ids(None, "legacy"), {"legacy"})
        self.assertEqual(ids(None, "series"), set())
        self.assertEqual(ids(None, None), set())

    def test_list_synced_items_sorts_by_date_created_before_pagination(self):
        self.db.sync_snapshot("Emby", [
            self.item("movie-old", "Movie", "Zulu", 2024, date_created="2024-01-01T00:00:00Z"),
            self.item("movie-new", "Movie", "Alpha", 2026, date_created="2026-07-26T12:30:00Z"),
            self.item("movie-middle", "Movie", "Bravo", 2025, date_created="2025-03-15T08:00:00Z"),
        ])

        first_page, total = self.db.list_synced_items(
            item_type="Movie",
            page=1,
            page_size=2,
            sort_by="date_created",
        )
        second_page, _ = self.db.list_synced_items(
            item_type="Movie",
            page=2,
            page_size=2,
            sort_by="date_created",
        )

        self.assertEqual(total, 3)
        self.assertEqual([item.ITEM_ID for item in first_page], ["movie-new", "movie-middle"])
        self.assertEqual([item.ITEM_ID for item in second_page], ["movie-old"])

    def test_init_db_adds_date_created_column_to_existing_media_table(self):
        legacy_engine = create_engine("sqlite:///:memory:")
        try:
            with legacy_engine.begin() as connection:
                connection.execute(
                    media_db_module.text(
                        'CREATE TABLE "MEDIASYNC_ITEMS" ("ID" INTEGER PRIMARY KEY, '
                        '"TITLE" TEXT)'
                    )
                )
                connection.execute(
                    media_db_module.text(
                        'INSERT INTO "MEDIASYNC_ITEMS" ("TITLE") VALUES ("Legacy Movie")'
                    )
                )
            with patch.object(media_db_module, "_Engine", legacy_engine):
                MediaDb.init_db()
            with legacy_engine.connect() as connection:
                columns = {
                    row[1]
                    for row in connection.execute(
                        media_db_module.text("PRAGMA table_info('MEDIASYNC_ITEMS')")
                    )
                }
                indexes = {
                    row[1]
                    for row in connection.execute(
                        media_db_module.text("PRAGMA index_list('MEDIASYNC_ITEMS')")
                    )
                }
        finally:
            legacy_engine.dispose()

        self.assertIn("DATE_CREATED", columns)
        self.assertIn("SHELF_SPECS", columns)
        self.assertIn("SPEC_ETAG", columns)
        self.assertIn("ix_MEDIASYNC_ITEMS_DATE_CREATED", indexes)
        self.assertTrue(MediaDb.consume_date_created_backfill_required())
        self.assertFalse(MediaDb.consume_date_created_backfill_required())

    def test_lightweight_sync_preserves_specs_only_for_unchanged_media(self):
        item = self.item("abc", "Movie", "Demo", 2026, "2")
        self.db.sync_snapshot("Jellyfin", [{**item, "shelf_specs": '[{"sound":"ma"}]'}])
        self.db.sync_snapshot("Emby", [item])
        result = self.db.sync_snapshot("Jellyfin", [item])
        self.assertEqual(result["updated_count"], 0)
        rows = self.db.shelf_rows("Jellyfin", ["Movie"])
        self.assertEqual([row.SHELF_SPECS for row in rows], ['[{"sound":"ma"}]'])
        self.db.sync_snapshot("Jellyfin", [{**item, "path": "/changed/movie.mkv"}])
        self.assertIsNone(self.db.shelf_rows("Jellyfin", ["Movie"])[0].SHELF_SPECS)

    def movie_sync(self, *items):
        server = Mock(server_type="Jellyfin")
        server.get_medias_count.return_value = {"MovieCount": len(items)}
        server.get_libraries.return_value = [{"id": "lib"}]
        server.get_items.return_value = items
        service = object.__new__(type(MediaServer()))
        service._server, service.mediadb, service.progress = server, self.db, Mock()
        service._waiting_movies = set()
        return service, server

    @staticmethod
    def analyzed(key, **fields):
        return {"Id": key, "Type": "Movie", "Path": "/media/" + key,
                "MediaStreams": [{"Type": "Video", "Codec": "hevc", "Width": 3840, "Height": 1600,
                                  "VideoRangeType": "Dolby Vision"},
                                 {"Type": "Audio", "Codec": "dts", "Profile": "DTS-HD MA + DTS:X",
                                  "Channels": 8, "IsDefault": True}], **fields}

    @patch("app.activity_monitor.library_synced")
    def test_automatic_sync_only_probes_new_and_replaced_movies(self, _):
        old = self.item("old", "Movie", "A", 2001)
        new = self.item("new", "Movie", "B", 2002)
        self.db.sync_snapshot("Jellyfin", [dict(old, shelf_specs='[{"sound":"dd"}]')])
        self.db.sync_snapshot("Emby", [new])
        stable = dict(old, etag="first")
        service, server = self.movie_sync(stable, new, self.item("series", "Series", "C", 2003))
        server.library_tracks.return_value = {"Items": [self.analyzed("new"), self.analyzed("old")]}
        service.sync_mediaserver(MediaServerType.JELLYFIN)
        params = server.library_tracks.call_args.args[0]
        self.assertEqual(params["Ids"], "new")
        self.assertEqual(params["IncludeItemTypes"], "Movie")
        self.assertIn("MediaStreams", params["Fields"])
        rows = {r.ITEM_ID: r for r in self.db.shelf_rows("Jellyfin", ["Movie"])}
        self.assertEqual(rows["old"].SHELF_SPECS, '[{"sound":"dd"}]')
        spec, = json.loads(rows["new"].SHELF_SPECS)
        self.assertEqual((spec["resolution"], spec["sound"], spec["carrier"]), ("4K", "dtsx", "ma"))
        self.assertNotIn("/media/", str(spec))
        self.assertIsNone(self.db.shelf_rows("Emby", ["Movie"])[0].SHELF_SPECS)
        service.sync_mediaserver()
        server.library_tracks.assert_called_once()
        stable["etag"] = "replacement"
        server.get_items.return_value = [stable]
        service.sync_mediaserver()
        self.assertEqual(server.library_tracks.call_args.args[0]["Ids"], "old")
        self.assertEqual(server.library_tracks.call_count, 2)
        self.assertEqual(self.db.pending_movie_specs("Jellyfin"), {})

    @patch("app.activity_monitor.library_synced")
    @patch("app.mediaserver.media_server.threading.Timer")
    def test_retry_waits_for_every_source_and_skips_successful_movies(self, timer, _):
        service, server = self.movie_sync(*(self.item(k, "Movie", k, 2002) for k in ("a", "b")))
        ready = {"MediaStreams": self.analyzed("b")["MediaStreams"]}
        pending = {"MediaStreams": ready["MediaStreams"][:1], "Path": "/media/title.DTS.X.mkv"}
        server.library_tracks.return_value = {"Items": [self.analyzed("a"),
            self.analyzed("b", MediaSources=[ready, pending])]}
        service.sync_mediaserver()
        timer.return_value.start.assert_called_once()
        self.assertEqual(set(self.db.pending_movie_specs("Jellyfin")), {"b"})
        service.sync_mediaserver()
        server.library_tracks.assert_called_once()
        server.library_tracks.return_value = {"Items": [self.analyzed("b", MediaSources=[ready, ready])]}
        delay, retry = timer.call_args.args
        self.assertGreater(delay, 0)
        retry(*timer.call_args.kwargs["args"])
        self.assertEqual(server.library_tracks.call_args.args[0]["Ids"], "b")
        self.assertEqual(server.get_libraries.call_count, 2)
        self.assertEqual(self.db.pending_movie_specs("Jellyfin"), {})
        self.assertEqual(len(json.loads(self.db.film_rows("Jellyfin", ["Movie"], item_id="b")[0].SHELF_SPECS)), 2)
        timer.assert_called_once()

    @patch("app.activity_monitor.library_synced")
    @patch("app.mediaserver.media_server.threading.Timer")
    def test_retry_is_bounded_and_a_failed_probe_preserves_the_shelf(self, timer, _):
        service, server = self.movie_sync(self.item("a", "Movie", "A", 2002))
        server.library_tracks.side_effect = [TimeoutError(), {"Items": []},
            {"Items": [self.analyzed("a", Path="/other")]}, {"Items": [self.analyzed("a", MediaStreams=[])]}]
        self.assertEqual(service.sync_mediaserver()["added_count"], 1)
        for i, delay in enumerate(service.MOVIE_RETRY_DELAYS):
            call = timer.call_args_list[i]
            self.assertEqual(call.args[0], delay)
            call.args[1](*call.kwargs["args"])
        self.assertEqual(timer.call_count, len(service.MOVIE_RETRY_DELAYS))
        self.assertEqual(set(self.db.pending_movie_specs("Jellyfin")), {"a"})
        self.assertFalse(service._waiting_movies)

    @patch("app.activity_monitor.library_synced")
    @patch("app.mediaserver.media_server.threading.Timer")
    def test_later_batch_failure_does_not_reprobe_committed_movies(self, timer, _):
        service, server = self.movie_sync(*(self.item(str(i), "Movie", "A", 2002) for i in range(43)))
        batches = []

        def fetch(params):
            keys = params["Ids"].split(",")
            batches.append(set(keys))
            if len(batches) == 2:
                raise TimeoutError
            return {"Items": [self.analyzed(key) for key in keys]}

        server.library_tracks.side_effect = fetch
        service.sync_mediaserver()
        self.assertEqual([len(group) for group in batches], [40, 3])
        self.assertTrue(batches[0].isdisjoint(batches[1]))
        timer.call_args.args[1](*timer.call_args.kwargs["args"])
        self.assertEqual(batches[1], batches[2])
        self.assertEqual(self.db.pending_movie_specs("Jellyfin"), {})

    @patch("app.activity_monitor.library_synced")
    @patch("app.mediaserver.media_server.threading.Timer")
    def test_retry_stops_when_jellyfin_configuration_changes(self, timer, _):
        service, server = self.movie_sync(self.item("a", "Movie", "A", 2002))
        server.library_tracks.return_value = {"Items": [self.analyzed("a", MediaStreams=[
            {"Type": "Video"}, {"Type": "Audio", "Codec": "unknown"}])]}
        service.sync_mediaserver()
        service._server = Mock(server_type="Jellyfin")
        timer.call_args.args[1](*timer.call_args.kwargs["args"])
        server.library_tracks.assert_called_once()
        service._server.library_tracks.assert_not_called()

    @patch("app.activity_monitor.library_synced")
    @patch("app.mediaserver.media_server.threading.Timer")
    def test_stale_retries_and_writes_ignore_replacement_removal_and_manual_sync(self, timer, _):
        items = [self.item(k, "Movie", k, 2001) for k in ("a", "b", "c")]
        service, server = self.movie_sync(*items)
        server.library_tracks.return_value = {"Items": []}
        service.sync_mediaserver()
        targets = self.db.pending_movie_specs("Jellyfin")
        manual = '[{"resolution":"1080p"}]'
        self.db.sync_snapshot("Jellyfin", [dict(items[0], path="/new"), dict(items[1], shelf_specs=manual)])
        self.db.fill_movie_specs("Jellyfin", targets, {k: ("stale", None) for k in targets})
        timer.call_args.args[1](*timer.call_args.kwargs["args"])
        server.library_tracks.assert_called_once()
        self.assertEqual({r.ITEM_ID: r.SHELF_SPECS for r in self.db.shelf_rows("Jellyfin", ["Movie"])},
                         {"a": None, "b": manual})

    def test_sync_snapshot_does_not_rewrite_unchanged_rows(self):
        item = self.item("movie-1", "Movie", "Movie", 2026, "1")
        self.db.sync_snapshot("Emby", [item])
        original = self.db.session.query(MEDIASYNCITEMS).filter(
            MEDIASYNCITEMS.SERVER == "Emby",
            MEDIASYNCITEMS.ITEM_ID == "movie-1"
        ).one()

        result = self.db.sync_snapshot("Emby", [item])
        current = self.db.session.query(MEDIASYNCITEMS).filter(
            MEDIASYNCITEMS.SERVER == "Emby",
            MEDIASYNCITEMS.ITEM_ID == "movie-1"
        ).one()

        self.assertEqual(result["unchanged_count"], 1)
        self.assertEqual(result["added_count"], 0)
        self.assertEqual(result["updated_count"], 0)
        self.assertEqual(result["deleted_count"], 0)
        self.assertEqual(current.ID, original.ID)

    def test_sync_snapshot_rolls_back_all_changes_when_commit_fails(self):
        original = self.item("movie-1", "Movie", "Original", 2025, "1")
        self.db.sync_snapshot("Emby", [original])
        session = self.db.session

        with patch.object(session, "commit", side_effect=RuntimeError("commit failed")):
            with self.assertRaisesRegex(RuntimeError, "commit failed"):
                self.db.sync_snapshot("Emby", [
                    self.item("movie-1", "Movie", "Changed", 2026, "1"),
                    self.item("movie-2", "Movie", "New", 2026, "2")
                ])

        items = session.query(MEDIASYNCITEMS).filter(
            MEDIASYNCITEMS.SERVER == "Emby"
        ).all()
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].ITEM_ID, "movie-1")
        self.assertEqual(items[0].TITLE, "Original")
        self.assertEqual(items[0].YEAR, "2025")


class LibraryWebhookTest(TestCase):
    def setUp(self):
        WebhookEvent._library_sync_timer = None

    def tearDown(self):
        timer = WebhookEvent._library_sync_timer
        if timer:
            timer.cancel()
        WebhookEvent._library_sync_timer = None

    @staticmethod
    def build_handler(server_type=MediaServerType.EMBY):
        handler = object.__new__(WebhookEvent)
        handler.mediaserver = Mock()
        handler.mediaserver.get_type.return_value = server_type
        return handler

    def test_library_event_schedules_debounced_snapshot_without_parsing_sparse_item(self):
        handler = self.build_handler()
        timer = Mock()

        with patch("app.mediaserver.webhook_event.threading.Timer", return_value=timer) as timer_factory:
            handler.emby_action({
                "Event": "library.deleted",
                "Item": {"Id": "movie-1", "Type": "Movie", "Overview": None}
            })

        timer_factory.assert_called_once_with(
            WebhookEvent.LIBRARY_SYNC_DELAY_SECONDS,
            handler.mediaserver.sync_mediaserver,
            args=(MediaServerType.EMBY,)
        )
        self.assertTrue(timer.daemon)
        timer.start.assert_called_once_with()

    def test_consecutive_library_events_cancel_previous_timer(self):
        handler = self.build_handler()
        first_timer = Mock()
        second_timer = Mock()

        with patch("app.mediaserver.webhook_event.threading.Timer",
                   side_effect=[first_timer, second_timer]):
            handler.emby_action({"Event": "library.new"})
            handler.emby_action({"Event": "library.deleted"})

        first_timer.cancel.assert_called_once_with()
        second_timer.start.assert_called_once_with()

    def test_jellyfin_add_and_delete_notifications_reach_the_shared_sync_timer(self):
        handler = self.build_handler(MediaServerType.JELLYFIN)
        first_timer, second_timer = Mock(), Mock()
        client = App.test_client()

        with patch("web.main.WebhookEvent", return_value=handler), \
                patch("web.main.SpeedLimiter"), patch("web.main.ThreadHelper") as thread_helper, \
                patch("app.mediaserver.webhook_event.threading.Timer",
                      side_effect=[first_timer, second_timer]) as timer_factory:
            thread_helper.return_value.start_thread.side_effect = lambda fn, args: fn(*args)
            for event in ("ItemAdded", "ItemDeleted"):
                response = client.post("/jellyfin", json={"NotificationType": event})
                self.assertEqual(response.data, b"Ok")

        self.assertEqual(timer_factory.call_count, 2)
        timer_factory.assert_called_with(WebhookEvent.LIBRARY_SYNC_DELAY_SECONDS,
                                         handler.mediaserver.sync_mediaserver,
                                         args=(MediaServerType.JELLYFIN,))
        first_timer.cancel.assert_called_once_with()
        second_timer.start.assert_called_once_with()

    def test_inactive_jellyfin_events_do_not_start_a_sync(self):
        handler = self.build_handler(MediaServerType.EMBY)
        with patch("app.mediaserver.webhook_event.threading.Timer") as timer_factory:
            handler.jellyfin_action({"NotificationType": "ItemDeleted"})
        timer_factory.assert_not_called()

    def test_pending_webhook_skips_sync_if_media_server_changed(self):
        mediaserver = object.__new__(type(MediaServer()))
        mediaserver._server = Mock(server_type="Emby")
        mediaserver.sync_mediaserver(MediaServerType.JELLYFIN)
        mediaserver._server.get_medias_count.assert_not_called()
