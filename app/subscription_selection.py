"""Per-subscription ordering for releases that already passed the filters."""
import json
import re
from dataclasses import dataclass
from datetime import date

from app.search_audio import get_search_audio_tags
from app.version_specs import release_specs

WEIGHTS = (5, 10, 15, 20)
DEFAULT_WEIGHT = 15
MIN_SUBSCRIPTION_SEEDS = 5
SPLIT_SEASON = re.compile(r"\b(?:part|pt|vol(?:ume)?)[ ._-]*(?:\d+|[ivx]+)\b|[上下]半季", re.I)


def season_finished(info, season, total):
    """Require evidence of a finished season, not merely a known episode count."""
    if not info or not season or total < 2:
        return False
    try:
        # TMDB returns both dicts and its dictionary-like AsObj instances.
        seasons = info.get("seasons") or []
        if not any(s.get("season_number") == season and s.get("episode_count") == total for s in seasons):
            return False
        last = info.get("last_episode_to_air") or {}
        upcoming = info.get("next_episode_to_air") or {}
        if upcoming.get("season_number") == season:
            return False
        if date.fromisoformat(last.get("air_date") or "") > date.today():
            return False
        if last.get("season_number") > season:
            return True
        if last.get("season_number") != season or last.get("episode_number") != total:
            return False
        return (last.get("episode_type") == "finale" or info.get("status") in ("Ended", "Canceled")
                or (upcoming.get("season_number") or 0) > season)
    except (AttributeError, TypeError, ValueError):
        return False


@dataclass(frozen=True)
class SeasonPack:
    tmdb_id: int | str
    season: int
    total: int

    @classmethod
    def from_needs(cls, needs):
        # Exact subscriptions are processed one season at a time. Recheck the
        # remaining range because a quality fallback may already be filling gaps.
        if needs and len(needs) == 1:
            mid, rows = next(iter(needs.items()))
            if rows and len(rows) == 1 and rows[0].get("prefer_pack") and not rows[0].get("episodes"):
                return cls(mid, rows[0]["season"], rows[0]["total_episodes"])
        return None

    def covers(self, episodes):
        return set(episodes) == set(range(1, self.total + 1))

    def matches(self, item):
        if item.tmdb_id != self.tmdb_id or item.get_season_list() != [self.season]:
            return False
        episodes = item.get_episode_list()
        if episodes:
            return self.covers(episodes)
        # The title parser defaults an unspecified season to S01. Neither that
        # default nor an explicitly split season is evidence of a whole pack.
        return getattr(item, "begin_season", self.season) is not None and not SPLIT_SEASON.search(item.org_string or "")


def valid_selection(value):
    if not isinstance(value, dict):
        return False
    if value.get("mode") == "score":
        return (set(value) == {"mode", "weight"} and type(value["weight"]) is int
                and value["weight"] in WEIGHTS)
    return set(value) == {"mode"} and value["mode"] in ("seeder", "site")


def stored_selection(raw):
    if raw:
        try:
            value = json.loads(raw)
            if valid_selection(value):
                return value
        except (ValueError, TypeError):
            pass
    return None


# Same relative rates and rounding as Web evaluate() and iOS RecommendationScore.
_AUDIO = {"TrueHD Atmos": 40, "DTS:X": 40, "TrueHD": 36, "DTS-HD MA": 34, "PCM": 34, "FLAC": 34,
          "DTS-HD": 31, "DD+ Atmos": 30, "DTS": 25, "DD+": 23, "Dolby Digital": 20, "AAC": 18}
_RES = {"4320p": 24, "2160p": 24, "1080p": 14, "1080i": 12, "720p": 9, "576p": 5, "480p": 4}
_HDR = {"DV": 16, "HDR10+": 14, "HDR10": 13, "HDR": 11, "HLG": 11, "SDR": 7}
_SOURCE = {"UHD Remux": 15, "Remux": 13, "UHD Blu-ray": 12, "Blu-ray": 11, "WEB-DL": 9,
           "WEB": 8, "BDRip": 8, "WEBRip": 7, "HDTV": 5, "DVD": 4}


def _points(rate, maximum, limit):
    # Positive halves round up in both clients, unlike Python's round().
    return (rate * limit + maximum // 2) // maximum


def priority_number(value):
    try:
        return int(value)
    except (ValueError, TypeError, OverflowError):
        return -1


def reported_seeds(site, seeds):
    # Jackett's Magnet Cat definition supplies a constant, not a swarm count.
    if re.sub(r"[\s_-]", "", str(site or "")).casefold() == "magnetcat":
        return None
    count = priority_number(seeds)
    return count if count >= 0 else None


def subscription_candidate(item):
    """Apply a floor before ranking, including when there is just one match."""
    count = reported_seeds(getattr(item, "site", None), getattr(item, "seeders", None))
    return count is not None and count >= MIN_SUBSCRIPTION_SEEDS


def score_release(item, weight=DEFAULT_WEIGHT):
    """Use release claims only. Unknown fields earn no points and tracks never stack."""
    tags = get_search_audio_tags(item.org_string, item.get_audio_encode_string())
    specs = release_specs(dict(torrent_name=item.org_string, respix=item.resource_pix,
                               restype=item.resource_type, reseffect=item.resource_effect, audio_tags=tags))
    hdr = specs["hdr"]
    n = reported_seeds(getattr(item, "site", None), item.seeders) or 0
    seeds = 5 if n >= 50 else 4 if n >= 20 else 2 if n >= 5 else 1 if n else 0
    return (_points(max((_AUDIO.get(tag, 0) for tag in tags), default=0), 40, 35)
            + _points(_RES.get(specs["res"], 0), 24, 25)
            + _points(_HDR.get("DV" if hdr.startswith("DV") else hdr, 0), 16, 15)
            + _points(_SOURCE.get(specs["source"], 0), 15, 25 - weight)
            + _points(seeds, 5, weight))
