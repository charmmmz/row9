"""Account-wide display preferences shared by Web and companion clients."""
import json
import time
from functools import wraps

from flask import g
from sqlalchemy.dialects.sqlite import insert
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

import log
from app.db.models import DiscoveryOption
from app.media.tmdb_locale import server_language, using_language
from app.media.upnext import UP_NEXT_DEFAULT_REGION, UP_NEXT_REGIONS
from app.viewing_profiles import ViewingProfiles
from web.security import account_key

LANGUAGES = ("zh-CN", "zh-TW", "en-US", "ja-JP")
TMDB_OPTIONS = {"region": UP_NEXT_REGIONS, "language": ("inherit", *LANGUAGES)}


def put_option(db, owner, scope, item, value):
    table = DiscoveryOption
    fields = {"UPDATED": time.time_ns(), "VALUE": json.dumps(value, ensure_ascii=False)}
    db.execute(insert(table).values(ACCOUNT=owner, SCOPE=scope, ITEM=item, **fields).on_conflict_do_update(
        index_elements=[table.ACCOUNT, table.SCOPE, table.ITEM], set_=fields))


def tmdb_preferences():
    try:
        return tmdb_settings()
    except SQLAlchemyError as error:
        # Failure of the optional preferences store must not block login or catalog reads.
        log.warn(f"【TMDB】暂时无法读取账号偏好：{type(error).__name__}")
        return None


def tmdb_settings(changes=None):
    """Use independent keys so two devices can safely edit different fields."""
    owner = account_key()
    with Session(ViewingProfiles().engine) as db, db.begin():
        if owner:
            for key, value in (changes or {}).items():
                put_option(db, owner, "account", "tmdb." + key, value)
        return read_tmdb_settings(db, owner)


def read_tmdb_settings(db, owner):
    result = dict(region=UP_NEXT_DEFAULT_REGION, language="inherit", serverLanguage=server_language())
    if not owner:
        return result
    rows = db.query(DiscoveryOption.ITEM, DiscoveryOption.VALUE).filter_by(
        ACCOUNT=owner, SCOPE="account").filter(DiscoveryOption.ITEM.in_(("tmdb.language", "tmdb.region")))
    for item, raw in rows:
        key = item.split(".")[1]
        try:
            value = json.loads(raw)
        except ValueError:
            continue
        if value in TMDB_OPTIONS[key]:
            result[key] = value
    return result


def active_languages():
    with Session(ViewingProfiles().engine) as db:
        values = db.query(DiscoveryOption.VALUE).filter_by(SCOPE="account", ITEM="tmdb.language").distinct()
        stored = {row[0] for row in values}
        return {lang for lang in LANGUAGES if json.dumps(lang) in stored}


def localized(view):
    @wraps(view)
    def read(*args, **kwargs):
        prefs = tmdb_preferences() or {}
        g.tmdb_region = prefs.get("region", UP_NEXT_DEFAULT_REGION)
        lang = prefs.get("language")
        with using_language(prefs.get("serverLanguage") if lang == "inherit" else lang):
            return view(*args, **kwargs)
    return read
