# coding: utf-8
from uuid import uuid4

from sqlalchemy import Column, Float, Index, Integer, Text, text, Sequence, UniqueConstraint
from sqlalchemy.ext.declarative import declarative_base

Base = declarative_base()
BaseMedia = declarative_base()


class CONFIGFILTERGROUP(Base):
    __tablename__ = 'CONFIG_FILTER_GROUP'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    GROUP_NAME = Column(Text)
    IS_DEFAULT = Column(Text)
    NOTE = Column(Text)


class CONFIGFILTERRULES(Base):
    __tablename__ = 'CONFIG_FILTER_RULES'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    GROUP_ID = Column(Text, index=True)
    ROLE_NAME = Column(Text)
    PRIORITY = Column(Text)
    INCLUDE = Column(Text)
    EXCLUDE = Column(Text)
    SIZE_LIMIT = Column(Text)
    NOTE = Column(Text)


class CONFIGRSSPARSER(Base):
    __tablename__ = 'CONFIG_RSS_PARSER'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text, index=True)
    TYPE = Column(Text)
    FORMAT = Column(Text)
    PARAMS = Column(Text)
    NOTE = Column(Text)
    SYSDEF = Column(Text)


class CONFIGSITE(Base):
    __tablename__ = 'CONFIG_SITE'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text)
    PRI = Column(Text)
    RSSURL = Column(Text)
    SIGNURL = Column(Text)
    COOKIE = Column(Text)
    INCLUDE = Column(Text)
    EXCLUDE = Column(Text)
    SIZE = Column(Text)
    NOTE = Column(Text)


class CONFIGSYNCPATHS(Base):
    __tablename__ = 'CONFIG_SYNC_PATHS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SOURCE = Column(Text)
    DEST = Column(Text)
    UNKNOWN = Column(Text)
    MODE = Column(Text)
    RENAME = Column(Integer)
    ENABLED = Column(Integer)
    NOTE = Column(Text)


class ApiSession(Base):
    __tablename__ = 'API_SESSIONS'

    DIGEST = Column(Text, primary_key=True)
    EXPIRES_AT = Column(Integer, nullable=False, index=True)


class MobileSession(Base):
    __tablename__ = 'MOBILE_SESSIONS'

    ID = Column(Text, primary_key=True)
    USERNAME = Column(Text, nullable=False)
    ACCESS_DIGEST = Column(Text, nullable=False)
    ACCESS_EXPIRES_AT = Column(Integer, nullable=False)
    REFRESH_DIGEST = Column(Text)
    EXPIRES_AT = Column(Integer, nullable=False, index=True)


class TVLoginGrant(Base):
    __tablename__ = 'TV_LOGIN_GRANTS'

    SESSION_ID = Column(Text, primary_key=True)
    DIGEST = Column(Text, nullable=False, unique=True)
    BINDING = Column(Text, nullable=False)
    REMEMBER = Column(Integer, nullable=False)
    EXPIRES_AT = Column(Integer, nullable=False, index=True)


class CONFIGUSERS(Base):
    __tablename__ = 'CONFIG_USERS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text, index=True)
    PASSWORD = Column(Text)
    PRIS = Column(Text)
    # SQLite may reuse the numeric ID of a deleted account.
    ACCOUNT_KEY = Column(Text, default=lambda: uuid4().hex)


class ViewingProfile(Base):
    __tablename__ = 'VIEWING_PROFILE'
    __table_args__ = (UniqueConstraint('SERVER', 'MEDIA_USER'),)

    ACCOUNT = Column(Text, primary_key=True)
    SERVER = Column(Text, primary_key=True)
    MEDIA_USER = Column(Text, nullable=False)
    ENABLED = Column(Integer, nullable=False, default=1)
    REVISION = Column(Text, nullable=False, default=lambda: uuid4().hex)


class MovieWatchSetting(Base):
    """A new viewing profile needs its own opt-in, even on the same server."""
    __tablename__ = "MOVIE_WATCH_SETTING"

    ACCOUNT = Column(Text, primary_key=True)
    SERVER = Column(Text, primary_key=True)
    REVISION = Column(Text, nullable=False)
    SINCE = Column(Float)


class WebHome(Base):
    __tablename__ = 'WEB_HOME'

    ACCOUNT = Column(Text, primary_key=True)
    DESTINATION = Column(Text, nullable=False)


class ResourceTitlePreference(Base):
    __tablename__ = 'RESOURCE_TITLE_PREFERENCE'

    ACCOUNT = Column(Text, primary_key=True)
    LAYOUT = Column(Text, primary_key=True)
    MODE = Column(Text, nullable=False)


class ResourceScorePreference(Base):
    __tablename__ = 'RESOURCE_SCORE_PREFERENCE'

    ACCOUNT = Column(Text, primary_key=True)
    SEED_WEIGHT = Column(Integer, nullable=False, default=15)
    PROFILE = Column(Text)


class CONFIGUSERRSS(Base):
    __tablename__ = 'CONFIG_USER_RSS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text, index=True)
    ADDRESS = Column(Text)
    PARSER = Column(Text)
    INTERVAL = Column(Text)
    USES = Column(Text)
    INCLUDE = Column(Text)
    EXCLUDE = Column(Text)
    FILTER = Column(Text)
    UPDATE_TIME = Column(Text)
    PROCESS_COUNT = Column(Text)
    STATE = Column(Text)
    SAVE_PATH = Column(Text)
    DOWNLOAD_SETTING = Column(Integer)
    RECOGNIZATION = Column(Text)
    OVER_EDITION = Column(Integer)
    SITES = Column(Text)
    FILTER_ARGS = Column(Text)
    MEDIAINFOS = Column(Text)
    NOTE = Column(Text)


class CUSTOMWORDS(Base):
    __tablename__ = 'CUSTOM_WORDS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    REPLACED = Column(Text)
    REPLACE = Column(Text)
    FRONT = Column(Text)
    BACK = Column(Text)
    OFFSET = Column(Text)
    TYPE = Column(Integer)
    GROUP_ID = Column(Integer)
    SEASON = Column(Integer)
    ENABLED = Column(Integer)
    REGEX = Column(Integer)
    HELP = Column(Text)
    NOTE = Column(Text)


class CUSTOMWORDGROUPS(Base):
    __tablename__ = 'CUSTOM_WORD_GROUPS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TITLE = Column(Text)
    YEAR = Column(Text)
    TYPE = Column(Integer)
    TMDBID = Column(Integer)
    SEASON_COUNT = Column(Integer)
    NOTE = Column(Text)


class DoubanWatched(Base):
    """External watched marks, isolated from shared search and subscription state."""
    __tablename__ = "DOUBAN_WATCHED"

    account = Column(Text, primary_key=True)
    subject = Column(Text, primary_key=True)
    marked = Column(Text, nullable=False)


class DOUBANMEDIAS(Base):
    __tablename__ = 'DOUBAN_MEDIAS'
    __table_args__ = (
        Index('INDX_DOUBAN_MEDIAS_NAME', 'NAME', 'YEAR'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text)
    YEAR = Column(Text)
    TYPE = Column(Text)
    RATING = Column(Text)
    IMAGE = Column(Text)
    STATE = Column(Text)
    ADD_TIME = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class DOWNLOADHISTORY(Base):
    __tablename__ = 'DOWNLOAD_HISTORY'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TITLE = Column(Text, index=True)
    YEAR = Column(Text)
    TYPE = Column(Text)
    TMDBID = Column(Text)
    VOTE = Column(Text)
    POSTER = Column(Text)
    OVERVIEW = Column(Text)
    TORRENT = Column(Text)
    ENCLOSURE = Column(Text)
    SITE = Column(Text)
    DESC = Column(Text)
    DATE = Column(Text, index=True)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class DOWNLOADMEDIAIDENTITY(Base):
    __tablename__ = 'DOWNLOAD_MEDIA_IDENTITY'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    DOWNLOAD_ID = Column(Text, index=True)
    TORRENT_NAME = Column(Text, index=True)
    TITLE = Column(Text)
    YEAR = Column(Text)
    TYPE = Column(Text)
    TMDBID = Column(Text)
    POSTER = Column(Text)
    IMAGE = Column(Text)
    OVERVIEW = Column(Text)
    RESPIX = Column(Text)
    RESTYPE = Column(Text)
    EFFECT = Column(Text)
    VIDEO_CODEC = Column(Text)
    AUDIO_CODEC = Column(Text)
    SEARCH_ID = Column(Text)
    SEARCH_RESULT_ID = Column(Text)
    CREATE_TIME = Column(Text)
    NOTE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class DownloadFileIdentity(Base):
    """A collection has no single TMDB ID. Match the exact torrent member instead."""
    __tablename__ = "DOWNLOAD_FILE_IDENTITY"
    digest = Column(Text, primary_key=True)
    path = Column(Text, primary_key=True)
    size = Column(Integer, nullable=False)
    kind = Column(Text, nullable=False)
    tmdbid = Column(Text, nullable=False)


class DOWNLOADSETTING(Base):
    __tablename__ = 'DOWNLOAD_SETTING'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text)
    CATEGORY = Column(Text)
    TAGS = Column(Text)
    CONTENT_LAYOUT = Column(Integer)
    IS_PAUSED = Column(Integer)
    UPLOAD_LIMIT = Column(Integer)
    DOWNLOAD_LIMIT = Column(Integer)
    RATIO_LIMIT = Column(Integer)
    SEEDING_TIME_LIMIT = Column(Integer)
    DOWNLOADER = Column(Text)
    NOTE = Column(Text)


class MESSAGECLIENT(Base):
    __tablename__ = 'MESSAGE_CLIENT'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text)
    TYPE = Column(Text)
    CONFIG = Column(Text)
    SWITCHS = Column(Text)
    INTERACTIVE = Column(Integer)
    ENABLED = Column(Integer)
    NOTE = Column(Text)


class MOBILEDEVICE(Base):
    __tablename__ = 'MOBILE_DEVICE'
    __table_args__ = (
        Index('UN_INDX_MOBILE_DEVICE_ID', 'DEVICE_ID', unique=True),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    DEVICE_ID = Column(Text, index=True)
    USER_NAME = Column(Text)
    DEVICE_TOKEN = Column(Text)
    BUNDLE_ID = Column(Text)
    ENVIRONMENT = Column(Text)
    APP_VERSION = Column(Text)
    ENABLED = Column(Integer)
    UPDATE_TIME = Column(Text)
    NOTE = Column(Text)


class MOBILELIVEACTIVITY(Base):
    __tablename__ = 'MOBILE_LIVE_ACTIVITY'
    __table_args__ = (
        Index('UN_INDX_MOBILE_LIVE_ACTIVITY_DA', 'DEVICE_ID', 'ACTIVITY_ID', unique=True),
        Index('INDX_MOBILE_LIVE_ACTIVITY_DOWNLOAD', 'DOWNLOAD_ID'),
        Index('INDX_MOBILE_LIVE_ACTIVITY_ENDED', 'ENDED'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    DEVICE_ID = Column(Text, index=True)
    ACTIVITY_ID = Column(Text, index=True)
    DOWNLOAD_ID = Column(Text, index=True)
    PUSH_TOKEN = Column(Text)
    ENVIRONMENT = Column(Text)
    TITLE = Column(Text)
    STATE = Column(Text)
    PROGRESS = Column(Float)
    SPEED = Column(Text)
    LAST_PAYLOAD = Column(Text)
    LAST_PUSH_TIME = Column(Text)
    ENDED = Column(Integer)
    END_REASON = Column(Text)
    UPDATE_TIME = Column(Text)
    NOTE = Column(Text)


class MOBILENOTIFICATIONEVENT(Base):
    __tablename__ = 'MOBILE_NOTIFICATION_EVENT'
    __table_args__ = (
        Index('UN_INDX_MOBILE_NOTIFICATION_EVENT_KEY', 'EVENT_TYPE', 'EVENT_KEY', unique=True),
        Index('INDX_MOBILE_NOTIFICATION_EVENT_TIME', 'CREATE_TIME'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    EVENT_TYPE = Column(Text, index=True)
    EVENT_KEY = Column(Text, index=True)
    TITLE = Column(Text)
    CREATE_TIME = Column(Text)
    NOTE = Column(Text)


class CalendarSnapshot(Base):
    """One atomic publication per TMDB language. Never store user or download state."""
    __tablename__ = 'CALENDAR_SNAPSHOTS'
    LANGUAGE = Column(Text, primary_key=True)
    DAY = Column(Text)
    UPDATED = Column(Text)
    PARTIAL = Column(Integer, nullable=False, default=0)
    LEASE = Column(Integer, nullable=False, default=0)
    RETRY_AT = Column(Integer, nullable=False, default=0)
    FAILED = Column(Text)
    PUBLIC = Column(Text)
    SCHEDULES = Column(Text)


class PersonalCalendar(Base):
    """A URL can be disabled independently of the owner's reminder choices."""
    __tablename__ = 'PERSONAL_CALENDARS'
    ACCOUNT = Column(Text, primary_key=True)
    HANDLE = Column(Text, unique=True)
    MOV = Column(Integer, nullable=False, default=0)
    TV = Column(Integer, nullable=False, default=0)
    PUBLIC = Column(Integer, nullable=False, default=0)
    UPDATED = Column(Integer, nullable=False)


class CalendarReminder(Base):
    __tablename__ = 'CALENDAR_REMINDERS'
    ACCOUNT = Column(Text, primary_key=True)
    ITEM = Column(Text, primary_key=True)
    TITLE = Column(Text, nullable=False)
    SOURCE = Column(Text, nullable=False)
    EXCLUDED = Column(Integer, nullable=False, default=0)


class ReleaseAlertPreference(Base):
    """Each opt-in starts on a server-local calendar day. Null means muted."""
    __tablename__ = 'RELEASE_ALERT_PREFERENCES'
    ACCOUNT = Column(Text, primary_key=True)
    MOV = Column(Text)
    TV = Column(Text)


class ReleaseAlertRead(Base):
    """A movie or season keeps its read state across date corrections and languages."""
    __tablename__ = 'RELEASE_ALERT_READS'
    ACCOUNT = Column(Text, primary_key=True)
    RELEASE = Column(Text, primary_key=True)
    BATCH = Column(Text)


class SubscriptionAttempt(Base):
    """A specific automatic magnet submission, separate from manual downloads."""
    __tablename__ = "SUBSCRIPTION_ATTEMPT"
    task_id = Column(Integer, primary_key=True)
    scope = Column(Text, nullable=False, index=True)
    rss_id = Column(Integer, nullable=False)
    movie = Column(Integer, nullable=False)
    status = Column(Text, nullable=False, default="waiting")
    added = Column(Integer)
    sampled = Column(Integer)
    seconds = Column(Integer, nullable=False, default=0)
    priority = Column(Integer)


class DigitalReleaseSearch(Base):
    """One durable dispatch per film and digital release day, shared across workers."""
    __tablename__ = 'DIGITAL_RELEASE_SEARCHES'
    DAY = Column(Text, primary_key=True)
    TMDBID = Column(Text, primary_key=True)
    STATUS = Column(Text, nullable=False)


class SubscriptionEvent(Base):
    """Shared subscription operations only. Personal tasks live in ActivityTask."""
    __tablename__ = 'SUBSCRIPTION_EVENTS'
    ID = Column(Integer, primary_key=True)
    TYPE = Column(Text)
    TMDBID = Column(Text)
    SEASON = Column(Text)
    NAME = Column(Text)
    YEAR = Column(Text)
    IMAGE = Column(Text)
    ACTION = Column(Text)
    CREATED = Column(Text)


class RSSHISTORY(Base):
    __tablename__ = 'RSS_HISTORY'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TYPE = Column(Text)
    RSSID = Column(Text, index=True)
    NAME = Column(Text)
    YEAR = Column(Text)
    TMDBID = Column(Text)
    SEASON = Column(Text)
    IMAGE = Column(Text)
    DESC = Column(Text)
    TOTAL = Column(Integer)
    START = Column(Integer)
    FINISH_TIME = Column(Text)
    NOTE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class ActivityTask(Base):
    __tablename__ = "ACTIVITY_TASK"
    __table_args__ = (Index("ix_activity_owner_latest", "owner", "latest"),
                      Index("ix_activity_client_hash", "client", "digest"))

    id = Column(Integer, primary_key=True)
    owner = Column(Text, nullable=False)
    client = Column(Text)
    digest = Column(Text)
    created = Column(Integer, nullable=False)
    latest = Column(Integer)
    state = Column(Text, index=True)
    unread = Column(Integer, nullable=False, default=0)
    read_batch = Column(Text)
    media = Column(Text, nullable=False)
    live = Column(Text)
    source = Column(Text, index=True)
    files = Column(Text)
    conflict = Column(Text)


class MovieTicket(Base):
    """Personal notes follow the same viewing-profile revision as a completion."""
    __tablename__ = "MOVIE_TICKET"

    owner = Column(Text, primary_key=True)
    task = Column(Integer, primary_key=True)
    version = Column(Integer, nullable=False)
    stars = Column(Integer, nullable=False)
    note = Column(Text, nullable=False)
    sent_stars = Column(Integer)
    sent_at = Column(Integer)


class DoubanShelf(Base):
    """Opt-in personal reads, scoped to a single viewing profile and QR connection."""
    __tablename__ = "DOUBAN_SHELF"

    owner = Column(Text, primary_key=True)
    connection = Column(Text, nullable=False)
    account = Column(Text)
    version = Column(Integer, nullable=False, default=0)
    wishes = Column(Integer, nullable=False, default=0)
    ratings = Column(Integer, nullable=False, default=0)
    cards = Column(Text)
    cursor = Column(Integer)
    refreshed = Column(Integer)


class DoubanTicketRating(Base):
    __tablename__ = "DOUBAN_TICKET_RATING"

    owner = Column(Text, primary_key=True)
    task = Column(Integer, primary_key=True)
    stars = Column(Integer, nullable=False)
    checked = Column(Integer, nullable=False)
    imported_version = Column(Integer)


class DownloadOrder(Base):
    """Immutable instructions for a single confirmed search result."""
    __tablename__ = "DOWNLOAD_ORDER"

    reference = Column(Text, primary_key=True)
    task_id = Column(Integer, nullable=False, unique=True)
    directory = Column(Text, nullable=False)
    root = Column(Text)
    stem = Column(Text)
    options = Column(Text, nullable=False)


class ActivityEvent(Base):
    __tablename__ = "ACTIVITY_EVENT"

    id = Column(Integer, primary_key=True)
    task = Column(Integer, index=True, nullable=False)
    kind = Column(Text, nullable=False)
    detail = Column(Text)
    time = Column(Integer, nullable=False)


class RSSMOVIES(Base):
    __tablename__ = 'RSS_MOVIES'

    ACTIVITY_OWNER = Column(Text)
    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text, index=True)
    YEAR = Column(Text)
    KEYWORD = Column(Text)
    TMDBID = Column(Text)
    IMAGE = Column(Text)
    RSS_SITES = Column(Text)
    SEARCH_SITES = Column(Text)
    OVER_EDITION = Column(Integer)
    FILTER_ORDER = Column(Integer)
    FILTER_RESTYPE = Column(Text)
    FILTER_AUDIO = Column(Text)
    WISH_RULE = Column(Text)
    SELECTION = Column(Text)
    FILTER_INCLUDE = Column(Text)
    FILTER_EXCLUDE = Column(Text)
    FILTER_PIX = Column(Text)
    FILTER_RULE = Column(Integer)
    FILTER_TEAM = Column(Text)
    SAVE_PATH = Column(Text)
    DOWNLOAD_SETTING = Column(Integer)
    FUZZY_MATCH = Column(Integer)
    STATE = Column(Text)
    DESC = Column(Text)
    NOTE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns if c.name != "ACTIVITY_OWNER"}


class RSSTORRENTS(Base):
    __tablename__ = 'RSS_TORRENTS'
    __table_args__ = (
        Index('INDX_RSS_TORRENTS_NAME', 'TITLE', 'YEAR', 'SEASON', 'EPISODE'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TORRENT_NAME = Column(Text)
    ENCLOSURE = Column(Text, index=True)
    TYPE = Column(Text)
    TITLE = Column(Text)
    YEAR = Column(Text)
    SEASON = Column(Text)
    EPISODE = Column(Text)


class RSSTVS(Base):
    __tablename__ = 'RSS_TVS'

    ACTIVITY_OWNER = Column(Text)
    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text, index=True)
    YEAR = Column(Text)
    KEYWORD = Column(Text)
    SEASON = Column(Text)
    TMDBID = Column(Text)
    IMAGE = Column(Text)
    RSS_SITES = Column(Text)
    SEARCH_SITES = Column(Text)
    OVER_EDITION = Column(Integer)
    FILTER_ORDER = Column(Integer)
    FILTER_RESTYPE = Column(Text)
    FILTER_AUDIO = Column(Text)
    WISH_RULE = Column(Text)
    SELECTION = Column(Text)
    FILTER_INCLUDE = Column(Text)
    FILTER_EXCLUDE = Column(Text)
    FILTER_PIX = Column(Text)
    FILTER_RULE = Column(Integer)
    FILTER_TEAM = Column(Text)
    SAVE_PATH = Column(Text)
    DOWNLOAD_SETTING = Column(Integer)
    FUZZY_MATCH = Column(Integer)
    TOTAL_EP = Column(Integer)
    CURRENT_EP = Column(Integer)
    TOTAL = Column(Integer)
    LACK = Column(Integer)
    STATE = Column(Text)
    DESC = Column(Text)
    NOTE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns if c.name != "ACTIVITY_OWNER"}


class SeriesFollow(Base):
    """One shared opt-in per show, independent of completed season subscriptions."""
    __tablename__ = 'SERIES_FOLLOW'

    TMDBID = Column(Text, primary_key=True)
    THROUGH = Column(Integer, nullable=False)
    RULES = Column(Text, nullable=False)
    OWNER = Column(Text, nullable=False)
    USER_ID = Column(Integer, nullable=False)


class RSSTVEPISODES(Base):
    __tablename__ = 'RSS_TV_EPISODES'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    RSSID = Column(Text, index=True)
    EPISODES = Column(Text)


class TORRENTREMOVETASK(Base):
    __tablename__ = 'TORRENT_REMOVE_TASK'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text)
    ACTION = Column(Integer)
    INTERVAL = Column(Integer)
    ENABLED = Column(Integer)
    SAMEDATA = Column(Integer)
    ONLYNASTOOL = Column(Integer)
    DOWNLOADER = Column(Text)
    CONFIG = Column(Text)
    NOTE = Column(Text)


class SEARCHRESULTINFO(Base):
    __tablename__ = 'SEARCH_RESULT_INFO'

    OWNER_KEY = Column(Text, index=True)
    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SEARCH_ID = Column(Text, index=True)
    SEARCH_TIME = Column(Text, index=True)
    SEARCH_KEY = Column(Text, index=True)
    SEARCH_META = Column(Text)
    TORRENT_NAME = Column(Text)
    ENCLOSURE = Column(Text)
    DESCRIPTION = Column(Text)
    TYPE = Column(Text)
    TITLE = Column(Text)
    YEAR = Column(Text)
    SEASON = Column(Text)
    EPISODE = Column(Text)
    ES_STRING = Column(Text)
    VOTE = Column(Text)
    IMAGE = Column(Text)
    POSTER = Column(Text)
    TMDBID = Column(Text)
    OVERVIEW = Column(Text)
    RES_TYPE = Column(Text)
    RES_ORDER = Column(Text)
    SIZE = Column(Integer)
    SEEDERS = Column(Integer)
    PEERS = Column(Integer)
    SITE = Column(Text)
    SITE_ORDER = Column(Text)
    PAGEURL = Column(Text)
    OTHERINFO = Column(Text)
    UPLOAD_VOLUME_FACTOR = Column(Float)
    DOWNLOAD_VOLUME_FACTOR = Column(Float)
    NOTE = Column(Text)


class SITEBRUSHDOWNLOADERS(Base):
    __tablename__ = 'SITE_BRUSH_DOWNLOADERS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text)
    TYPE = Column(Text)
    HOST = Column(Text)
    PORT = Column(Text)
    USERNAME = Column(Text)
    PASSWORD = Column(Text)
    SAVE_DIR = Column(Text)
    NOTE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class SITEBRUSHTASK(Base):
    __tablename__ = 'SITE_BRUSH_TASK'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    NAME = Column(Text, index=True)
    SITE = Column(Text)
    FREELEECH = Column(Text)
    RSS_RULE = Column(Text)
    REMOVE_RULE = Column(Text)
    SEED_SIZE = Column(Text)
    INTEVAL = Column(Text)
    DOWNLOADER = Column(Text)
    TRANSFER = Column(Text)
    DOWNLOAD_COUNT = Column(Text)
    REMOVE_COUNT = Column(Text)
    DOWNLOAD_SIZE = Column(Text)
    UPLOAD_SIZE = Column(Text)
    SENDMESSAGE = Column(Text)
    FORCEUPLOAD = Column(Text)
    STATE = Column(Text)
    LST_MOD_DATE = Column(Text)


class SITEBRUSHTORRENTS(Base):
    __tablename__ = 'SITE_BRUSH_TORRENTS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TASK_ID = Column(Text, index=True)
    TORRENT_NAME = Column(Text)
    TORRENT_SIZE = Column(Text)
    ENCLOSURE = Column(Text)
    DOWNLOADER = Column(Text)
    DOWNLOAD_ID = Column(Text)
    LST_MOD_DATE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class SITESTATISTICSHISTORY(Base):
    __tablename__ = 'SITE_STATISTICS_HISTORY'
    __table_args__ = (
        Index('INDX_SITE_STATISTICS_HISTORY_DS', 'DATE', 'URL'),
        Index('UN_INDX_SITE_STATISTICS_HISTORY_DS', 'DATE', 'URL', unique=True)
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SITE = Column(Text)
    DATE = Column(Text)
    USER_LEVEL = Column(Text)
    UPLOAD = Column(Text)
    DOWNLOAD = Column(Text)
    RATIO = Column(Text)
    SEEDING = Column(Integer, server_default=text("0"))
    LEECHING = Column(Integer, server_default=text("0"))
    SEEDING_SIZE = Column(Integer, server_default=text("0"))
    BONUS = Column(Float, server_default=text("0.0"))
    URL = Column(Text)


class SITEUSERINFOSTATS(Base):
    __tablename__ = 'SITE_USER_INFO_STATS'
    __table_args__ = (
        Index('INDX_SITE_USER_INFO_STATS_URL', 'URL'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SITE = Column(Text, index=True)
    USERNAME = Column(Text)
    USER_LEVEL = Column(Text)
    JOIN_AT = Column(Text)
    UPDATE_AT = Column(Text)
    UPLOAD = Column(Integer)
    DOWNLOAD = Column(Integer)
    RATIO = Column(Float)
    SEEDING = Column(Integer)
    LEECHING = Column(Integer)
    SEEDING_SIZE = Column(Integer)
    BONUS = Column(Float)
    URL = Column(Text, unique=True)
    MSG_UNREAD = Column(Integer)
    EXT_INFO = Column(Text)


class SITEFAVICON(Base):
    __tablename__ = 'SITE_FAVICON'

    SITE = Column(Text, primary_key=True)
    URL = Column(Text)
    FAVICON = Column(Text)


class SITEUSERSEEDINGINFO(Base):
    __tablename__ = 'SITE_USER_SEEDING_INFO'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SITE = Column(Text, index=True)
    SEEDING_INFO = Column(Text, server_default=text("'[]'"))
    UPDATE_AT = Column(Text)
    URL = Column(Text, unique=True)


class SYNCHISTORY(Base):
    __tablename__ = 'SYNC_HISTORY'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    PATH = Column(Text, index=True)
    SRC = Column(Text)
    DEST = Column(Text)


class SYSTEMDICT(Base):
    __tablename__ = 'SYSTEM_DICT'
    __table_args__ = (
        Index('INDX_SYSTEM_DICT', 'TYPE', 'KEY'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TYPE = Column(Text)
    KEY = Column(Text)
    VALUE = Column(Text)
    NOTE = Column(Text)


class TRANSFERBLACKLIST(Base):
    __tablename__ = 'TRANSFER_BLACKLIST'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    PATH = Column(Text, index=True)


class TRANSFERHISTORY(Base):
    __tablename__ = 'TRANSFER_HISTORY'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    MODE = Column(Text)
    TYPE = Column(Text)
    CATEGORY = Column(Text)
    TMDBID = Column(Integer)
    TITLE = Column(Text, index=True)
    YEAR = Column(Text)
    SEASON_EPISODE = Column(Text)
    SOURCE = Column(Text)
    SOURCE_PATH = Column(Text, index=True)
    SOURCE_FILENAME = Column(Text, index=True)
    DEST = Column(Text)
    DEST_PATH = Column(Text)
    DEST_FILENAME = Column(Text)
    DATE = Column(Text)

    def as_dict(self):
        return {c.name: getattr(self, c.name) for c in self.__table__.columns}


class TRANSFERUNKNOWN(Base):
    __tablename__ = 'TRANSFER_UNKNOWN'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    PATH = Column(Text, index=True)
    DEST = Column(Text)
    MODE = Column(Text)
    STATE = Column(Text, index=True)


class USERRSSTASKHISTORY(Base):
    __tablename__ = 'USERRSS_TASK_HISTORY'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    TASK_ID = Column(Text, index=True)
    TITLE = Column(Text)
    DOWNLOADER = Column(Text)
    DATE = Column(Text)


class MEDIASYNCITEMS(BaseMedia):
    __tablename__ = 'MEDIASYNC_ITEMS'
    __table_args__ = (
        Index('INDX_MEDIASYNC_ITEMS_SL', 'SERVER', 'LIBRARY'),
    )

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SERVER = Column(Text)
    LIBRARY = Column(Text)
    ITEM_ID = Column(Text, index=True)
    ITEM_TYPE = Column(Text)
    TITLE = Column(Text, index=True)
    ORGIN_TITLE = Column(Text, index=True)
    YEAR = Column(Text)
    TMDBID = Column(Text, index=True)
    IMDBID = Column(Text)
    PATH = Column(Text)
    DATE_CREATED = Column(Text, index=True)
    SHELF_SPECS = Column(Text)
    SPEC_ETAG = Column(Text)
    NOTE = Column(Text)
    JSON = Column(Text)


class MEDIASYNCSTATISTIC(BaseMedia):
    __tablename__ = 'MEDIASYNC_STATISTICS'

    ID = Column(Integer, Sequence('ID'), primary_key=True)
    SERVER = Column(Text, index=True)
    TOTAL_COUNT = Column(Text)
    MOVIE_COUNT = Column(Text)
    TV_COUNT = Column(Text)
    UPDATE_TIME = Column(Text)


class DiscoveryOption(Base):
    """Account-wide layout; personal shelves also include the binding revision."""
    __tablename__ = 'DISCOVERY_OPTION'

    ACCOUNT = Column(Text, primary_key=True)
    SCOPE = Column(Text, primary_key=True)
    ITEM = Column(Text, primary_key=True)
    VALUE = Column(Text, nullable=False)
    UPDATED = Column(Integer, nullable=False)
