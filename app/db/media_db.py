import os
import threading
import time
from sqlalchemy import or_, select, text, update
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker, scoped_session
from sqlalchemy.pool import QueuePool
from app.db.models import BaseMedia, MEDIASYNCITEMS, MEDIASYNCSTATISTIC
from app.utils import ExceptionUtils
from config import Config

lock = threading.Lock()
_Engine = create_engine(
    f"sqlite:///{os.path.join(Config().get_config_path(), 'media.db')}?check_same_thread=False",
    echo=False,
    poolclass=QueuePool,
    pool_pre_ping=True,
    pool_size=50,
    pool_recycle=60 * 10,
    max_overflow=0
)
_Session = scoped_session(sessionmaker(bind=_Engine,
                                       autoflush=True,
                                       autocommit=False))


class MediaDb:
    _date_created_backfill_required = False

    _SYNC_FIELDS = {
        "LIBRARY": "library",
        "ITEM_TYPE": "type",
        "TITLE": "title",
        "ORGIN_TITLE": "originalTitle",
        "YEAR": "year",
        "TMDBID": "tmdbid",
        "IMDBID": "imdbid",
        "PATH": "path",
        "DATE_CREATED": "dateCreated"
    }

    @property
    def session(self):
        return _Session()

    @staticmethod
    def init_db():
        with lock:
            MediaDb._date_created_backfill_required = False
            BaseMedia.metadata.create_all(_Engine)
            with _Engine.begin() as connection:
                columns = {
                    row[1]
                    for row in connection.execute(text("PRAGMA table_info('MEDIASYNC_ITEMS')"))
                }
                if "SHELF_SPECS" not in columns:
                    connection.execute(text('ALTER TABLE "MEDIASYNC_ITEMS" ADD COLUMN "SHELF_SPECS" TEXT'))
                if "SPEC_ETAG" not in columns:
                    connection.execute(text('ALTER TABLE "MEDIASYNC_ITEMS" ADD COLUMN "SPEC_ETAG" TEXT'))
                if "DATE_CREATED" not in columns:
                    MediaDb._date_created_backfill_required = connection.execute(
                        text('SELECT 1 FROM "MEDIASYNC_ITEMS" LIMIT 1')
                    ).first() is not None
                    connection.execute(
                        text('ALTER TABLE "MEDIASYNC_ITEMS" ADD COLUMN "DATE_CREATED" TEXT')
                    )
                connection.execute(text(
                    'CREATE INDEX IF NOT EXISTS "ix_MEDIASYNC_ITEMS_DATE_CREATED" '
                    'ON "MEDIASYNC_ITEMS" ("DATE_CREATED")'
                ))

    @classmethod
    def consume_date_created_backfill_required(cls):
        required = cls._date_created_backfill_required
        cls._date_created_backfill_required = False
        return required

    def insert(self, server_type, iteminfo):
        if not server_type or not iteminfo:
            return False
        try:
            self.session.query(MEDIASYNCITEMS).filter(MEDIASYNCITEMS.SERVER == server_type,
                                                      MEDIASYNCITEMS.ITEM_ID == iteminfo.get("id")).delete()
            self.session.flush()
            self.session.add(MEDIASYNCITEMS(
                SERVER=server_type,
                LIBRARY=iteminfo.get("library"),
                ITEM_ID=iteminfo.get("id"),
                ITEM_TYPE=iteminfo.get("type"),
                TITLE=iteminfo.get("title"),
                ORGIN_TITLE=iteminfo.get("originalTitle"),
                YEAR=iteminfo.get("year"),
                TMDBID=iteminfo.get("tmdbid"),
                IMDBID=iteminfo.get("imdbid"),
                PATH=iteminfo.get("path"),
                SHELF_SPECS=iteminfo.get("shelf_specs"),
                DATE_CREATED=iteminfo.get("dateCreated")
            ))
            self.session.commit()
            return True
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            self.session.rollback()
        return False

    @staticmethod
    def __text_value(value):
        return None if value is None else str(value)

    def sync_snapshot(self, server_type, items):
        """
        将媒体服务器快照差量同步到本地数据库，全部变更在一个事务中提交。
        """
        if not server_type:
            raise ValueError("媒体服务器类型不能为空")

        snapshot = {}
        for item in items or []:
            if not item or item.get("id") is None:
                continue
            item_id = str(item.get("id"))
            snapshot[item_id] = {
                key: self.__text_value(item.get(source))
                for key, source in self._SYNC_FIELDS.items()
            }
            if "shelf_specs" in item:
                snapshot[item_id]["SHELF_SPECS"] = item["shelf_specs"]
            # Only the mount scanner supplies a curated, local record. Do not
            # persist raw media-server responses (credentials and user state).
            if server_type == "CloudDrive":
                snapshot[item_id]["JSON"] = item["mount_record"]
            if server_type == "Jellyfin" and item.get("type") == "Movie" and item.get("etag"):
                snapshot[item_id]["SPEC_ETAG"] = item["etag"]

        with lock:
            session = self.session
            try:
                existing_items = session.query(MEDIASYNCITEMS).filter(
                    MEDIASYNCITEMS.SERVER == server_type
                ).all()
                existing = {str(item.ITEM_ID): item for item in existing_items}

                added_count = 0
                updated_count = 0
                deleted_count = 0

                for item_id, values in snapshot.items():
                    current = existing.get(item_id)
                    if current is None:
                        session.add(MEDIASYNCITEMS(
                            SERVER=server_type,
                            ITEM_ID=item_id,
                            **values
                        ))
                        added_count += 1
                        continue

                    # First observation establishes a baseline without re-probing the library.
                    new_tag = values.get("SPEC_ETAG")
                    replaced = any(getattr(current, k) != values[k]
                                   for k in ("ITEM_TYPE", "PATH", "TMDBID", "DATE_CREATED"))
                    if replaced or (new_tag and current.SPEC_ETAG and current.SPEC_ETAG != new_tag):
                        values.setdefault("SHELF_SPECS", None)
                    changed = False
                    for field, value in values.items():
                        if getattr(current, field) != value:
                            setattr(current, field, value)
                            changed = True
                    if changed:
                        updated_count += 1

                for item_id in set(existing) - set(snapshot):
                    session.delete(existing[item_id])
                    deleted_count += 1

                movie_count = sum(
                    1 for item in snapshot.values()
                    if item.get("ITEM_TYPE") in ["Movie", "movie"]
                )
                tv_count = sum(
                    1 for item in snapshot.values()
                    if item.get("ITEM_TYPE") in ["Series", "show"]
                )
                session.query(MEDIASYNCSTATISTIC).filter(
                    MEDIASYNCSTATISTIC.SERVER == server_type
                ).delete(synchronize_session=False)
                session.add(MEDIASYNCSTATISTIC(
                    SERVER=server_type,
                    TOTAL_COUNT=str(len(snapshot)),
                    MOVIE_COUNT=str(movie_count),
                    TV_COUNT=str(tv_count),
                    UPDATE_TIME=time.strftime('%Y-%m-%d %H:%M:%S',
                                              time.localtime(time.time()))
                ))
                session.commit()
                return {
                    "total_count": len(snapshot),
                    "movie_count": movie_count,
                    "tv_count": tv_count,
                    "added_count": added_count,
                    "updated_count": updated_count,
                    "deleted_count": deleted_count,
                    "unchanged_count": len(snapshot) - added_count - updated_count
                }
            except Exception as e:
                session.rollback()
                ExceptionUtils.exception_traceback(e)
                raise

    @staticmethod
    def _missing_movie_specs(server_type):
        row = MEDIASYNCITEMS
        return (row.SERVER == server_type, row.ITEM_TYPE == "Movie",
                or_(row.SHELF_SPECS.is_(None), row.SHELF_SPECS.in_(("", "[]"))))

    def pending_movie_specs(self, server_type):
        """Release the DB connection before calling the media server."""
        row = MEDIASYNCITEMS
        query = select(row.ID, row.ITEM_ID, row.PATH, row.DATE_CREATED, row.TMDBID, row.SPEC_ETAG).where(
            *self._missing_movie_specs(server_type))
        with _Engine.connect() as connection:
            return {r.ITEM_ID: r for r in connection.execute(query)}

    def fill_movie_specs(self, server_type, targets, specs):
        """An older probe must not replace a newer file, a manual sync or a deletion."""
        row = MEDIASYNCITEMS
        with lock, _Engine.begin() as connection:
            for item_id, (summary, etag) in specs.items():
                target = targets[item_id]
                connection.execute(update(row).where(
                    *self._missing_movie_specs(server_type),
                    row.ID == target.ID, row.ITEM_ID == item_id, row.PATH == target.PATH,
                    row.DATE_CREATED == target.DATE_CREATED, row.TMDBID == target.TMDBID,
                    row.SPEC_ETAG == target.SPEC_ETAG,
                ).values(SHELF_SPECS=summary, SPEC_ETAG=etag or target.SPEC_ETAG))

    def empty(self, server_type=None, library=None):
        try:
            if server_type and library:
                self.session.query(MEDIASYNCITEMS).filter(MEDIASYNCITEMS.SERVER == server_type,
                                                          MEDIASYNCITEMS.LIBRARY == library).delete()
            else:
                self.session.query(MEDIASYNCITEMS).delete()
            self.session.commit()
            return True
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            self.session.rollback()
        return False

    def statistics(self, server_type, total_count, movie_count, tv_count):
        if not server_type:
            return False
        try:
            self.session.query(MEDIASYNCSTATISTIC).filter(MEDIASYNCSTATISTIC.SERVER == server_type).delete()
            self.session.flush()
            self.session.add(MEDIASYNCSTATISTIC(
                SERVER=server_type,
                TOTAL_COUNT=total_count,
                MOVIE_COUNT=movie_count,
                TV_COUNT=tv_count,
                UPDATE_TIME=time.strftime('%Y-%m-%d %H:%M:%S',
                                          time.localtime(time.time()))
            ))
            self.session.commit()
            return True
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            self.session.rollback()
        return False

    def exists(self, server_type, title, year, tmdbid):
        if not server_type or not title:
            return False
        server_items = self.session.query(MEDIASYNCITEMS).filter(MEDIASYNCITEMS.SERVER == server_type)
        if tmdbid:
            tmdbid = str(tmdbid)
            if server_items.filter(MEDIASYNCITEMS.TMDBID == tmdbid).first():
                return True
        title_matches = server_items.filter(MEDIASYNCITEMS.TITLE == title)
        if year:
            title_matches = title_matches.filter(MEDIASYNCITEMS.YEAR == str(year))
        if tmdbid:
            title_matches = title_matches.filter(or_(MEDIASYNCITEMS.TMDBID.is_(None),
                                                     MEDIASYNCITEMS.TMDBID == "",
                                                     MEDIASYNCITEMS.TMDBID == tmdbid))
        return title_matches.first() is not None

    def list_synced_items(self, server_type=None, item_type=None, keyword=None,
                          page=1, page_size=30, sort_by="title"):
        try:
            page = max(1, int(page or 1))
            page_size = max(1, min(100, int(page_size or 30)))
        except (TypeError, ValueError):
            page = 1
            page_size = 30

        query = self.session.query(MEDIASYNCITEMS)
        if server_type:
            query = query.filter(MEDIASYNCITEMS.SERVER == server_type)
        if item_type:
            if isinstance(item_type, (list, tuple, set)):
                query = query.filter(MEDIASYNCITEMS.ITEM_TYPE.in_(list(item_type)))
            else:
                query = query.filter(MEDIASYNCITEMS.ITEM_TYPE == item_type)
        if keyword:
            keyword_like = "%%%s%%" % keyword
            query = query.filter(or_(MEDIASYNCITEMS.TITLE.ilike(keyword_like),
                                     MEDIASYNCITEMS.ORGIN_TITLE.ilike(keyword_like),
                                     MEDIASYNCITEMS.PATH.ilike(keyword_like)))
        total = query.count()
        if sort_by == "date_created":
            order_by = (
                MEDIASYNCITEMS.DATE_CREATED.desc(),
                MEDIASYNCITEMS.ID.desc(),
                MEDIASYNCITEMS.TITLE.asc(),
            )
        else:
            order_by = (
                MEDIASYNCITEMS.TITLE.asc(),
                MEDIASYNCITEMS.YEAR.desc(),
                MEDIASYNCITEMS.ID.asc(),
            )
        items = query.order_by(*order_by).offset((page - 1) * page_size).limit(page_size).all()
        return items, total

    @staticmethod
    def calendar_movies(server_type, tmdbids):
        row = MEDIASYNCITEMS
        query = select(row.TMDBID).where(row.SERVER == server_type, row.TMDBID.in_(tmdbids),
                                         row.ITEM_TYPE.in_(("Movie", "movie"))).distinct()
        with _Engine.connect() as connection:
            return {mid for mid, in connection.execute(query)}

    @staticmethod
    def activity_ids(server_type, tmdbids):
        row = MEDIASYNCITEMS
        query = select(row.ITEM_ID).where(row.SERVER == server_type, row.TMDBID.in_(tmdbids),
                                          row.ITEM_TYPE.in_(("Movie", "Series"))).distinct()
        with _Engine.connect() as connection:
            return [key for key, in connection.execute(query) if key and key.replace("-", "").isalnum()]

    @staticmethod
    def activity_specs(server_type, tmdbids):
        row = MEDIASYNCITEMS
        query = select(row.ITEM_TYPE, row.TMDBID, row.PATH, row.SHELF_SPECS).where(
            row.SERVER == server_type, row.TMDBID.in_(tmdbids), row.SHELF_SPECS.is_not(None))
        with _Engine.connect() as connection:
            return connection.execute(query).all()

    @staticmethod
    def mount_records(library):
        """Only load this root's matches, without holding a cursor during the scan."""
        row = MEDIASYNCITEMS
        query = select(row.ITEM_ID, row.JSON).where(row.SERVER == "CloudDrive", row.LIBRARY == library)
        with _Engine.connect() as connection:
            return {item: record for item, record in connection.execute(query) if record}

    def shelf_rows(self, server_type, types, *, titles_only=False, revisions=False):
        row = MEDIASYNCITEMS
        filters = row.SERVER == server_type, row.ITEM_TYPE.in_(types)
        order = row.DATE_CREATED.desc(), row.ID.desc()
        if titles_only:
            # Release the database connection before querying the remote title index.
            fields = (row.ID, row.ITEM_ID, row.ITEM_TYPE, row.TMDBID, row.TITLE, row.ORGIN_TITLE, row.YEAR)
            if revisions:
                fields += (row.PATH, row.DATE_CREATED, row.SPEC_ETAG)
            with _Engine.connect() as connection:
                return connection.execute(select(*fields).where(*filters).order_by(*order)).all()
        return self.session.query(row).filter(*filters).order_by(*order).all()

    def film_rows(self, server_type, types, tmdbid=None, item_id=None):
        """Scope file metadata to a synced item or exact provider id on the active server."""
        row = MEDIASYNCITEMS
        if not tmdbid and not item_id:
            return []
        match = row.TMDBID == tmdbid if tmdbid else row.ITEM_ID == item_id
        if tmdbid and item_id:
            # A title/year match can point to a synced copy with no provider id.
            match = or_(match, (row.ITEM_ID == item_id) & or_(row.TMDBID.is_(None), row.TMDBID == ""))
        return self.session.query(row).filter(
            row.SERVER == server_type, row.ITEM_TYPE.in_(types), match
        ).order_by(row.DATE_CREATED.desc(), row.ID.desc()).all()

    def search_candidates(self, server_type, tmdbids, titles):
        """Fetch possible library matches for a whole search page in one query."""
        item = MEDIASYNCITEMS
        return self.session.query(item).filter(
            item.SERVER == server_type,
            or_(item.TMDBID.in_(tmdbids), item.TITLE.in_(titles), item.ORGIN_TITLE.in_(titles)),
        ).order_by(item.DATE_CREATED.desc(), item.ID.desc()).all()

    def get_synced_item(self, item_id):
        if not item_id:
            return None
        return self.session.query(MEDIASYNCITEMS).filter(MEDIASYNCITEMS.ID == item_id).first()

    def get_statistics(self, server_type):
        if not server_type:
            return None
        return self.session.query(MEDIASYNCSTATISTIC).filter(MEDIASYNCSTATISTIC.SERVER == server_type).first()
