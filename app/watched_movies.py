"""Personal movie completions. Never turn a media library's watch history into new events."""
import json
import re
import time
from dataclasses import dataclass

from sqlalchemy.orm import Session

from app.activity import ActivityLog, Task, optional
from app.db.models import MovieWatchSetting, ViewingProfile
from app.media.library_recommendation import media_timestamp
from app.mediaserver import MediaServer
from app.mobile_playback import _viewer_id
from app.viewing_profiles import ViewingProfiles


@dataclass(frozen=True)
class Binding:
    account: str
    user: str
    owner: str
    since: float


def _profile(profiles, db, account):
    if account and profiles.kind in ("jellyfin", "emby"):
        row = db.get(ViewingProfile, (account, profiles.server))
        if row and row.ENABLED and row.MEDIA_USER:
            return row


def _owner(profiles, row):
    # Private even from other users with admin, download or shared subscription access.
    return "watched:" + profiles.row_revision(row.ACCOUNT, row)


def inbox_owner(db, account):
    profiles = ViewingProfiles()
    row = _profile(profiles, db, account)
    return _owner(profiles, row) if row else None


def preferences(store, account, enabled=None):
    profiles = ViewingProfiles()
    with (store.writer() if enabled is not None else Session(store.engine)) as db:
        row = _profile(profiles, db, account)
        if not row:
            if enabled:
                raise ValueError("请先绑定并启用观看账号")
            return {"bound": False, "enabled": False}
        setting = db.get(MovieWatchSetting, (account, profiles.server))
        active = bool(setting and setting.REVISION == row.REVISION and setting.SINCE is not None)
        if enabled is not None and enabled != active:
            if not setting:
                setting = MovieWatchSetting(ACCOUNT=account, SERVER=profiles.server)
                db.add(setting)
            setting.REVISION = row.REVISION
            setting.SINCE = time.time() if enabled else None
            active = enabled
        return {"bound": True, "enabled": active}


def _bindings(store, profiles):
    with Session(store.engine) as db:
        rows = db.query(ViewingProfile, MovieWatchSetting.SINCE).join(MovieWatchSetting, (
            (ViewingProfile.ACCOUNT == MovieWatchSetting.ACCOUNT)
            & (ViewingProfile.SERVER == MovieWatchSetting.SERVER)
            & (ViewingProfile.REVISION == MovieWatchSetting.REVISION)
        )).filter(ViewingProfile.SERVER == profiles.server, ViewingProfile.ENABLED == 1,
                  MovieWatchSetting.SINCE.isnot(None))
        return {_viewer_id(profiles.kind, row.MEDIA_USER): Binding(
            row.ACCOUNT, row.MEDIA_USER, _owner(profiles, row), since) for row, since in rows}


def _identifier(value, pattern=r"[1-9][0-9]{0,15}"):
    value = str(value or "")
    return value if re.fullmatch(pattern, value) else ""


def _movie(item, kind, item_id):
    providers = {key.lower(): value for key, value in (item.get("ProviderIds") or {}).items()}
    image = f"/mediaserver/image?item_id={item_id}&image_type="
    ticks = item.get("RunTimeTicks")
    minutes = round(ticks / 600_000_000) if type(ticks) is int and ticks > 0 else None
    return dict(type="MOV", subscription=False, title=item.get("Name") or "未识别电影",
                original_title=item.get("OriginalTitle") or "", year=str(item.get("ProductionYear") or ""),
                tmdbid=_identifier(providers.get("tmdb")), imdb_id=_identifier(providers.get("imdb"), r"tt[0-9]{7,12}"),
                douban_id=_identifier(providers.get("douban")), runtime_minutes=minutes,
                media_server=kind, item_id=item_id, image=image + "Primary", backdrop=image + "Backdrop")


@optional
def _viewer_movie(media, kind, binding, item_id):
    if not _identifier(item_id, r"[A-Za-z0-9-]{1,128}"):
        return None
    item = media.server.viewer_movie(binding.user, item_id)
    if item and item.get("Type") == "Movie" and _viewer_id(kind, item.get("Id")) == item_id:
        return item


@optional
def _confirm(store, profiles, binding, item_id, finished):
    if finished <= binding.since:
        return False
    media = MediaServer()
    if media.get_type().value.lower() != profiles.kind:
        return False
    item = _viewer_movie(media, profiles.kind, binding, item_id)
    if not item:
        return False
    user = item.get("UserData") or {}
    played = media_timestamp(user.get("LastPlayedDate"))
    if (user.get("Played") is not True or (profiles.kind == "emby" and user.get("PlaybackPositionTicks") != 0)
            or not played or played <= binding.since or played > min(finished, time.time()) + 60):
        return False
    # The webhook and the session monitor can both see the same stop. The server's
    # saved play timestamp survives restarts and changes on a real rewatch.
    key = f"watched:{item_id}:{played}"
    fields = _movie(item, profiles.kind, item_id)
    with store.writer() as db:
        row = _profile(profiles, db, binding.account)
        setting = db.get(MovieWatchSetting, (binding.account, profiles.server))
        if (not row or _owner(profiles, row) != binding.owner or row.MEDIA_USER != binding.user
                or not setting or setting.SINCE != binding.since or setting.REVISION != row.REVISION):
            return False
        if not db.query(Task.id).filter_by(owner=binding.owner, source=key).first():
            task = Task(owner=binding.owner, created=int(finished), source=key,
                        media=json.dumps(fields, ensure_ascii=False))
            db.add(task)
            db.flush()
            store.append(db, task, "watched", profiles.kind.capitalize(), at=int(finished))
    return True


@optional
def playback_stopped(kind, message):
    profiles = ViewingProfiles()
    if profiles.kind != kind:
        return
    if kind == "jellyfin":
        if message.get("ItemType") != "Movie":
            return
        user, item = message.get("UserId"), message.get("ItemId")
        completed = message.get("PlayedToCompletion")
        stamp = message.get("UtcTimestamp")
        if stamp and re.fullmatch(r"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?", str(stamp)):
            stamp += "Z"
        stamp = stamp or message.get("Timestamp")
    else:
        movie = message.get("Item") or {}
        if movie.get("Type") != "Movie":
            return
        user, item = (message.get("User") or {}).get("Id"), movie.get("Id")
        completed = (message.get("PlaybackInfo") or {}).get("PlayedToCompletion")
        stamp = message.get("Date")
    finished = media_timestamp(stamp)
    if not (completed is True or str(completed).lower() == "true") or not finished or finished > time.time() + 60:
        return
    store = ActivityLog()
    binding = _bindings(store, profiles).get(_viewer_id(kind, user))
    if binding and item:
        _confirm(store, profiles, binding, _viewer_id(kind, str(item)), finished)


@dataclass
class Observation:
    last_seen: float
    already_played: bool = False


# Only retain in-flight candidates, keyed by consent interval as well as viewer.
_pending = {}


@optional
def monitor_watched():
    store, profiles = ActivityLog(), ViewingProfiles()
    bindings = _bindings(store, profiles)
    if not bindings or profiles.kind not in ("jellyfin", "emby"):
        _pending.clear()
        return
    media = MediaServer()
    if media.get_type().value.lower() != profiles.kind:
        return
    sessions = media.server.get_playing_sessions(strict=True)
    now = time.time()
    playing = set()
    candidates = set()
    for session in sessions:
        binding = bindings.get(_viewer_id(profiles.kind, session.get("UserId")))
        movie = session.get("NowPlayingItem") or {}
        if not binding or movie.get("Type") != "Movie" or not movie.get("Id"):
            continue
        key = binding, _viewer_id(profiles.kind, str(movie["Id"]))
        playing.add(key)
        if profiles.kind == "jellyfin":
            candidates.add(key)
            continue
        duration = movie.get("RunTimeTicks")
        position = (session.get("PlayState") or {}).get("PositionTicks")
        # Keep Emby's existing near-end candidate filter.
        if type(duration) is int and type(position) is int and 0 < duration * .8 <= position <= duration:
            candidates.add(key)
    for key in candidates:
        if key in _pending:
            _pending[key].last_seen = now
            continue
        observation = Observation(now)
        if profiles.kind == "jellyfin":
            # Only a change from unplayed to played proves a new completion
            # when polling. A rewatch needs Jellyfin's PlayedToCompletion event.
            item = _viewer_movie(media, profiles.kind, *key)
            played = ((item or {}).get("UserData") or {}).get("Played")
            if type(played) is not bool:
                continue
            observation.already_played = played
        _pending[key] = observation
    for key in playing - candidates:
        _pending.pop(key, None)
    for key, observation in list(_pending.items()):
        binding, item_id = key
        if binding not in bindings.values() or now - observation.last_seen > 120:
            del _pending[key]
        elif key not in playing and (observation.already_played or _confirm(store, profiles, binding, item_id, now)):
            del _pending[key]
