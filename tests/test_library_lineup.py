import datetime
import json
import tempfile
from collections import Counter
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.for_you import ForYouService, ForYouStore
from app.media.library_lineup import _imdb, _match, _references, plan_week
from app.mediaserver.client.emby import Emby
from app.mediaserver.client.jellyfin import Jellyfin
from app.mediaserver.lineup import _fetch, cached_credits
from config import Config
from tests.test_for_you import FakeMedia, FakeMediaServer, MemoryDict, movie


START = datetime.datetime(2026, 12, 20, 10).timestamp()


def person(i):
    return {"Type": "Actor", "Id": str(i), "Name": f"Actor {i}"}


def library():
    history = []
    films = []
    for n in range(10):
        genres = [f"Style {n}", f"Genre {n}"]
        for j in range(2):
            history.append(movie(1000 + n + 10 * j, genres=genres, tags=[f"story {n}"],
                                 people=[person(n)], played=True))
        for j in range(25):
            days = j if j < 5 else 1000
            created = datetime.datetime.fromtimestamp(START - days * 86400).isoformat()
            films.append(movie(25 * n + j + 1, year=1930 + 10 * (j % 8), genres=genres,
                               tags=[f"story {n}"], people=[person(n)] if j % 3 else [],
                               collection_id=str(10 * n + j // 3), date_created=created,
                               community_rating=8.2, imdb_votes=2000, imdb_rating=7.8))
    return films, sorted(history, key=lambda item: int(item["tmdbid"]))


class LibraryLineupTest(TestCase):
    def setUp(self):
        self.cache = MemoryDict()
        self.server = FakeMediaServer(*library())
        self.now = START

    def page(self, limit=10, scope="a", user="one"):
        service = ForYouService(self.server, FakeMedia(), ForYouStore(self.cache), now=lambda: self.now)
        return service.get_page(user_id=user, scope=scope, limit=limit)

    def picks(self, **kw):
        return next((s["items"] for s in self.page(**kw)["sections"] if s["id"] == "top_picks"), [])

    def test_ten_slots_and_weekly_rotation(self):
        films, history = library()
        days = plan_week(films, history, self.now, [])
        by_key = {i["tmdbid"]: i for i in films + history}
        self.assertEqual(len({k for d in days for k in d["ids"]}), 70)
        self.assertEqual(len({d["person"] for d in days} - {""}), 7)
        self.assertEqual(len({d["ref"] for d in days} - {""}), 7)
        self.assertEqual(days[0]["ref"], history[0]["tmdbid"])
        self.assertEqual(len({by_key[d["ids"][0]]["genres"][0] for d in days}), 7)
        self.assertEqual(len({by_key[d["ids"][7]]["year"] // 10 for d in days}), 7)
        last_pair = set()
        for n, d in enumerate(days):
            picks = [by_key[k] for k in d["ids"]]
            self.assertEqual(len({m["collection_id"] for m in picks}), 10)
            self.assertLessEqual(max(Counter(m["genres"][0] for m in picks).values()), 2)
            self.assertEqual(d["reasons"][2:4], ["最近入库", "片库遗珠"])
            self.assertEqual(d["reasons"][8:], ["冷门高分", "随机惊喜"])
            match = picks[5]
            anchor = by_key[d["ref"]]
            pair = set(match["genres"]).intersection(anchor["genres"])
            self.assertGreaterEqual(len(pair), 2)
            self.assertTrue(set(anchor["tags"]).intersection(match["tags"]))
            self.assertFalse(last_pair.intersection(pair))
            self.assertGreaterEqual(match["community_rating"], 7)
            last_pair = pair
            for adjacent in days[max(0, n - 1):n + 2]:
                for k in adjacent["ids"]:
                    if k != d["ids"][6]:
                        self.assertNotIn(d["person"], [p["Id"] for p in by_key[k]["people"]])

    def test_cache_survives_new_services_and_limits_and_excludes_previous_seven_days(self):
        seen = []
        for day in range(15):
            self.now = START + day * 86400
            picks = self.picks(limit=20)
            ids = [i["tmdbid"] for i in picks]
            self.assertEqual(len(set(ids)), 10)
            self.assertTrue(set(ids).isdisjoint(k for s in seen[-7:] for k in s))
            seen.append(ids)
            self.server.candidates.reverse()
            self.assertEqual(self.picks(limit=4), picks[:4])
            self.assertEqual(self.picks(limit=10), picks)
        state = ForYouStore(self.cache).lineup("a")
        self.assertLessEqual(len(state["days"]), 14)
        self.assertNotIn("overview", json.dumps(state))

    def test_exactly_eighty_choices_can_cover_seven_previous_days_plus_today(self):
        films, history = library()
        previous = []
        for week in range(3):
            for day in plan_week(films[:80], history, START + week * 7 * 86400, previous[-7:]):
                picks = set(day["ids"])
                self.assertEqual(len(picks), 10)
                self.assertTrue(picks.isdisjoint(k for d in previous[-7:] for k in d["ids"]))
                previous.append(day)

    def test_hidden_watched_progress_and_account_isolation_even_with_second_copies(self):
        selected = self.picks()
        first, second, third = selected[:3]
        for c in selected[:3]:
            self.server.candidates.append(movie(2000 + int(c["item_id"]), tmdbid=c["tmdbid"]))
        store = ForYouStore(self.cache)
        token = store.hide("a", first["key"])
        self.assertFalse(any(i["tmdbid"] == first["tmdbid"] for i in self.picks()))
        self.assertIn(first["tmdbid"], [i["tmdbid"] for i in self.picks(scope="b")])
        self.assertTrue(store.undo("a", token))
        self.assertEqual(self.picks(), selected)
        for item in self.server.candidates:
            if item["id"] == second["item_id"]:
                item["played"] = True
            if item["id"] == third["item_id"]:
                item["playback_position_ticks"] = 300000
        store.hide("a", "tmdb:" + first["tmdbid"])
        current = self.picks()
        self.assertTrue({i["tmdbid"] for i in selected[:3]}.isdisjoint(i["tmdbid"] for i in current))
        self.assertEqual(current[3:], selected[3:])
        self.assertEqual(len(current), 10)

    def test_cold_credits_do_not_reshuffle_today_and_are_used_tomorrow(self):
        credits = {i["id"]: i.pop("people") for i in self.server.history + self.server.candidates}
        self.server.get_lineup_credits = Mock(side_effect=[{}, credits])
        today = self.picks()
        self.assertEqual(today[6]["reason"], "片库精选")
        self.assertEqual(today, self.picks(limit=20))
        self.server.get_lineup_credits.assert_called_once()
        self.now += 86400
        tomorrow = self.picks()
        self.assertIn("熟悉的影人", tomorrow[6]["reason"])
        self.assertNotEqual(today[5]["reason"], tomorrow[5]["reason"])
        self.assertTrue({i["tmdbid"] for i in today}.isdisjoint(i["tmdbid"] for i in tomorrow))

    def test_cached_picks_refresh_live_fields_and_hide_a_missing_reference(self):
        today = self.picks()
        self.assertIn("看过《", today[5]["reason"])
        self.server.history.clear()
        item = next(i for i in self.server.candidates if i["id"] == today[0]["item_id"])
        item["title"] = "新片名"
        self.cache.set("ForYouLineup", "v1:b", '{"days":[{}]}')
        updated = self.picks()
        self.assertEqual(updated[0]["display_title"], "新片名")
        self.assertEqual(updated[5]["reason"], "片库精选")
        self.assertEqual(len(self.picks(scope="b")), 10)

    def test_cooldown_with_no_history_or_votes_and_no_cache(self):
        for i in self.server.candidates:
            i.pop("imdb_votes")
            i.pop("imdb_rating")
        previous = []
        for day in range(14):
            self.now = START + day * 86400
            picks = self.picks(user=None, scope="guest")
            self.assertEqual(len(picks), 10)
            self.assertNotIn("冷门", picks[8]["reason"])
            self.assertEqual(picks[5]["reason"], "片库精选")
            ids = {i["tmdbid"] for i in picks}
            self.assertTrue(all(not ids & group for group in previous[-7:]))
            previous.append(ids)

    def test_tiny_library_does_not_repeat_or_make_personal_claims(self):
        self.server.candidates = [movie(1), movie(2, genres=[], year=None), movie(3, tmdbid="1")]
        self.server.get_lineup_credits = Mock()
        for n in range(10):
            self.now += 86400
            picks = self.picks(user=None, scope="guest")
            self.assertCountEqual([i["tmdbid"] for i in picks], ["1", "2"])
            self.assertFalse(any("看过" in i["reason"] or "影人" in i["reason"] for i in picks))
        self.server.get_lineup_credits.assert_not_called()

    def test_reference_filtering_and_missing_tags(self):
        history = [movie(i, genres=["喜剧", "爱情"], tags=["remake", "cafe"]) for i in range(1, 15)]
        refs = _references([history[0]] + history)
        self.assertEqual([a.key for a in refs], [str(i) for i in range(1, 11)])
        film = SimpleNamespace(genres=("comedy", "romance"), tags={"cafe"}, rating=7, quality=.8)
        self.assertIsNotNone(_match(film, refs[0]))
        film.rating = 6.99
        self.assertIsNone(_match(film, refs[0]))
        film.rating, film.tags = 9, {"remake"}
        self.assertIsNone(_match(film, refs[0]))
        film.tags, film.genres = {"cafe"}, ("comedy",)
        self.assertIsNone(_match(film, refs[0]))
        for i in self.server.candidates:
            i["tags"] = []
        self.assertEqual(self.picks()[5]["reason"], "片库精选")

    def test_optional_vote_cache_matches_only_its_own_imdb_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            item = {"imdbid": "tt1234567"}
            self.assertEqual(_imdb(item, root), (0, 0))
            path = root / "tt1234567.json"
            info = {"imdbID": "tt1234567", "imdbVotes": "3,401", "imdbRating": "8.0"}
            path.write_text(json.dumps(info))
            self.assertEqual(_imdb(item, root), (8, 3401))
            path.write_text(json.dumps(dict(info, imdbID="tt7654321")))
            self.assertEqual(_imdb(item, root), (0, 0))
            path.write_text("invalid")
            self.assertEqual(_imdb(item, root), (0, 0))


class LineupMetadataTest(TestCase):
    def test_batched_credits_are_scoped_and_limited(self):
        for kind, prefix in ((Jellyfin, ""), (Emby, "emby/")):
            client = kind.__new__(kind)
            client._host, client._apikey = "https://server/", "key"
            with patch("app.mediaserver.lineup.RequestUtils") as req:
                response = req.return_value.get_res.return_value
                response.status_code = 200
                people = [person(i) for i in range(8)] + [dict(person(9), Type="Director")]
                response.json.return_value = {"Items": [{"Id": "1", "People": people}, {"Id": "other"}]}
                result = _fetch(client, "viewer", [str(i) for i in range(100)])
                self.assertEqual(req.return_value.get_res.call_count, 2)
                self.assertEqual(req.return_value.get_res.call_args.args[0],
                                 "https://server/" + prefix + "Users/viewer/Items")
                self.assertEqual(list(result), ["1"])
                self.assertEqual([p["Id"] for p in result["1"]], ["9", "0", "1", "2", "3", "4"])

    def test_cache_is_partitioned_and_only_returns_requested_ids(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(Config(), "get_config_path", return_value=tmp), \
                patch("app.mediaserver.lineup._fetch", return_value={"one": [person(1)], "two": []}) as fetch, \
                patch("app.mediaserver.lineup._worker.submit", side_effect=lambda fn, *args: fn(*args)):
            self.assertEqual(cached_credits(None, None, "a", ["one"]), {})
            self.assertEqual(cached_credits(None, "../other", "a", ["one"]), {})
            fetch.assert_not_called()
            self.assertEqual(cached_credits(None, "u", "a", ["one", "two"]), {})
            self.assertEqual(cached_credits(None, "u", "a", ["one"]), {"one": [person(1)]})
            self.assertEqual(cached_credits(None, "u", "b", ["one"]), {})
            self.assertEqual(fetch.call_count, 2)
