import threading

import log
from app.conf import ModuleConf
from app import library_search
from app.db import MediaDb
from app.helper import ProgressHelper, SubmoduleHelper
from app.utils import ExceptionUtils
from app.utils.commons import singleton
from app.utils.types import MediaServerType
from config import Config

lock = threading.Lock()
server_lock = threading.Lock()


@singleton
class MediaServer:
    MOVIE_RETRY_DELAYS = (30, 120, 300)
    _mediaserver_schemas = []
    _server_type = None
    _server = None
    mediadb = None
    progress = None

    def __init__(self):
        self._mediaserver_schemas = SubmoduleHelper.import_submodules(
            'app.mediaserver.client',
            filter_func=lambda _, obj: hasattr(obj, 'schema')
        )
        log.debug(f"【MediaServer】: 已经加载的媒体服务器：{self._mediaserver_schemas}")
        self.init_config()

    def init_config(self):
        self.mediadb = MediaDb()
        self.progress = ProgressHelper()
        self._waiting_movies = set()
        # 当前使用的媒体库服务器
        _type = Config().get_config('media').get('media_server') or 'emby'
        self._server_type = ModuleConf.MEDIASERVER_DICT.get(_type)
        self._server = None

    def __build_class(self, ctype, conf):
        for mediaserver_schema in self._mediaserver_schemas:
            try:
                if mediaserver_schema.match(ctype):
                    return mediaserver_schema(conf)
            except Exception as e:
                ExceptionUtils.exception_traceback(e)
        return None

    @property
    def server(self):
        with server_lock:
            if not self._server:
                self._server = self.__get_server(self._server_type)
            return self._server

    def __get_server(self, ctype: MediaServerType, conf=None):
        return self.__build_class(ctype=ctype.value, conf=conf)

    def get_type(self):
        """
        当前使用的媒体库服务器
        """
        return self._server_type

    def get_activity_log(self, limit):
        """
        获取媒体服务器的活动日志
        :param limit: 条数限制
        """
        if not self.server:
            return []
        return self.server.get_activity_log(limit)

    def get_user_count(self):
        """
        获取媒体服务器的总用户数
        """
        if not self.server:
            return 0
        return self.server.get_user_count()

    def get_users(self, server_type=None):
        """
        获取媒体服务器用户，供显式选择个性化推荐账户。
        """
        client = self.server
        if server_type:
            media_type = ModuleConf.MEDIASERVER_DICT.get(str(server_type).lower())
            if not media_type:
                return []
            client = self.__get_server(
                ctype=media_type,
                conf=Config().get_config(str(server_type).lower())
            )
        if not client or not hasattr(client, "get_users"):
            return []
        return client.get_users()

    def get_library_recommendation_data(self, user_id=None, history_limit=50):
        """
        获取当前媒体服务器的馆内电影推荐数据。
        """
        if not self.server or not hasattr(
                self.server, "get_library_recommendation_data"):
            return {"candidates": [], "history": []}
        return self.server.get_library_recommendation_data(
            user_id=user_id,
            history_limit=history_limit
        )

    def get_lineup_credits(self, user_id, scope, item_ids):
        from app.mediaserver.lineup import cached_credits

        return cached_credits(self.server, user_id, scope, item_ids)

    def get_web_item_url(self, item_id):
        """
        获取当前媒体服务器中指定条目的用户可访问Web地址。
        """
        if not self.server or not hasattr(self.server, "get_web_item_url"):
            return ""
        return self.server.get_web_item_url(item_id)

    def add_to_continue_watching(self, user_id, item_id):
        """
        将指定影片加入当前媒体服务器用户的继续播放。
        """
        if not self.server or not hasattr(
                self.server, "add_to_continue_watching"):
            return {"code": 1, "msg": "当前媒体服务器暂不支持加入继续播放"}
        return self.server.add_to_continue_watching(
            user_id=user_id,
            item_id=item_id
        )

    def get_medias_count(self):
        """
        获取媒体服务器各类型的媒体库
        :return: MovieCount SeriesCount SongCount
        """
        if not self.server:
            return None
        return self.server.get_medias_count()

    def refresh_root_library(self):
        """
        刷新媒体服务器整个媒体库
        """
        if not self.server:
            return
        return self.server.refresh_root_library()

    def get_image_by_id(self, item_id, image_type):
        """
        根据ItemId从媒体服务器查询图片地址
        :param item_id: 在Emby中的ID
        :param image_type: 图片的类弄地，poster或者backdrop等
        :return: 图片对应在TMDB中的URL
        """
        if not self.server:
            return None
        return self.server.get_image_by_id(item_id, image_type)

    def get_no_exists_episodes(self, meta_info,
                               season_number,
                               episode_count):
        """
        根据标题、年份、季、总集数，查询媒体服务器中缺少哪几集
        :param meta_info: 已识别的需要查询的媒体信息
        :param season_number: 季号，数字
        :param episode_count: 该季的总集数
        :return: 该季不存在的集号列表
        """
        if not self.server:
            return None
        return self.server.get_no_exists_episodes(meta_info,
                                                  season_number,
                                                  episode_count)

    def get_movies(self, title, year=None):
        """
        根据标题和年份，检查电影是否在媒体服务器中存在，存在则返回列表
        :param title: 标题
        :param year: 年份，可以为空，为空时不按年份过滤
        :return: 含title、year属性的字典列表
        """
        if not self.server:
            return None
        return self.server.get_movies(title, year)

    def refresh_library_by_items(self, items):
        """
        按类型、名称、年份来刷新媒体库
        :param items: 已识别的需要刷新媒体库的媒体信息列表
        """
        if not self.server:
            return
        return self.server.refresh_library_by_items(items)

    def get_libraries(self):
        """
        获取媒体服务器所有媒体库列表
        """
        if not self.server:
            return []
        return self.server.get_libraries()

    def get_items(self, parent):
        """
        获取媒体库中的所有媒体
        :param parent: 上一级的ID
        """
        if not self.server:
            return []
        return self.server.get_items(parent)

    def sync_mediaserver(self, expected_type=None, include_specs=False, *, export_mount=None, scheduled=False):
        """
        同步媒体库所有数据到本地数据库
        """
        with lock:
            server = self.server
            if not server or (expected_type and server.server_type != expected_type.value):
                if include_specs:
                    self.progress.start("mediasync")
                    self.progress.update(ptype="mediasync", text="媒体服务器暂不可用")
                    self.progress.end("mediasync")
                return
            log.info("【MediaServer】开始同步媒体库数据...")
            self.progress.start("mediasync")
            self.progress.update(ptype="mediasync", text="请稍候...")
            try:
                mounted = server.server_type == MediaServerType.CLOUDDRIVE.value
                if export_mount is not None and (not mounted or export_mount is not server):
                    raise RuntimeError("挂载来源已变更，请重新确认")
                # Only the interval job inherits the administrator's setting.
                # Other calls, including ordinary library users, remain read-only.
                if mounted and scheduled and server.auto_writeback:
                    export_mount = server
                if export_mount is not None:
                    server.last_export = None
                medias_count = server.get_medias_count()
                if not medias_count:
                    raise RuntimeError("无法获取媒体库数量")
                total_media_count = (medias_count.get("MovieCount") or 0) \
                    + (medias_count.get("SeriesCount") or 0)
                libraries = server.get_libraries()
                if total_media_count and not libraries:
                    raise RuntimeError("媒体库列表为空，取消本次同步")

                snapshot = {}
                with_specs = include_specs and hasattr(server, "library_tracks")
                limit = 60 if with_specs else 70 if export_mount is not None else 99
                for index, library in enumerate(libraries):
                    self.progress.update(
                        ptype="mediasync",
                        text="正在获取 %s 数据..." % library.get("name")
                    )
                    for item in server.get_items(library.get("id")):
                        if not item or item.get("id") is None:
                            continue
                        snapshot[str(item.get("id"))] = item
                        if mounted:
                            if self.server is not server:
                                raise RuntimeError("CloudDrive 挂载来源已变更")
                            value = limit * (index + item["scan_fraction"]) / len(libraries)
                            self.progress.update(ptype="mediasync", value=round(value, 1),
                                                 text="已核对 %s 项" % len(snapshot))
                        elif total_media_count:
                            self.progress.update(
                                ptype="mediasync",
                                value=min(limit, round(limit * len(snapshot) / total_media_count, 1)),
                                text="正在获取 %s，已获取：%s / %s ..." % (
                                    library.get("name"), len(snapshot), total_media_count
                                )
                            )

                if total_media_count and not snapshot:
                    raise RuntimeError("媒体库快照为空，取消本次同步")

                if mounted and self.server is not server:
                    raise RuntimeError("CloudDrive 挂载来源已变更")
                if with_specs:
                    from app.library_specs import index_tracks
                    self.progress.update(ptype="mediasync", value=60, text="正在核对影音规格")
                    revisions = index_tracks(snapshot, server.library_tracks, self.progress)

                sync_result = self.mediadb.sync_snapshot(
                    server_type=server.server_type,
                    items=snapshot.values()
                )
                if export_mount is not None:
                    from app.media.cloud_sidecars import export_missing
                    server.last_export = export_missing(snapshot.values(), self.progress, lambda: self.server is server)
                if with_specs or any(sync_result.get(k) for k in ("added_count", "updated_count", "deleted_count")):
                    from app import subtitle_index
                    subtitle_index.library_synced(server.server_type, revisions if with_specs else None)
                if not with_specs and server.server_type == MediaServerType.JELLYFIN.value:
                    self._sync_movie_specs(server)
                library_search.invalidate()
                from app.activity_monitor import library_synced
                library_synced(server, snapshot.values())
                if server.server_type == MediaServerType.JELLYFIN.value:
                    try:
                        from app.film_favorites import sync_pending_favorites
                        sync_pending_favorites(snapshot.values())
                    except Exception as exc:
                        log.warn(f"【收藏】暂时无法同步待入库收藏：{type(exc).__name__}")
                total_count = sync_result.get("total_count")
                self.progress.update(
                    ptype="mediasync",
                    value=100,
                    text="媒体库数据同步完成，同步数量：%s" % total_count
                )
                log.info(
                    "【MediaServer】媒体库数据同步完成，总数：%s，新增：%s，更新：%s，删除：%s" % (
                        total_count,
                        sync_result.get("added_count"),
                        sync_result.get("updated_count"),
                        sync_result.get("deleted_count")
                    )
                )
                return sync_result
            except Exception as e:
                ExceptionUtils.exception_traceback(e)
                self.progress.update(ptype="mediasync", text="媒体库数据同步失败：%s" % str(e))
                log.error("【MediaServer】媒体库数据同步失败：%s" % str(e))
                return None
            finally:
                self.progress.end("mediasync")

    def _sync_movie_specs(self, server, retry=None, attempt=0):
        """Run under the sync lock, never hold it while waiting for Jellyfin to analyze a file."""
        from app.library_specs import movie_spec_batches

        try:
            pending = self.mediadb.pending_movie_specs(server.server_type)
            targets = {key: row for key, row in pending.items()
                       if row not in self._waiting_movies and (retry is None or row in retry)}
        except Exception as exc:
            log.warn(f"【MediaServer】无法读取待补全的电影：{type(exc).__name__}")
            return
        if not targets or self._server is not server:
            return
        try:
            for ready in movie_spec_batches(targets, server.library_tracks):
                if self._server is not server:
                    return
                self.mediadb.fill_movie_specs(server.server_type, targets, ready)
                for key in ready:
                    targets.pop(key)
                log.info(f"【MediaServer】已获取 {len(ready)} 部电影的影音规格")
        except Exception as exc:
            log.warn(f"【MediaServer】电影规格读取或保存失败：{type(exc).__name__}")
        if not targets:
            return
        if attempt >= len(self.MOVIE_RETRY_DELAYS):
            log.warn(f"【MediaServer】{len(targets)} 部电影规格仍未就绪，下次同步再检查")
            return
        delay = self.MOVIE_RETRY_DELAYS[attempt]
        batch = set(targets.values())
        timer = threading.Timer(delay, self._retry_movie_specs, args=(server, batch, attempt + 1))
        timer.daemon = True
        timer.start()
        self._waiting_movies.update(batch)
        log.info(f"【MediaServer】{len(batch)} 部电影规格待补全，{delay} 秒后重试")

    def _retry_movie_specs(self, server, batch, attempt):
        with lock:
            if self._server is server:
                self._waiting_movies.difference_update(batch)
                self._sync_movie_specs(server, batch, attempt)

    def check_item_exists(self, title, year=None, tmdbid=None):
        """
        检查媒体库是否已存在某项目，非实时同步数据，仅用于展示
        """
        return self.mediadb.exists(server_type=self._server_type.value,
                                   title=title,
                                   year=year,
                                   tmdbid=tmdbid)

    def get_mediasync_status(self):
        """
        获取当前媒体库同步状态
        """
        status = self.mediadb.get_statistics(server_type=self._server_type.value)
        if not status:
            return {}
        else:
            return {"movie_count": status.MOVIE_COUNT, "tv_count": status.TV_COUNT, "time": status.UPDATE_TIME}

    def get_iteminfo(self, itemid):
        """
        根据ItemId从媒体服务器查询项目详情
        :param itemid: 在Emby中的ID
        :return: 图片对应在TMDB中的URL
        """
        if not self.server:
            return None
        return self.server.get_iteminfo(itemid)

    def get_playing_sessions(self):
        """
        获取正在播放的会话
        """
        if not self.server:
            return None
        return self.server.get_playing_sessions()
