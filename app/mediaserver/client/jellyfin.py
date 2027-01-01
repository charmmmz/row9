import re
import time
import requests
from pathlib import PurePath
from urllib.parse import quote, urlencode

import log
from config import Config
from app.mediaserver.client._base import _IMediaClient
from app.utils.types import MediaServerType
from app.utils import RequestUtils, SystemUtils, ExceptionUtils


class Jellyfin(_IMediaClient):
    schema = "jellyfin"
    server_type = MediaServerType.JELLYFIN.value
    _client_config = {}

    _apikey = None
    _host = None
    _user = None

    def __init__(self, config=None):
        if config:
            self._client_config = config
        else:
            self._client_config = Config().get_config('jellyfin')
        self.init_config()

    def init_config(self):
        self._subtitle_plugin = None
        if self._client_config:
            self._host = self._client_config.get('host')
            if self._host:
                if not self._host.startswith('http'):
                    self._host = "http://" + self._host
                if not self._host.endswith('/'):
                    self._host = self._host + "/"
            self._apikey = self._client_config.get('api_key')
            if self._host and self._apikey:
                self._user = self.get_admin_user()

    @staticmethod
    def auth_headers(api_key):
        token = quote(api_key, safe="")
        return {
            "Authorization": (
                'MediaBrowser Client="NAStool", Device="NAS", DeviceId="nastool", '
                f'Version="1.0", Token="{token}"'
            )
        }

    def _request(self):
        return RequestUtils(headers=self.auth_headers(self._apikey))

    def has_open_subtitles(self):
        """Only check installed plugins, never search on listing or sync polling."""
        if not self._host or not self._apikey:
            return False
        if self._subtitle_plugin and self._subtitle_plugin[0] > time.monotonic():
            return self._subtitle_plugin[1]
        try:
            response = requests.get(self._host + "Plugins", headers=self.auth_headers(self._apikey),
                                    timeout=(2, 3), allow_redirects=False)
            if response.status_code != 200:
                return False
            enabled = any(p.get("Status") == "Active" and p.get("Name") in ("Open Subtitles", "OpenSubtitles")
                          for p in response.json() if isinstance(p, dict))
        except (requests.RequestException, ValueError, TypeError):
            return False
        self._subtitle_plugin = (time.monotonic() + 120, enabled)
        return enabled

    def search_chinese_subtitles(self, item_id):
        if not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
            raise ValueError("无效的字幕搜索条目")
        response = requests.get(self._host + f"Items/{item_id}/RemoteSearch/Subtitles/zho",
                                params={"isPerfectMatch": "false"}, headers=self.auth_headers(self._apikey),
                                timeout=(3, 12), allow_redirects=False)
        if response.status_code != 200:
            raise RuntimeError("Jellyfin 字幕搜索失败")
        rows = response.json()
        if not isinstance(rows, list):
            raise ValueError("Jellyfin 字幕列表无效")
        return rows

    def read_remote_subtitle(self, subtitle_id, limit):
        # Read the stream only. The item download endpoint would write a sidecar itself.
        if not re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,255}", subtitle_id):
            raise ValueError("无效的字幕标识")
        with requests.get(self._host + "Providers/Subtitles/Subtitles/" + subtitle_id,
                          headers=self.auth_headers(self._apikey), stream=True,
                          timeout=(3, 12), allow_redirects=False) as response:
            if response.status_code != 200:
                raise RuntimeError("Jellyfin 字幕下载失败")
            data = bytearray()
            for block in response.iter_content(65536):
                data.extend(block)
                if len(data) > limit:
                    raise ValueError("字幕文件过大")
            return bytes(data)

    def _favorite_request(self, method, user_id, path, **params):
        # Favorites are private. Never fall back to the server's administrator.
        if not self._host or not self._apikey or not re.fullmatch(r"[a-zA-Z0-9-]{1,100}", user_id or ""):
            raise ValueError("Jellyfin 收藏账号不可用")
        response = requests.request(
            method, self._host + path, params={"UserId": user_id, **params},
            headers=self.auth_headers(self._apikey), allow_redirects=False, timeout=(3, 8))
        if response.status_code != 200:
            raise RuntimeError("Jellyfin 收藏请求失败")
        return response.json()

    def favorite_items(self, user_id, ids=None):
        """List favorites, or verify specific candidates in the viewer's accessible library."""
        options = {"Recursive": True, "IncludeItemTypes": "Movie,Series", "Fields": "ProviderIds",
                   "EnableUserData": True, "EnableImages": False, "EnableTotalRecordCount": True}
        if ids is None:
            options["IsFavorite"] = True
        elif not ids:
            return []
        else:
            if not all(re.fullmatch(r"[a-zA-Z0-9-]{1,100}", item_id) for item_id in ids):
                raise ValueError("无效的收藏条目")
            options["Ids"] = ",".join(ids)
        items = []
        while True:
            page = self._favorite_request("GET", user_id, "Items", StartIndex=len(items), Limit=200, **options)
            batch = page["Items"]
            if not isinstance(batch, list) or any(
                    not isinstance((row.get("UserData") or {}).get("IsFavorite"), bool) for row in batch):
                raise ValueError("缺少 Jellyfin 用户收藏状态")
            items.extend(batch)
            if len(items) >= page["TotalRecordCount"]:
                return items
            if not batch:
                raise ValueError("Jellyfin 收藏列表不完整")

    def set_favorite(self, user_id, item_id, favorite):
        if not re.fullmatch(r"[a-zA-Z0-9-]{1,100}", item_id) or type(favorite) is not bool:
            raise ValueError("无效的收藏条目")
        data = self._favorite_request("POST" if favorite else "DELETE", user_id, "UserFavoriteItems/" + item_id)
        if data.get("IsFavorite") is not favorite:
            raise RuntimeError("Jellyfin 未确认收藏状态")

    @classmethod
    def match(cls, ctype):
        return True if ctype in [cls.schema, cls.server_type] else False

    def get_status(self):
        """
        测试连通性
        """
        return True if self.get_medias_count() else False

    def get_web_item_url(self, item_id):
        item_id = str(item_id or "").strip()
        web_host = self._client_config.get("web_host") or self._host
        web_base = self._normalize_web_host(web_host)
        if not item_id or not web_base:
            return ""
        return f"{web_base}/web/index.html#/details?{urlencode({'id': item_id})}"

    def get_user_count(self):
        """
        获得用户数量
        """
        if not self._host or not self._apikey:
            return 0
        req_url = self._host + "Users"
        try:
            res = self._request().get_res(req_url)
            if res:
                return len(res.json())
            else:
                log.error(f"【{self.server_type}】Users 未获取到返回数据")
                return 0
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Users出错：" + str(e))
            return 0

    def get_users(self):
        """
        获取可用于个性化推荐的Jellyfin用户。
        """
        if not self._host or not self._apikey:
            return []
        req_url = "%sUsers" % self._host
        try:
            res = self._request().get_res(req_url)
            if not res or res.status_code != 200:
                return []
            return [
                {
                    "id": str(user.get("Id")),
                    "name": user.get("Name") or "未命名用户",
                    "is_admin": bool((user.get("Policy") or {}).get("IsAdministrator"))
                }
                for user in res.json() or []
                if user and user.get("Id")
            ]
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】查询推荐用户出错：" + str(e))
            return []

    def get_admin_user(self):
        """
        获得管理员用户
        """
        if not self._host or not self._apikey:
            return None
        req_url = self._host + "Users"
        try:
            res = self._request().get_res(req_url)
            if res:
                users = res.json()
                for user in users:
                    if user.get("Policy", {}).get("IsAdministrator"):
                        return user.get("Id")
            else:
                log.error(f"【{self.server_type}】Users 未获取到返回数据")
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Users出错：" + str(e))
        return None

    def get_activity_log(self, num):
        """
        获取Jellyfin活动记录
        """
        if not self._host or not self._apikey:
            return []
        req_url = self._host + "System/ActivityLog/Entries"
        ret_array = []
        try:
            res = self._request().get_res(req_url, params={"Limit": num})
            if res:
                ret_json = res.json()
                items = ret_json.get('Items')
                for item in items:
                    if item.get("Type") == "SessionStarted":
                        event_type = "LG"
                        event_date = re.sub(r'\dZ', 'Z', item.get("Date"))
                        event_str = "%s, %s" % (item.get("Name"), item.get("ShortOverview"))
                        activity = {"type": event_type, "event": event_str,
                                    "date": SystemUtils.get_local_time(event_date)}
                        ret_array.append(activity)
                    if item.get("Type") == "VideoPlayback":
                        event_type = "PL"
                        event_date = re.sub(r'\dZ', 'Z', item.get("Date"))
                        activity = {"type": event_type, "event": item.get("Name"),
                                    "date": SystemUtils.get_local_time(event_date)}
                        ret_array.append(activity)
            else:
                log.error(f"【{self.server_type}】System/ActivityLog/Entries 未获取到返回数据")
                return []
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接System/ActivityLog/Entries出错：" + str(e))
            return []
        return ret_array

    def get_medias_count(self):
        """
        获得电影、电视剧、动漫媒体数量
        :return: MovieCount SeriesCount SongCount
        """
        if not self._host or not self._apikey:
            return None
        req_url = self._host + "Items/Counts"
        try:
            res = self._request().get_res(req_url)
            if res:
                return res.json()
            else:
                log.error(f"【{self.server_type}】Items/Counts 未获取到返回数据")
                return {}
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Items/Counts出错：" + str(e))
            return {}

    def __get_jellyfin_series_id_by_name(self, name, year):
        """
        根据名称查询Jellyfin中剧集的SeriesId
        """
        if not self._host or not self._apikey or not self._user:
            return None
        req_url = f"{self._host}Users/{self._user}/Items"
        params = {"searchTerm": name, "IncludeItemTypes": "Series", "Limit": 10, "Recursive": "true"}
        try:
            res = self._request().get_res(req_url, params=params)
            if res:
                res_items = res.json().get("Items")
                if res_items:
                    for res_item in res_items:
                        if res_item.get('Name') == name and (
                                not year or str(res_item.get('ProductionYear')) == str(year)):
                            return res_item.get('Id')
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Items出错：" + str(e))
            return None
        return ""

    def __get_jellyfin_season_id_by_name(self, name, year, season):
        """
        根据名称查询Jellyfin中剧集和季对应季的Id
        """
        if not self._host or not self._apikey or not self._user:
            return None, None
        series_id = self.__get_jellyfin_series_id_by_name(name, year)
        if series_id is None:
            return None, None
        if not series_id:
            return "", ""
        if not season:
            season = 1
        req_url = f"{self._host}Shows/{series_id}/Seasons"
        try:
            res = self._request().get_res(req_url, params={"userId": self._user})
            if res:
                res_items = res.json().get("Items")
                if res_items:
                    for res_item in res_items:
                        if int(res_item.get('IndexNumber')) == int(season):
                            return series_id, res_item.get('Id')
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Shows/Id/Seasons出错：" + str(e))
            return None, None
        return "", ""

    def get_movies(self, title, year=None):
        """
        根据标题和年份，检查电影是否在Jellyfin中存在，存在则返回列表
        :param title: 标题
        :param year: 年份，为空则不过滤
        :return: 含title、year属性的字典列表
        """
        if not self._host or not self._apikey or not self._user:
            return None
        req_url = f"{self._host}Users/{self._user}/Items"
        params = {"searchTerm": title, "IncludeItemTypes": "Movie", "Limit": 10, "Recursive": "true"}
        try:
            res = self._request().get_res(req_url, params=params)
            if res:
                res_items = res.json().get("Items")
                if res_items:
                    ret_movies = []
                    for res_item in res_items:
                        if res_item.get('Name') == title and (
                                not year or str(res_item.get('ProductionYear')) == str(year)):
                            ret_movies.append(
                                {'title': res_item.get('Name'), 'year': str(res_item.get('ProductionYear'))})
                            return ret_movies
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Items出错：" + str(e))
            return None
        return []

    def __get_jellyfin_tv_episodes(self, title, year=None, tmdb_id=None, season=None):
        """
        根据标题和年份和季，返回Jellyfin中的剧集列表
        :param title: 标题
        :param year: 年份，可以为空，为空时不按年份过滤
        :param tmdb_id: TMDBID
        :param season: 季
        :return: 集号的列表
        """
        if not self._host or not self._apikey or not self._user:
            return None
        # 电视剧
        series_id, season_id = self.__get_jellyfin_season_id_by_name(title, year, season)
        if series_id is None or season_id is None:
            return None
        if not series_id or not season_id:
            return []
        # 验证tmdbid是否相同
        item_tmdbid = self.get_iteminfo(series_id).get("ProviderIds", {}).get("Tmdb")
        if tmdb_id and item_tmdbid:
            if str(tmdb_id) != str(item_tmdbid):
                return []
        req_url = f"{self._host}Shows/{series_id}/Episodes"
        params = {"seasonId": season_id, "userId": self._user, "isMissing": "false"}
        try:
            res_json = self._request().get_res(req_url, params=params)
            if res_json:
                res_items = res_json.json().get("Items")
                exists_episodes = []
                for res_item in res_items:
                    exists_episodes.append(int(res_item.get("IndexNumber")))
                return exists_episodes
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Shows/Id/Episodes出错：" + str(e))
            return None
        return []

    def get_no_exists_episodes(self, meta_info, season, total_num):
        """
        根据标题、年份、季、总集数，查询Jellyfin中缺少哪几集
        :param meta_info: 已识别的需要查询的媒体信息
        :param season: 季号，数字
        :param total_num: 该季的总集数
        :return: 该季不存在的集号列表
        """
        if not self._host or not self._apikey:
            return None
        exists_episodes = self.__get_jellyfin_tv_episodes(meta_info.title, meta_info.year, meta_info.tmdb_id, season)
        if not isinstance(exists_episodes, list):
            return None
        total_episodes = [episode for episode in range(1, total_num + 1)]
        return list(set(total_episodes).difference(set(exists_episodes)))

    def get_image_by_id(self, item_id, image_type):
        """
        根据ItemId从Jellyfin查询图片地址
        :param item_id: 在Emby中的ID
        :param image_type: 图片的类弄地，poster或者backdrop等
        :return: 图片对应在TMDB中的URL
        """
        if not self._host or not self._apikey:
            return None
        req_url = f"{self._host}Items/{item_id}/RemoteImages"
        try:
            res = self._request().get_res(req_url)
            if res:
                images = res.json().get("Images")
                for image in images:
                    if image.get("ProviderName") == "TheMovieDb" and image.get("Type") == image_type:
                        return image.get("Url")
            else:
                log.error(f"【{self.server_type}】Items/RemoteImages 未获取到返回数据")
                return None
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Items/Id/RemoteImages出错：" + str(e))
            return None
        return None

    def refresh_item(self, item_id):
        """Re-read one movie or episode without replacing its artwork."""
        if not self._host or not self._apikey or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
            return False
        url = f"{self._host}Items/{item_id}/Refresh?metadataRefreshMode=Default&imageRefreshMode=None"
        response = self._request().post_res(url, allow_redirects=False)
        return response is not None and 200 <= response.status_code < 300

    def notify_removed(self, path):
        """Report one confirmed removal using the path returned by Jellyfin."""
        if not path or not self._host or not self._apikey:
            return False
        response = self._request().post_res(
            self._host + "Library/Media/Updated",
            json={"Updates": [{"Path": path, "UpdateType": "Deleted"}]}, allow_redirects=False
        )
        return response is not None and 200 <= response.status_code < 300

    def refresh_root_library(self):
        """
        通知Jellyfin刷新整个媒体库
        """
        if not self._host or not self._apikey:
            return False
        req_url = self._host + "Library/Refresh"
        try:
            res = self._request().post_res(req_url)
            if res:
                return True
            else:
                log.info(f"【{self.server_type}】刷新媒体库失败，无法连接Jellyfin！")
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Library/Refresh出错：" + str(e))
            return False

    @staticmethod
    def _refresh_path(item, locations):
        root = PurePath(item.get("target_path") or "")
        directory = PurePath(item.get("directory") or "")
        if (not root.is_absolute() or root == root.parent or root not in directory.parents
                or ".." in directory.parts):
            return None
        candidates = {directory}
        # Two containers may mount /media-N/library/movies as /media-N/movies.
        # Preserve the volume and category, and check the result against Jellyfin.
        if root.parent.name == "library":
            candidates.add(root.parent.parent / root.name / directory.relative_to(root))
        matches = [path for path in candidates if path not in locations
                   and any(parent in locations for parent in path.parents)]
        if len(matches) != 1:
            return None
        # Jellyfin indexes regular movies by file. Reporting just the enclosing
        # directory can make it walk up to the entire category instead.
        filename = item.get("filename")
        if filename is None:
            return str(matches[0])
        if not filename or filename == ".." or PurePath(filename).name != filename:
            return None
        return str(matches[0] / filename)

    def refresh_library_by_items(self, items):
        """Report committed files or disc directories without requesting a library scan."""
        if not items or not self._host or not self._apikey:
            return False
        try:
            libraries = self.__get_sync_data("Library/VirtualFolders")
            locations = set()
            for library in libraries:
                for raw in library.get("Locations") or []:
                    path = PurePath(raw or "")
                    if path.is_absolute() and path != path.parent and ".." not in path.parts:
                        locations.add(path)
            paths = set()
            skipped = 0
            for item in items:
                path = self._refresh_path(item, locations)
                if path:
                    paths.add(path)
                else:
                    skipped += 1
            if skipped:
                log.warn(f"【Jellyfin】{skipped} 个入库路径无法唯一匹配片库，已跳过刷新")
            if not paths:
                return False
            updates = [{"Path": path, "UpdateType": "Created"} for path in sorted(paths)]
            response = self._request().post_res(
                self._host + "Library/Media/Updated", json={"Updates": updates}, allow_redirects=False
            )
            if response is not None and 200 <= response.status_code < 300:
                return not skipped
            log.warn(f"【Jellyfin】入库通知失败，状态码 {getattr(response, 'status_code', '无响应')}")
        except Exception as exc:
            log.warn(f"【Jellyfin】入库通知失败，{type(exc).__name__}")
        return False

    def get_libraries(self):
        """
        获取媒体服务器所有媒体库列表
        """
        if not self._host or not self._apikey:
            return []
        libraries = self.__get_sync_data("Library/VirtualFolders")
        if not isinstance(libraries, list):
            raise RuntimeError("Jellyfin媒体库列表响应无效")
        return [{"id": library["ItemId"], "name": library.get("Name")} for library in libraries]

    def __get_sync_data(self, path, params=None):
        res = self._request().get_res(self._host + path, params=params)
        if res is None or res.status_code != 200:
            status = res.status_code if res is not None else "无响应"
            raise RuntimeError(f"Jellyfin同步查询失败，HTTP状态：{status}")
        return res.json()

    def library_tracks(self, params):
        return self.__get_sync_data(f"Users/{self._user}/Items", params=params)

    def viewer_movie(self, user_id, item_id):
        if not all(re.fullmatch(r"[a-zA-Z0-9-]{1,128}", value) for value in (user_id, item_id)):
            raise ValueError("无效的观看账号或影片编号")
        # The single-item endpoint can retain the viewer's start-of-play state
        # after the user-scoped list already reports the completed play.
        data = self.__get_sync_data(f"Users/{user_id}/Items", params={
            "Ids": item_id, "Recursive": True, "IncludeItemTypes": "Movie",
            "Fields": "ProviderIds,OriginalTitle", "EnableUserData": True,
            "EnableImages": False, "EnableTotalRecordCount": False,
        })
        items = data.get("Items")
        if not isinstance(items, list) or len(items) != 1 or not isinstance(items[0], dict):
            return None
        return items[0]

    def resume_episodes(self, user_id):
        if not user_id or not re.fullmatch(r"[A-Za-z0-9-]+", str(user_id)):
            raise ValueError("无效的 Jellyfin 用户")
        data = self.__get_sync_data(f"Users/{user_id}/Items", params={
            "Recursive": True, "IncludeItemTypes": "Episode", "Filters": "IsResumable",
            "EnableUserData": True, "EnableImages": False, "EnableTotalRecordCount": False,
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": 20,
        })
        return data.get("Items") or []

    def film_episodes(self, series_id, season, *, images=False):
        """Read the selected series by id. Failed lookups must not imply an empty season."""
        if not re.fullmatch(r"[a-zA-Z0-9-]+", str(series_id)):
            raise ValueError("无效的剧集编号")
        primary = images and season is not None
        return self.__get_sync_data(f"Shows/{series_id}/Episodes", params={
            "UserId": self._user, "IsMissing": False, "EnableImages": primary, "EnableUserData": False,
            **({"EnableImageTypes": "Primary", "ImageTypeLimit": 1} if primary else {}),
            **({"Season": season, "Fields": "Path,MediaSources,MediaStreams" + (",Overview" if primary else "")}
               if season is not None else {}),
        })

    def activity_movie_parts(self, movie_id):
        """Jellyfin indexes the first disc as Movie and the remaining files as additional parts."""
        if not re.fullmatch(r"[a-zA-Z0-9-]+", str(movie_id)):
            return []
        data = self.__get_sync_data(f"Videos/{movie_id}/AdditionalParts", params={
            "UserId": self._user, "Fields": "Path", "EnableImages": False, "EnableUserData": False,
        })
        return [item["Path"] for item in data.get("Items", []) if item.get("Path")]

    def activity_episodes(self, series_id, episode):
        return [path for path, _ in self.activity_episode_items(series_id, episode)]

    def activity_episode_items(self, series_id, episode):
        """A series record alone does not confirm that a downloaded episode was indexed."""
        if not re.fullmatch(r"[a-zA-Z0-9-]+", str(series_id)):
            return []
        params = {"UserId": self._user, "IsMissing": False, "Fields": "Path,MediaSources",
                  "EnableImages": False, "EnableUserData": False}
        season = re.match(r"S(\d+)", episode or "")
        if season:
            params["Season"] = int(season[1])
        data = self.__get_sync_data(f"Shows/{series_id}/Episodes", params=params)
        result = []
        for item in data.get("Items", []):
            if item.get("IsMissing") or item.get("LocationType") == "Virtual":
                continue
            for source in [item, *(item.get("MediaSources") or [])]:
                if source.get("Path"):
                    result.append((source["Path"], item.get("Id")))
        return result

    def get_iteminfo(self, itemid):
        """
        获取单个项目详情
        """
        if not itemid:
            return {}
        if not self._host or not self._apikey:
            return {}
        req_url = f"{self._host}Users/{self._user}/Items/{itemid}"
        try:
            res = self._request().get_res(req_url)
            if res and res.status_code == 200:
                return res.json()
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            return {}

    def get_items(self, parent):
        """
        按目录批量获取电影和剧集及其详情。
        """
        if not self._host or not self._apikey or not self._user:
            raise RuntimeError("Jellyfin同步需要服务器地址、API Key和管理员用户")
        if not parent:
            raise RuntimeError("Jellyfin媒体库目录缺少ID")
        # Jellyfin的递归查询会合并位于不同目录的同一剧集，按目录查询保留各自的条目。
        data = self.__get_sync_data(f"Users/{self._user}/Items", params={
            "ParentId": parent,
            "Recursive": False,
            "Fields": "Path,ProviderIds,ParentId,OriginalTitle,DateCreated,Etag",
            "EnableImages": False,
            "EnableUserData": False,
            "EnableTotalRecordCount": True
        })
        results = data.get("Items")
        if not isinstance(results, list) or data.get("TotalRecordCount") != len(results):
            raise RuntimeError("Jellyfin媒体库条目响应不完整")
        for result in results:
            item_id = result["Id"]
            item_type = result["Type"]
            if not item_id or not item_type:
                raise RuntimeError("Jellyfin媒体库条目缺少ID或类型")
            if item_type in ("Movie", "Series"):
                provider_ids = result.get("ProviderIds") or {}
                yield {"id": item_id,
                       "library": result.get("ParentId"),
                       "type": item_type,
                       "title": result.get("Name"),
                       "originalTitle": result.get("OriginalTitle"),
                       "year": result.get("ProductionYear"),
                       "tmdbid": provider_ids.get("Tmdb"),
                       "imdbid": provider_ids.get("Imdb"),
                       "path": result.get("Path"),
                       "dateCreated": result.get("DateCreated"),
                       **({"etag": result["Etag"]} if result.get("Etag") else {}),
                       "json": str(result)}
            elif "Folder" in item_type:
                yield from self.get_items(item_id)

    def get_library_recommendation_data(self, user_id=None, history_limit=50):
        """
        获取馆内电影推荐候选和指定用户的最近观看题材。
        """
        if not self._host or not self._apikey:
            raise RuntimeError("未配置Jellyfin服务器地址或API Key")
        user_id = str(user_id or "").strip()
        if user_id and not re.fullmatch(r"[A-Za-z0-9-]+", user_id):
            raise ValueError("Jellyfin推荐用户ID无效")
        base_path = "Users/%s/Items" % user_id if user_id else "Items"
        params = {
            "Recursive": True,
            "IncludeItemTypes": "Movie",
            "Fields": "Overview,DateCreated,Genres,ProviderIds,OriginalTitle,Etag" + (",Tags" if user_id else ""),
            "EnableImages": False,
            "EnableUserData": bool(user_id),
            "EnableTotalRecordCount": False
        }
        candidates = self.__get_recommendation_items(base_path, params)
        history = []
        if user_id:
            history_params = {
                "Recursive": True,
                "IncludeItemTypes": "Movie",
                "Filters": "IsPlayed",
                "SortBy": "DatePlayed",
                "SortOrder": "Descending",
                "Fields": "Genres,ProviderIds",
                "EnableImages": False,
                "EnableUserData": True,
                "EnableTotalRecordCount": False,
                "Limit": max(1, min(int(history_limit or 50), 100))
            }
            history_params["Fields"] += ",Tags"
            history = self.__get_recommendation_items(base_path, history_params)
        return {
            "candidates": candidates,
            "history": history
        }

    def __get_recommendation_items(self, path, params):
        req_url = "%s%s" % (self._host, path)
        res = self._request().get_res(req_url, params=params)
        if res is None or res.status_code != 200:
            status_code = res.status_code if res is not None else "无响应"
            raise RuntimeError("Jellyfin推荐数据查询失败，HTTP状态：%s" % status_code)
        return [
            self.__normalize_recommendation_item(item if params["EnableUserData"] else dict(item, UserData={}))
            for item in res.json().get("Items") or []
            if item and item.get("Id")
        ]

    @staticmethod
    def __normalize_recommendation_item(item):
        user_data = item.get("UserData") or {}
        provider_ids = item.get("ProviderIds") or {}
        return {
            "id": str(item.get("Id")),
            "title": item.get("Name") or "",
            "original_title": item.get("OriginalTitle") or "",
            "year": item.get("ProductionYear") or "",
            "overview": item.get("Overview") or "",
            "etag": item.get("Etag") or "",
            "genres": item.get("Genres") or [],
            "collection_id": provider_ids.get("TmdbCollection") or item.get("CollectionId"),
            "tags": item.get("Tags") or [],
            "community_rating": item.get("CommunityRating"),
            "critic_rating": item.get("CriticRating"),
            "date_created": item.get("DateCreated") or "",
            "tmdbid": provider_ids.get("Tmdb"),
            "imdbid": provider_ids.get("Imdb"),
            "runtime_ticks": item.get("RunTimeTicks") or 0,
            "is_favorite": bool(user_data.get("IsFavorite")),
            "played": bool(user_data.get("Played")),
            "playback_position_ticks": user_data.get("PlaybackPositionTicks") or 0,
            "last_played_date": user_data.get("LastPlayedDate") or "",
            "play_count": user_data.get("PlayCount") or 0
        }

    def get_playing_sessions(self, *, strict=False):
        if not self._host or not self._apikey:
            if strict:
                raise ConnectionError("未配置 Jellyfin")
            return []
        try:
            response = requests.get(self._host + "Sessions", headers=self.auth_headers(self._apikey),
                                    timeout=(2, 3), allow_redirects=False)
            sessions = response.json() if response.status_code == 200 else None
        except (requests.RequestException, ValueError):
            sessions = None
        if not isinstance(sessions, list):
            if strict:
                raise ConnectionError("无法读取 Jellyfin 播放会话")
            return []
        return [s for s in sessions if isinstance(s, dict) and s.get("NowPlayingItem")]
