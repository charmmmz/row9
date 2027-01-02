import os
import pickle
import tempfile
import time
from enum import Enum
from threading import RLock

from app.utils import ExceptionUtils
from app.utils.commons import singleton
from config import Config

lock = RLock()

CACHE_EXPIRE_TIMESTAMP_STR = "cache_expire_timestamp"
EXPIRE_TIMESTAMP = 7 * 24 * 3600


@singleton
class MetaHelper(object):
    """
    {
        "id": '',
        "title": '',
        "year": '',
        "type": MediaType
    }
    """
    _meta_data = {}

    _meta_path = None
    _tmdb_cache_expire = False

    def __init__(self):
        self.init_config()

    def init_config(self):
        laboratory = Config().get_config('laboratory')
        if laboratory:
            self._tmdb_cache_expire = laboratory.get("tmdb_cache_expire")
        self._meta_path = os.path.join(Config().get_config_path(), 'tmdb.dat')
        self._meta_data = self.__load_meta_data(self._meta_path)

    def clear_meta_data(self):
        """
        清空所有TMDB缓存
        """
        with lock:
            self._meta_data = {}

    def get_meta_data_path(self):
        """
        返回TMDB缓存文件路径
        """
        return self._meta_path

    def get_meta_data_by_key(self, key):
        """
        根据KEY值获取缓存值
        """
        with lock:
            info = self._meta_data.get(key)
            if not info:
                return {}
            now = int(time.time())
            if self._expired(info, now):
                self._meta_data.pop(key)
                return {}
            info[CACHE_EXPIRE_TIMESTAMP_STR] = now + EXPIRE_TIMESTAMP
            return info.copy()

    def _expired(self, info, now):
        expire = info.get(CACHE_EXPIRE_TIMESTAMP_STR)
        return self._tmdb_cache_expire and expire and now >= expire

    def dump_meta_data(self, search, page, num):
        """
        分页获取当前缓存列表
        @param search: 检索的缓存key
        @param page: 页码
        @param num: 单页大小
        @return: 总数, 缓存列表
        """
        if page == 1:
            begin_pos = 0
        else:
            begin_pos = (page - 1) * num

        with lock:
            search_metas = [(k, {
                "id": v.get("id"),
                "title": v.get("title"),
                "year": v.get("year"),
                "media_type": v.get("type").value if isinstance(v.get("type"), Enum) else v.get("type"),
                "poster_path": v.get("poster_path"),
                "backdrop_path": v.get("backdrop_path")
            },  str(k).replace("[电影]", "").replace("[电视剧]", "").replace("[未知]", "").replace("-None", ""))
                for k, v in self._meta_data.items() if search.lower() in k.lower() and v.get("id") != 0]
            return len(search_metas), search_metas[begin_pos: begin_pos + num]

    def delete_meta_data(self, key):
        """
        删除缓存信息
        @param key: 缓存key
        @return: 被删除的缓存内容
        """
        with lock:
            return self._meta_data.pop(key, None)

    def delete_meta_data_by_tmdbid(self, tmdbid):
        """
        清空对应TMDBID的所有缓存记录，以强制更新TMDB中最新的数据
        """
        for key in list(self._meta_data):
            if str(self._meta_data.get(key, {}).get("id")) == str(tmdbid):
                with lock:
                    self._meta_data.pop(key)

    def delete_unknown_meta(self):
        """
        清除未识别的缓存记录，以便重新检索TMDB
        """
        for key in list(self._meta_data):
            if str(self._meta_data.get(key, {}).get("id")) == '0':
                with lock:
                    self._meta_data.pop(key)

    def modify_meta_data(self, key, title):
        """
        删除缓存信息
        @param key: 缓存key
        @param title: 标题
        @return: 被修改后缓存内容
        """
        with lock:
            if self._meta_data.get(key):
                self._meta_data[key]['title'] = title
                self._meta_data[key][CACHE_EXPIRE_TIMESTAMP_STR] = int(time.time()) + EXPIRE_TIMESTAMP
            return self._meta_data.get(key)

    @staticmethod
    def __load_meta_data(path):
        """
        从文件中加载缓存
        """
        try:
            if os.path.exists(path):
                with open(path, 'rb') as f:
                    data = pickle.load(f)
                return data
            return {}
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            return {}

    def update_meta_data(self, meta_data):
        """
        新增或更新缓存条目
        """
        if not meta_data:
            return
        with lock:
            for key, item in meta_data.items():
                if not self._meta_data.get(key):
                    item[CACHE_EXPIRE_TIMESTAMP_STR] = int(time.time()) + EXPIRE_TIMESTAMP
                    self._meta_data[key] = item

    def save_meta_data(self, force=False):
        """
        保存缓存数据到文件
        """
        # Saving already visits every entry. Prune expired IDs in the same
        # pass and persist refreshed timestamps even if the keys did not change.
        with lock:
            now = int(time.time())
            saved = {}
            for key, info in list(self._meta_data.items()):
                if self._expired(info, now):
                    self._meta_data.pop(key)
                    continue
                if not info.get(CACHE_EXPIRE_TIMESTAMP_STR):
                    info[CACHE_EXPIRE_TIMESTAMP_STR] = now + EXPIRE_TIMESTAMP
                if str(info.get("id")) != "0":
                    saved[key] = info
            if not force and self.__load_meta_data(self._meta_path) == saved:
                return
            with tempfile.TemporaryDirectory(dir=os.path.dirname(self._meta_path), prefix=".tmdb-") as staging:
                path = os.path.join(staging, "tmdb.dat")
                with open(path, "wb") as tmp:
                    pickle.dump(saved, tmp, pickle.HIGHEST_PROTOCOL)
                os.replace(path, self._meta_path)
