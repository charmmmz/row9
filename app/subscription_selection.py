"""Per-subscription ordering for releases that already passed the filters."""
import json

from app.search_audio import get_search_audio_tags
from app.version_specs import release_specs

WEIGHTS = (5, 10, 15, 20)
DEFAULT_WEIGHT = 15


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


def score_release(item, weight=DEFAULT_WEIGHT):
    """Use release claims only. Unknown fields earn no points and tracks never stack."""
    tags = get_search_audio_tags(item.org_string, item.get_audio_encode_string())
    specs = release_specs(dict(torrent_name=item.org_string, respix=item.resource_pix,
                               restype=item.resource_type, reseffect=item.resource_effect, audio_tags=tags))
    hdr = specs["hdr"]
    n = max(priority_number(item.seeders), 0)
    seeds = 5 if n >= 50 else 4 if n >= 20 else 2 if n >= 5 else 1 if n else 0
    return (_points(max((_AUDIO.get(tag, 0) for tag in tags), default=0), 40, 35)
            + _points(_RES.get(specs["res"], 0), 24, 25)
            + _points(_HDR.get("DV" if hdr.startswith("DV") else hdr, 0), 16, 15)
            + _points(_SOURCE.get(specs["source"], 0), 15, 25 - weight)
            + _points(seeds, 5, weight))
