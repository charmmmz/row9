"""Account-scoped release preferences shared by search, subscriptions and RSS."""
import json
import re
from dataclasses import dataclass

from app.db.models import SYSTEMDICT
from app.search_audio import get_search_audio_tags
from app.subscription_filters import normalize_filter_values
from app.subscription_selection import MIN_SUBSCRIPTION_SEEDS
from app.version_specs import resolution_hint

KIND = "row9-release-preferences"
# Match a channel layout next to its own codec. DDP 2.0 + AAC 5.1 is not DD+ 5.1.
_DD51 = re.compile(
    r"(?<![a-z0-9])(?:DD\+|DDP(?:LUS)?|E[ ._-]?AC[ ._-]?3|DOLBY[ ._-]+DIGITAL[ ._-]+PLUS)"
    r"[ ._-]*5[ ._]1(?!\d|[.]\d)", re.I)
_EXTENSION = re.compile(r"\.(?:mkv|mp4|m4v|avi|ts|m2ts|torrent)$", re.I)


@dataclass(frozen=True)
class ReleasePreference:
    four_k_atmos: bool = False
    groups: tuple[str, ...] = ()

    def as_dict(self):
        return {"fourKAtmos": self.four_k_atmos, "groups": list(self.groups)}

    @classmethod
    def parse(cls, data):
        if (not isinstance(data, dict) or set(data) != {"fourKAtmos", "groups"}
                or type(data["fourKAtmos"]) is not bool or not isinstance(data["groups"], list)
                or len(data["groups"]) > 10):
            raise ValueError("请核对选源偏好，最多可填 10 个发布组")
        groups = {}
        for group in data["groups"]:
            if not isinstance(group, str) or not re.fullmatch(r"[\w][\w.+ -]{0,39}", group.strip()):
                raise ValueError("发布组名称限 40 个字符，可用文字、数字、空格和 . + - _")
            groups.setdefault(group.strip().casefold(), group.strip())
        return cls(data["fourKAtmos"], tuple(groups.values()))

    def for_subscription(self, row):
        # Keep deliberate per-title exceptions and independently configured wish rules intact.
        if (row.WISH_RULE or row.FILTER_PIX not in (None, "", "4k")
                or normalize_filter_values(row.FILTER_AUDIO) not in ([], ["Atmos"])):
            return ReleasePreference(groups=self.groups)
        return self

    def group_priority(self, name, parsed=None):
        """Prefer complete literal group names. Never treat user input as a regex."""
        known = {part.strip().casefold() for part in str(parsed or "").split("@") if part}
        title = _EXTENSION.sub("", name or "").strip()
        for i, group in enumerate(self.groups):
            if group.casefold() in known or re.search(
                    r"(?<=[-@\[【￡])" + re.escape(group) + r"(?=$|[\]】@]|\s*[\[(])", title, re.I):
                return len(self.groups) - i
        return 0

    def tier(self, name, resolution, tags):
        if not self.four_k_atmos:
            return 0
        if (resolution_hint(resolution or "") or resolution_hint(name)) != "2160p":
            return 0
        if any("Atmos" in tag for tag in tags):
            return 2
        return 1 if _DD51.search(name) else 0

    def item_tier(self, item):
        if not self.four_k_atmos:
            return 0
        name = item.org_string or ""
        return self.tier(name, item.resource_pix, get_search_audio_tags(name, item.get_audio_encode_string()))

    def search_priority(self, row):
        # Browsing still exposes all candidates. Only viable ones get a recommendation.
        result = {"group": self.group_priority(row["torrent_name"], row.get("releasegroup"))}
        if self.four_k_atmos:
            available = row["available"] and (row["seeders"] or 0) >= MIN_SUBSCRIPTION_SEEDS
            result["tier"] = self.tier(row["torrent_name"], row["specs"]["res"], row["audio_tags"]) if available else 0
        return result


def preference_rows(db, owner):
    return db.query(SYSTEMDICT).filter_by(TYPE=KIND, KEY=owner)


def preference_for(db, owner):
    if not owner:
        return None
    entry = preference_rows(db, owner).first()
    if entry:
        try:
            return ReleasePreference.parse(json.loads(entry.VALUE))
        except (TypeError, ValueError):
            return None
    return None


def save_preference(db, owner, preference):
    value = json.dumps(preference.as_dict(), ensure_ascii=False)
    if not preference_rows(db, owner).update({"VALUE": value}):
        db.add(SYSTEMDICT(TYPE=KIND, KEY=owner, VALUE=value))
