import json
import os
import re
import time
from datetime import datetime
from threading import Lock
from urllib import parse

from pkg_resources import parse_version as v

import log
import qbittorrentapi
from app.download_state import torrent_state
from app.downloader.client._base import _IDownloadClient
from app.downloader.qbittorrent_storage import qbit_access_path
from app.utils import ExceptionUtils, StringUtils
from app.utils.types import DownloaderType
from config import Config


class Qbittorrent(_IDownloadClient):
    schema = "qbittorrent"
    client_type = DownloaderType.QB.value
    _client_config = {}

    _force_upload = False
    _auto_management = False
    qbc = None
    ver = None
    host = None
    port = None
    username = None
    password = None

    # Mirrors the states included by qBittorrent's "downloading" filter.
    _download_states = frozenset({"downloading", "metaDL", "forcedMetaDL", "stalledDL", "checkingDL",
                                  "stoppedDL", "pausedDL", "queuedDL", "forcedDL"})
    _progress_fields = frozenset({"name", "state", "tags", "progress", "dlspeed", "upspeed", "eta", "priority"})

    def __init__(self, config=None):
        self._connect_lock = Lock()
        self._retry_at = None
        self._download_rid = 0
        self._download_torrents = {}
        if config:
            self._client_config = config
        else:
            self._client_config = Config().get_config('qbittorrent')
        self.init_config()
        self.connect()

    def init_config(self):
        if self._client_config:
            self.host = self._client_config.get('qbhost')
            self.port = int(self._client_config.get('qbport')) if str(self._client_config.get('qbport')).isdigit() else 0
            self.username = self._client_config.get('qbusername')
            self.password = self._client_config.get('qbpassword')
            # 强制做种开关
            self._force_upload = self._client_config.get('force_upload')
            # 自动管理模式开关
            self._auto_management = self._client_config.get('auto_management')

    @classmethod
    def match(cls, ctype):
        return True if ctype in [cls.schema, cls.client_type] else False

    def connect(self):
        if self.host and self.port:
            self._retry_at = None
            self._download_rid = 0
            self._download_torrents.clear()
            self.qbc = self.__login_qbittorrent()

    def _ensure_connected(self):
        # The queue and activity monitors share this client even if its first login failed.
        if self.qbc is None:
            with self._connect_lock:
                if self._retry_at is not None and time.monotonic() >= self._retry_at:
                    self.connect()
        return self.qbc is not None

    def __login_qbittorrent(self):
        """
        连接qbittorrent
        :return: qbittorrent对象
        """
        try:
            # 登录
            qbt = qbittorrentapi.Client(host=self.host,
                                        port=self.port,
                                        username=self.username,
                                        password=self.password,
                                        VERIFY_WEBUI_CERTIFICATE=False,
                                        REQUESTS_ARGS={'timeout': (10, 30)})
            qbt.auth_log_in()
            self.ver = qbt.app_version()
            return qbt
        except (qbittorrentapi.LoginFailed, qbittorrentapi.HTTP4XXError) as err:
            # Repeated login attempts with rejected credentials can trigger an IP ban.
            log.error(f"【{self.client_type}】qBittorrent 拒绝连接：{type(err).__name__}")
        except (qbittorrentapi.APIConnectionError, OSError) as err:
            self._retry_at = time.monotonic() + 10
            log.warn(f"【{self.client_type}】qBittorrent 暂时无法连接，稍后自动重试：{type(err).__name__}")
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            log.error(f"【{self.client_type}】qBittorrent连接出错：{str(err)}")
            return None

    def get_status(self):
        if not self._ensure_connected():
            return False
        try:
            return True if self.qbc.transfer_info() else False
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False

    def get_torrents(self, ids=None, status=None, tag=None):
        """
        获取种子列表
        return: 种子列表, 是否发生异常
        """
        if not self._ensure_connected():
            return [], True
        try:
            torrents = self.qbc.torrents_info(torrent_hashes=ids, status_filter=status, tag=tag)
            if self.is_ver_less_4_4():
                torrents = self.filter_torrent_by_tag(torrents, tag=tag)
            return torrents or [], False
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return [], True

    def get_completed_torrents(self, tag=None):
        """
        获取已完成的种子
        return: 种子列表, 是否发生异常
        """
        torrents, _ = self.get_torrents(status=["completed"], tag=tag)
        return torrents

    def get_downloading_torrents(self, tag=None):
        """
        获取正在下载的种子
        return: 种子列表, 是否发生异常
        """
        torrents, _ = self.get_torrents(status=["downloading"], tag=tag)
        return torrents

    def remove_torrents_tag(self, ids, tag):
        """
        移除种子Tag
        :param ids: 种子Hash列表
        :param tag: 标签内容
        """
        try:
            return self.qbc.torrents_delete_tags(torrent_hashes=ids, tags=tag)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False

    def set_torrents_status(self, ids, tags=None):
        if not self.qbc:
            return
        try:
            # 打标签
            self.qbc.torrents_add_tags(tags="已整理", torrent_hashes=ids)
            # 超级做种
            if self._force_upload:
                self.qbc.torrents_set_force_start(enable=True, torrent_hashes=ids)
            log.info(f"【{self.client_type}】设置qBittorrent种子状态成功")
        except Exception as err:
            ExceptionUtils.exception_traceback(err)

    def torrents_set_force_start(self, ids):
        """
        设置强制作种
        """
        try:
            self.qbc.torrents_set_force_start(enable=True, torrent_hashes=ids)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)

    def get_transfer_task(self, tag):
        # 处理下载完成的任务
        torrents = self.get_completed_torrents(tag=tag)
        trans_tasks = []
        for torrent in torrents:
            if torrent_state(torrent, qb=True).activity != "complete":
                continue
            # 判断标签是否包含"已整理"
            if torrent.get("tags") and "已整理" in torrent.get("tags"):
                continue
            path = torrent.get("save_path")
            if not path:
                continue
            content_path = torrent.get("content_path")
            if content_path:
                trans_name = content_path.replace(path, "")
                if trans_name.startswith('/') or trans_name.startswith('\\'):
                    trans_name = trans_name[1:]
            else:
                trans_name = torrent.get('name')
            true_path = self.get_replace_path(path)
            trans_tasks.append(
                {'path': os.path.join(true_path, trans_name).replace("\\", "/"), 'id': torrent.get('hash'),
                 'added': torrent.get('added_on')})
        return trans_tasks

    @staticmethod
    def get_replace_path(path):
        mapped = _IDownloadClient.get_replace_path(path)
        if path and mapped == os.path.normpath(path):
            return qbit_access_path(mapped)
        return mapped

    def get_remove_torrents(self, config=None):
        if not config:
            return []
        remove_torrents = []
        remove_torrents_ids = []
        torrents, error_flag = self.get_torrents(tag=config.get("filter_tags"))
        if error_flag:
            return []
        ratio = config.get("ratio")
        # 做种时间 单位：小时
        seeding_time = config.get("seeding_time")
        # 大小 单位：GB
        size = config.get("size")
        minsize = size[0] * 1024 * 1024 * 1024 if size else 0
        maxsize = size[-1] * 1024 * 1024 * 1024 if size else 0
        # 平均上传速度 单位 KB/s
        upload_avs = config.get("upload_avs")
        savepath_key = config.get("savepath_key")
        tracker_key = config.get("tracker_key")
        qb_state = config.get("qb_state")
        qb_category = config.get("qb_category")
        for torrent in torrents:
            date_done = torrent.completion_on if torrent.completion_on > 0 else torrent.added_on
            date_now = int(time.mktime(datetime.now().timetuple()))
            torrent_seeding_time = date_now - date_done if date_done else 0
            torrent_upload_avs = torrent.uploaded / torrent_seeding_time if torrent_seeding_time else 0
            if ratio and torrent.ratio <= ratio:
                continue
            if seeding_time and torrent_seeding_time <= seeding_time * 3600:
                continue
            if size and (torrent.size >= maxsize or torrent.size <= minsize):
                continue
            if upload_avs and torrent_upload_avs >= upload_avs * 1024:
                continue
            if savepath_key and not re.findall(savepath_key, torrent.save_path, re.I):
                continue
            if tracker_key and not re.findall(tracker_key, torrent.tracker, re.I):
                continue
            if qb_state and torrent.state not in qb_state:
                continue
            if qb_category and torrent.category not in qb_category:
                continue
            remove_torrents.append({
                "id": torrent.hash,
                "name": torrent.name,
                "site": parse.urlparse(torrent.tracker).netloc.split(".")[-2] if torrent.tracker else "",
                "size": torrent.size
            })
            remove_torrents_ids.append(torrent.hash)
        if config.get("samedata") and remove_torrents:
            remove_torrents_plus = []
            for remove_torrent in remove_torrents:
                name = remove_torrent.get("name")
                size = remove_torrent.get("size")
                for torrent in torrents:
                    if torrent.name == name and torrent.size == size and torrent.hash not in remove_torrents_ids:
                        remove_torrents_plus.append({
                            "id": torrent.hash,
                            "name": torrent.name,
                            "site": parse.urlparse(torrent.tracker).netloc.split(".")[-2],
                            "size": torrent.size
                        })
            remove_torrents_plus += remove_torrents
            return remove_torrents_plus
        return remove_torrents

    def __get_last_add_torrentid_by_tag(self, tag, status=None):
        """
        根据种子的下载链接获取下载中或暂停的钟子的ID
        :return: 种子ID
        """
        try:
            torrents, _ = self.get_torrents(status=status, tag=tag)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return None
        if torrents:
            return torrents[0].get("hash")
        else:
            return None

    def get_torrent_id_by_tag(self, tag, status=None):
        """
        通过标签多次尝试获取刚添加的种子ID，并移除标签
        """
        torrent_id = None
        # QB添加下载后需要时间，重试5次每次等待5秒
        for i in range(1, 6):
            time.sleep(5)
            torrent_id = self.__get_last_add_torrentid_by_tag(tag=tag,
                                                              status=status)
            if torrent_id is None:
                continue
            else:
                self.remove_torrents_tag(torrent_id, tag)
                break
        return torrent_id

    def add_torrent(self,
                    content,
                    is_paused=False,
                    download_dir=None,
                    tag=None,
                    category=None,
                    content_layout=None,
                    upload_limit=None,
                    download_limit=None,
                    ratio_limit=None,
                    seeding_time_limit=None,
                    cookie=None
                    ):
        """
        添加种子
        :param content: 种子urls或文件
        :param is_paused: 添加后暂停
        :param tag: 标签
        :param download_dir: 下载路径
        :param category: 分类
        :param content_layout: 布局
        :param upload_limit: 上传限速 Kb/s
        :param download_limit: 下载限速 Kb/s
        :param ratio_limit: 分享率限制
        :param seeding_time_limit: 做种时间限制
        :param cookie: 站点Cookie用于辅助下载种子
        :return: bool
        """
        if not self.qbc or not content:
            return False
        if isinstance(content, str):
            urls = content
            torrent_files = None
        else:
            urls = None
            torrent_files = content
        if download_dir:
            save_path = download_dir
        else:
            save_path = None
        if not category:
            category = None
        if tag:
            tags = tag
        else:
            tags = None
        if not content_layout:
            content_layout = None
        if upload_limit:
            upload_limit = int(upload_limit) * 1024
        else:
            upload_limit = None
        if download_limit:
            download_limit = int(download_limit) * 1024
        else:
            download_limit = None
        if ratio_limit:
            ratio_limit = round(float(ratio_limit), 2)
        else:
            ratio_limit = None
        if seeding_time_limit:
            seeding_time_limit = int(seeding_time_limit)
        else:
            seeding_time_limit = None
        try:
            if self._auto_management:
                use_auto_torrent_management = True
            else:
                use_auto_torrent_management = False
            # qBittorrent 5 renamed paused to stopped. Pass it on the add
            # request itself so a paused task cannot start before a second call.
            state = ({"stopped": "true" if is_paused else "false"}
                     if self.ver and v(self.ver) >= v("5.0") else {"is_paused": is_paused})
            qbc_ret = self.qbc.torrents_add(urls=urls,
                                            torrent_files=torrent_files,
                                            save_path=save_path,
                                            category=category,
                                            tags=tags,
                                            content_layout=content_layout,
                                            upload_limit=upload_limit,
                                            download_limit=download_limit,
                                            ratio_limit=ratio_limit,
                                            seeding_time_limit=seeding_time_limit,
                                            use_auto_torrent_management=use_auto_torrent_management,
                                            cookie=cookie,
                                            **state)
            if isinstance(qbc_ret, str) and qbc_ret.lstrip().startswith("{"):
                # 5.3 reports per-request failures even with HTTP 200.
                result = json.loads(qbc_ret)
                return not result.get("failure_count")
            return "fails" not in str(qbc_ret).lower()
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False

    def _set_running(self, ids, running):
        if not self.qbc or not ids:
            return False
        try:
            if self.ver and v(self.ver) >= v("5.0"):
                # The bundled API client still calls the removed pause/resume routes.
                # Keep its authenticated session and only send the requested hashes.
                hashes = ids if isinstance(ids, str) else "|".join(ids)
                if not hashes.strip():
                    return False
                response = self.qbc._post(_name="torrents", _method="start" if running else "stop",
                                          data={"hashes": hashes})
                return response.ok
            action = self.qbc.torrents_resume if running else self.qbc.torrents_pause
            return action(torrent_hashes=ids)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False

    def start_torrents(self, ids):
        return self._set_running(ids, True)

    def stop_torrents(self, ids):
        return self._set_running(ids, False)

    def delete_torrents(self, delete_file, ids):
        if not self.qbc:
            return False
        if not ids:
            return False
        try:
            ret = self.qbc.torrents_delete(delete_files=delete_file, torrent_hashes=ids)
            return ret
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False

    def get_files(self, tid):
        try:
            return self.qbc.torrents_files(torrent_hash=tid)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return None

    def set_files(self, **kwargs):
        """
        设置下载文件的状态，priority为0为不下载，priority为1为下载
        """
        if not kwargs.get("torrent_hash") or not kwargs.get("file_ids"):
            return False
        try:
            self.qbc.torrents_file_priority(torrent_hash=kwargs.get("torrent_hash"),
                                            file_ids=kwargs.get("file_ids"),
                                            priority=kwargs.get("priority"))
            return True
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False

    def set_torrent_tag(self, **kwargs):
        pass

    def get_download_dirs(self):
        if not self._ensure_connected():
            return []
        ret_dirs = []
        try:
            categories = self.qbc.torrents_categories(requests_args={'timeout': (5, 10)}) or {}
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return []
        for category in categories.values():
            if category and category.get("savePath") and category.get("savePath") not in ret_dirs:
                ret_dirs.append(category.get("savePath"))
        return ret_dirs

    def set_uploadspeed_limit(self, ids, limit):
        """
        设置上传限速，单位bytes/sec
        """
        if not self.qbc:
            return
        if not ids or not limit:
            return
        self.qbc.torrents_set_upload_limit(limit=int(limit),
                                           torrent_hashes=ids)

    def set_downloadspeed_limit(self, ids, limit):
        """
        设置下载限速，单位bytes/sec
        """
        if not self.qbc:
            return
        if not ids or not limit:
            return
        self.qbc.torrents_set_download_limit(limit=int(limit),
                                             torrent_hashes=ids)

    def is_ver_less_4_4(self):
        return v(self.ver) < v("v4.4.0")

    @staticmethod
    def filter_torrent_by_tag(torrents, tag):
        if not tag:
            return torrents
        if not isinstance(tag, list):
            tag = [tag]
        results = []
        for torrent in torrents:
            include_flag = True
            for t in tag:
                if t and t not in torrent.get("tags"):
                    include_flag = False
                    break
            if include_flag:
                results.append(torrent)
        return results

    def change_torrent(self, **kwargs):
        """
        修改种子状态
        """
        pass

    def get_downloading_progress(self, tag=None, *, web=False, sync=False):
        """
        获取正在下载的种子进度
        """
        Torrents = self._sync_downloading_torrents(tag) if web and sync else None
        if Torrents is None:
            if web:
                Torrents, failed = self.get_torrents(status=["downloading"], tag=tag)
                if failed:
                    raise ConnectionError("读取 qBittorrent 下载任务失败")
            else:
                Torrents = self.get_downloading_torrents(tag=tag)
        DispTorrents = []
        for torrent in Torrents:
            # 进度
            progress = round((torrent.get('progress') or 0) * 100, 1)
            row = {'id': torrent.get('hash'), 'name': torrent.get('name'), 'progress': progress}
            if web:
                row['priority'] = torrent.get('priority') or 0
            torrent_state = torrent.get('state')
            if torrent_state == 'pausedDL' or (web and torrent_state == 'stoppedDL'):
                row.update(state="Stoped", speed="已暂停")
            elif web and torrent_state == 'queuedDL':
                row.update(state="Queued", speed="排队中")
            else:
                _dlspeed = StringUtils.str_filesize(torrent.get('dlspeed') or 0)
                _upspeed = StringUtils.str_filesize(torrent.get('upspeed') or 0)
                eta = torrent.get('eta') or 0
                time_left = StringUtils.str_timelong(eta) if progress < 100 else ""
                speed = "↓%sB/s ↑%sB/s" % (_dlspeed, _upspeed)
                if progress < 100:
                    speed += f" {time_left}"
                row.update(state="Downloading", speed=speed)
                if web:
                    row['download_speed'] = f"{str(_dlspeed).removesuffix('B')}B/s"
                    row['upload_speed'] = f"{str(_upspeed).removesuffix('B')}B/s"
                    # qBittorrent reports 100 days when it cannot estimate the ETA.
                    row['eta_text'] = time_left if 0 < eta < 8640000 else ""
            DispTorrents.append(row)
        return DispTorrents

    def _sync_downloading_torrents(self, tag):
        if not self.qbc:
            return None
        try:
            update = self.qbc.sync_maindata(rid=self._download_rid, requests_args={'timeout': (3, 5)})
            if 'rid' not in update or (not self._download_rid and not update.get('full_update')):
                raise ValueError("Incomplete qBittorrent sync response")
            if update.get('full_update'):
                self._download_torrents.clear()
            for key, changed in update.get('torrents', {}).items():
                torrent = self._download_torrents.setdefault(key, {'hash': key})
                torrent.update({field: value for field, value in changed.items() if field in self._progress_fields})
            for key in update.get('torrents_removed', []):
                self._download_torrents.pop(key, None)
            self._download_rid = update['rid']
            tags = set(tag or ())
            return [torrent for torrent in self._download_torrents.values()
                    if torrent.get('state') in self._download_states
                    and tags.issubset(value.strip() for value in (torrent.get('tags') or '').split(','))]
        except Exception as err:
            self._download_rid = 0
            self._download_torrents.clear()
            log.debug(f"【qBittorrent】增量进度同步失败：{type(err).__name__}")
            return None

    def set_speed_limit(self, download_limit=None, upload_limit=None):
        """
        设置速度限制
        """
        if not self.qbc:
            return
        try:
            if self.qbc.transfer.upload_limit != upload_limit:
                self.qbc.transfer.upload_limit = upload_limit
            if self.qbc.transfer.download_limit != download_limit:
                self.qbc.transfer.download_limit = download_limit
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return False
