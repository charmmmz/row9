"""Personal defaults for manual subtitle selection. Samples are never read from disk."""
import json
import re
from pathlib import PurePosixPath

from flask import request
from sqlalchemy.orm import Session

from app.db.models import DiscoveryOption
from app.subtitle import subtitle_language_tag
from app.subtitle_candidates import _EPISODE, _episode_matches, describe
from app.viewing_profiles import ViewingProfiles
from web.security import account_key

DEFAULT = {"language": "all", "duplicate": "copy"}
LANGUAGE = {".zh-CN": "简体中文", ".zh-TW": "繁体中文", ".eng": "英语"}


def _valid(value):
    return (set(value) == set(DEFAULT) and value["language"] in ("all", "zh-CN", "zh-TW", "en")
            and value["duplicate"] in ("copy", "skip", "ask"))


def _sample(data):
    if set(data) != {"video", "subtitle"} or not all(
        isinstance(v, str) and v.strip() and len(v) <= 250 and not re.search(r"[\\/?\x00-\x1f]", v)
        for v in data.values()
    ):
        return {"msg": "请仅输入视频和字幕的文件名，不包含目录或链接"}, 400
    video, subtitle = data["video"].strip(), data["subtitle"].strip()
    sample = describe({"name": subtitle}, video)
    target = describe({"name": video}, video)
    episodes = {f"S{int(a or b):02}E{int(n):02}" for a, b, n in _EPISODE.findall(video)}
    episode_ok = (len(episodes) == 1 and _episode_matches(subtitle, next(iter(episodes)))
                  if episodes else not _EPISODE.search(subtitle))
    # Report only filename clues. No ranking or automatic selection is made from this preview.
    return {
        "video": target["release"], "subtitle": sample["release"], "language": LANGUAGE.get(
            subtitle_language_tag(subtitle), "语言未知"),
        "format": PurePosixPath(subtitle).suffix.lstrip(".").upper(), "episode_ok": episode_ok,
        "source_ok": sample["match"], "video_rate": target["rate"], "subtitle_rate": sample["rate"],
    }


def register(ui, access, put):
    @ui.route("/api/web/library/subtitle-preferences", methods=["GET", "POST"])
    @access("我的媒体库", mobile="library/subtitle-preferences")
    def personal_subtitles():
        owner = account_key()
        if not owner:
            return {"msg": "请先登录个人账号"}, 401
        with Session(ViewingProfiles().engine) as db, db.begin():
            if request.method == "POST":
                if not _valid(request.json):
                    return {"msg": "请选择有效的首选语言与同名处理方式"}, 400
                put(db, owner, "account", "subtitle-preferences", request.json)
                return request.json
            option = db.get(DiscoveryOption, (owner, "account", "subtitle-preferences"))
            return json.loads(option.VALUE) if option else DEFAULT

    @ui.post("/api/web/library/subtitle-preferences/match")
    @access("我的媒体库")
    def subtitle_match_sample():
        return _sample(request.json)
