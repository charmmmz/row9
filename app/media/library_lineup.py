"""Plan the ten discovery picks in server-local calendar days, independently of page size."""

import hashlib
import json
import math
import re
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path

from app.media.library_recommendation import LibraryRecommendationService as Ranking, media_timestamp
from config import Config


WEEK = 7
SLOTS = ("个人口味", "高分佳作", "最近入库", "片库遗珠", "换个口味",
         "相似影片", "熟悉的影人", "年代经典", "冷门高分", "随机惊喜")
# Production details and generic tags alone don't establish story similarity.
GENERIC = {"based on novel or book", "duringcreditsstinger", "aftercreditsstinger",
           "friendship", "based on true story", "new york city", "reboot", "sequel",
           "remake", "based on comic", "based on tv series"}
GENRES = {
    "action": "动作 アクション", "adventure": "冒险 アドベンチャー", "animation": "动画 アニメーション",
    "comedy": "喜剧 comédie commedia", "crime": "犯罪 krimi", "documentary": "纪录",
    "drama": "剧情 ドラマ drame dramma драма", "family": "家庭 ファミリー", "fantasy": "奇幻 ファンタジー",
    "history": "历史 履歴 historie история", "horror": "恐怖 ужасы", "music": "音乐",
    "mystery": "悬疑 mystère", "romance": "爱情 ロマンス", "science fiction": "科幻 sci-fi",
    "thriller": "惊悚", "war": "战争 戦争 военный kriegsfilm guerre", "western": "西部",
}
ALIASES = {alias: genre for genre, labels in GENRES.items() for alias in labels.split()}


def _genres(item):
    values = (str(g).strip().lower().removesuffix("片") for g in item.get("genres") or [])
    return tuple(dict.fromkeys(ALIASES.get(g, g) for g in values if g))


def _tags(item):
    return frozenset(t.strip().lower() for t in item.get("tags") or []
                     if isinstance(t, str) and t.strip()) - GENERIC


def _number(value):
    try:
        n = float(value)
        return n if math.isfinite(n) else 0
    except (ValueError, TypeError, OverflowError):
        return 0


def _imdb(item, folder):
    """Use only confirmed IMDb votes. No outbound request or per-title API quota."""
    if item.get("imdb_votes"):
        return _number(item.get("imdb_rating")), _number(str(item["imdb_votes"]).replace(",", ""))
    imdb = str(item.get("imdbid") or "")
    if folder and re.fullmatch(r"tt[0-9]{7,12}", imdb):
        try:
            with (folder / (imdb + ".json")).open("rb") as f:
                data = json.loads(f.read(262144))
            if isinstance(data, dict) and data.get("imdbID") == imdb:
                return _number(data.get("imdbRating")), _number(str(data.get("imdbVotes")).replace(",", ""))
        except (OSError, ValueError):
            pass
    return 0, 0


def _credits(item):
    for role, limit in (("Director", 3), ("Actor", 5)):
        people = [p for p in item.get("people") or [] if isinstance(p, dict) and
                  p.get("Type") == role and p.get("Id") and p.get("Name")]
        for person in people[:limit]:
            yield role, str(person["Id"]), str(person["Name"])


@dataclass(frozen=True)
class Film:
    key: str
    genres: tuple
    tags: frozenset
    series: str
    year: int
    age: int
    rating: float
    quality: float
    taste: float
    favorite: bool
    explore: bool
    imdb: float
    votes: float
    credits: frozenset
    person: str
    person_name: str
    person_score: float

    @property
    def primary(self):
        return self.genres[0] if self.genres else ""


def _films(items, history, now):
    profile = Ranking.taste_profile([{"genres": _genres(h)} for h in history])
    regular = {g for g, weight in profile.items() if weight >= .6 and g != "drama"}
    appearances = defaultdict(list)
    for index, movie in enumerate(history[:50]):
        for role, pid, _ in _credits(movie):
            appearances[role, pid].append(max(.2, 1 - index / 60))

    folder = Path(Config().get_config_path()) / "cache" / "omdb"
    if not folder.is_dir():
        folder = None
    result = {}
    for item in items:
        key = str(item["tmdbid"]).strip()
        genres = _genres(item)
        taste, _ = Ranking.taste_score(genres, profile)
        explore = bool(genres and not regular.intersection(genres)
                       and profile.get(genres[0], 0) < .25 and taste < .35)
        created = media_timestamp(item.get("date_created"))
        age = max(0, int((now - created) / 86400)) if created is not None else -1
        credits = list(_credits(item))
        people = []
        for role, pid, name in credits:
            weights = appearances[role, pid]
            if len(weights) >= 2:
                director = role == "Director"
                people.append((sum(weights) + .25 * director, len(weights), pid, name,
                               .12 * sum(weights) + .07 * director))
        _, _, person, name, weight = max(people, default=(0, 0, "", "", 0), key=lambda p: p[:2])
        rating, votes = _imdb(item, folder)
        result[key] = Film(
            key, genres, _tags(item), str(item.get("collection_id") or ""),
            int(_number(item.get("year"))), age, _number(item.get("community_rating")),
            Ranking.quality_score(item), taste, bool(item.get("is_favorite")), explore,
            rating, votes, frozenset(p[1] for p in credits), person, name, weight,
        )
    return result


def _random(day, slot, key):
    digest = hashlib.sha256(f"{day}|{slot}|{key}".encode()).digest()
    return int.from_bytes(digest[:8], "big") / (2 ** 64)


@dataclass(frozen=True)
class Reference:
    key: str
    genres: frozenset
    tags: frozenset


def _references(history):
    unique = {}
    for item in history:
        key = str(item.get("tmdbid") or "").strip()
        if key and key not in unique:
            unique[key] = Reference(key, frozenset(_genres(item)), _tags(item))
        if len(unique) == 10:
            break
    return list(unique.values())


def _match(movie, ref):
    common = ref.genres.intersection(movie.genres)
    tags = ref.tags.intersection(movie.tags)
    if len(common) < 2 or not tags or movie.rating < 7:
        return None
    return common, .32 * len(common) + .13 * min(3, len(tags)) + .30 * movie.quality


def _score(movie, slot, day, offset, refs, decades):
    if not movie.primary or not movie.year:
        return None
    q, t, r = movie.quality, movie.taste, movie.rating
    age = movie.age + offset
    u = _random(day, slot, movie.key)
    if slot == 1 and r >= 6.5 and t > 0:
        return .55 * t + .40 * q + .05 * u + .03 * movie.favorite
    if slot == 2 and r >= 8:
        return .72 * q + .028 * r + .02 * u
    if slot == 3 and movie.age >= 0 and age <= 30:
        return .60 * math.exp(-age / 9) + .28 * q + .12 * u
    if slot == 4 and age >= 365 and r >= 7:
        return .40 * min(1, age / 1460) + .30 * q + .18 * t + .12 * u
    if slot == 5 and movie.explore and r >= 7:
        return .45 * q + .25 * (1 - t) + .30 * u
    if slot == 6 and refs:
        match = _match(movie, refs[0])
        if match:
            return match[1] + .05 * u
    if slot == 7 and movie.person and r >= 6.5:
        return .36 * q + movie.person_score + .05 * t + .12 * u
    if slot == 8 and movie.year <= day.year - 25 and movie.year // 10 not in decades and r >= 7.5:
        return .78 * q + .014 * r + .08 * u
    if slot == 9 and 1000 <= movie.votes < 50000 and movie.imdb >= 7.5:
        return .05 * movie.imdb + .20 * q + .15 * (1 - movie.votes / 50000) + .15 * u
    if slot == 10 and r >= 6.5:
        return u
    return None


def _fits(movie, others):
    return (not movie.series or all(m.series != movie.series for m in others)) and (
        not movie.primary or sum(m.primary == movie.primary for m in others) < 2
    )


def _draw(films, refs, day, offset, previous):
    """Reserve a similarity pick first so other slots don't exhaust its smaller pool."""
    today = day.toordinal()
    recent = [d for d in previous if 0 < today - d["day"] <= WEEK]
    last = {k: d["day"] for d in recent for k in d["ids"] + d.get("extras", [])}
    week = [d for d in recent if today - d["day"] < WEEK]
    yesterday = recent[-1] if recent and recent[-1]["day"] == today - 1 else {}
    previous_people = {p for k in yesterday.get("ids", []) if k in films for p in films[k].credits}
    featured = {d["person"] for d in week if d["person"]}
    headliners = [films[d["ids"][0]] for d in week if d["ids"][0] in films]
    previous_first = films.get(yesterday["ids"][0]) if yesterday else None
    first_tags = Counter(g for f in headliners for g in f.genres)
    prior_credits = {p for d in week if d["ids"][6] in films for p in films[d["ids"][6]].credits}
    decades = {films[d["ids"][7]].year // 10 for d in week if d["ids"][7] in films}

    picked = {}
    person = ""
    reasons = ["片库精选"] * 10

    def eligible(f, slot):
        if f.key in last or any(f.key == m.key for m in picked.values()) or not _fits(f, picked.values()):
            return False
        if yesterday.get("person") in f.credits or person in f.credits:
            return False
        if slot == 1:
            return (not any(h.primary == f.primary for h in headliners)
                    and not (previous_first and set(previous_first.genres).intersection(f.genres))
                    and all(first_tags[g] < 2 for g in f.genres))
        if slot == 7:
            return (f.person not in previous_people and f.person not in prior_credits
                    and not featured.intersection(f.credits)
                    and not any(f.person in other.credits for other in picked.values()))
        return True

    for slot in (1, 6, 2, 3, 4, 5, 7, 8, 9, 10):
        best = None
        best_score = -1
        for f in films.values():
            score = _score(f, slot, day, offset, refs, decades)
            if score is not None and score > best_score and eligible(f, slot):
                best, best_score = f, score
        if best:
            picked[slot] = best
            reasons[slot - 1] = SLOTS[slot - 1]
            if slot == 7:
                person = best.person
                reasons[6] = "熟悉的影人 · " + best.person_name

    # A small library can run out of a genre or of unseen movies. Relax variety
    # before the cooldown, never eligibility. Do not claim a missing signal.
    for slot in range(1, 11):
        if slot in picked or len(picked) == len(films):
            continue

        def fallback(f):
            floor = {6: 7, 9: 7.5}.get(slot, 6.5)
            return (last.get(f.key, 0), not _fits(f, picked.values()),
                    person in f.credits or yesterday.get("person") in f.credits,
                    f.rating < floor,
                    -(.55 * f.quality + .45 * _random(day, slot, f.key)))

        taken = {f.key for f in picked.values()}
        picked[slot] = min((f for f in films.values() if f.key not in taken), key=fallback)

    return {"day": today, "ids": [picked[s].key if s in picked else "" for s in range(1, 11)],
            "person": person, "reasons": reasons, "ref": ""}


@dataclass(frozen=True)
class Match:
    film: Film
    ref: str
    genres: frozenset
    score: float


def _similar_options(films, refs, week, previous):
    reserved = {k for d in week for j, k in enumerate(d["ids"]) if j != 5}
    last = {k: d["day"] for d in previous for k in d["ids"] + d.get("extras", [])}
    matches = []
    for f in films.values():
        if f.key in reserved or not f.year or not f.primary:
            continue
        for index, ref in enumerate(refs):
            hit = _match(f, ref)
            if hit:
                matches.append((f, index, hit[0], hit[1]))

    for n, entry in enumerate(week):
        today = entry["day"]
        day = date.fromordinal(today)
        others = [films[k] for j, k in enumerate(entry["ids"]) if j != 5 and k]
        protected = {d["person"] for d in previous + week if abs(d["day"] - today) <= 1}
        groups = defaultdict(list)
        for f, index, genres, value in matches:
            if today - last.get(f.key, 0) <= WEEK or protected.intersection(f.credits) or not _fits(f, others):
                continue
            score = value + .05 * _random(day, 6, f.key) - .012 * index - .009 * abs(index - n)
            groups[index].append(Match(f, refs[index].key, genres, score))
        # Limit work independently of the size of the library. Keep alternatives
        # for each reference even if one very popular genre dominates the scores.
        yield [m for group in groups.values()
               for m in sorted(group, key=lambda m: -m.score)[:8]]


def _rotate(films, refs, week, previous):
    """Bounded beam search, maximizing filled days before comparing match quality."""
    if not refs:
        return
    paths = [(0, 0, ())]
    for n, options in enumerate(_similar_options(films, refs, week, previous)):
        next_paths = []
        used_recent = {d["ref"] for d in previous if week[n]["day"] - d["day"] < WEEK}
        prior_genres = {g for d in previous if week[n]["day"] - d["day"] == 1
                        for g in d.get("matched", [])}
        for filled, score, path in paths:
            selected = [m for m in path if m]
            used = used_recent | {m.ref for m in selected}
            chosen = {m.film.key for m in selected}
            pairs = {m.genres for m in selected}
            counts = Counter(g for m in selected for g in m.genres)
            primaries = Counter(m.film.primary for m in selected)
            yesterday = path[-1] if path else None
            for m in options:
                if m.ref in used or m.film.key in chosen or m.genres in pairs:
                    continue
                if m.genres.intersection(yesterday.genres if yesterday else prior_genres):
                    continue
                if primaries[m.film.primary] >= 2 or any(counts[g] >= 3 for g in m.genres):
                    continue
                penalty = .08 * primaries[m.film.primary] + .09 * sum(counts[g] for g in m.genres)
                if yesterday:
                    penalty += .12 * len(set(m.film.genres).intersection(yesterday.film.genres))
                # Start with the latest completed title when it has a suitable match.
                bonus = 2 if not n and m.ref == refs[0].key else 0
                next_paths.append((filled + 1, score + m.score + bonus - penalty, path + (m,)))
            next_paths.append((filled, score, path + (None,)))
        paths = sorted(next_paths, key=lambda p: p[:2], reverse=True)[:128]

    schedule = paths[0][2]
    # Assign in calendar order. A later match must not steal the only pick
    # outside today's cooldown while more titles become eligible tomorrow.
    used = {k for d in week for j, k in enumerate(d["ids"]) if j != 5}
    planned = {m.film.key for m in schedule if m}
    for entry, match in zip(week, schedule):
        if match and match.film.key not in used:
            entry["ids"][5] = match.film.key
            entry["ref"] = match.ref
            entry["matched"] = sorted(match.genres)
            entry["reasons"][5] = SLOTS[5]
        else:
            entry["reasons"][5] = "片库精选"
            if entry["ids"][5] in used:
                # A provisional pick may have moved to a better reference day.
                others = [films[k] for j, k in enumerate(entry["ids"]) if k and j != 5]
                recent = {k for d in previous if entry["day"] - d["day"] <= WEEK
                          for k in d["ids"] + d.get("extras", [])}
                protected = {d["person"] for d in previous + week if abs(d["day"] - entry["day"]) <= 1}
                replacement = max((f for f in films.values() if f.key not in used),
                                  key=lambda f: (f.key not in recent, f.key not in planned, _fits(f, others),
                                                 not protected.intersection(f.credits),
                                                 f.rating >= 7, f.quality), default=None)
                if replacement:
                    entry["ids"][5] = replacement.key
        used.add(entry["ids"][5])


def plan_week(items, history, now, previous):
    start = date.fromtimestamp(now)
    films = _films(items, history, now)
    refs = _references(history)
    week = []
    for offset in range(WEEK):
        week.append(_draw(films, refs, start + timedelta(days=offset), offset, previous + week))
    _rotate(films, refs, week, previous)
    return week
