import datetime
import os
import re
from urllib.parse import urlencode

import log
from config import Config
from app.mediaserver.client._base import _IMediaClient
from app.utils import RequestUtils, SystemUtils, ExceptionUtils
from app.utils.types import MediaType, MediaServerType


class Emby(_IMediaClient):
    schema = "emby"
    server_type = MediaServerType.EMBY.value
    _client_config = {}

    _apikey = None
    _host = None
    _user = None
    _libraries = []
    _server_id = None

    def __init__(self, config=None):
        if config:
            self._client_config = config
        else:
            self._client_config = Config().get_config('emby')
        self.init_config()

    def init_config(self):
        if self._client_config:
            self._host = self._client_config.get('host')
            if self._host:
                if not self._host.startswith('http'):
                    self._host = "http://" + self._host
                if not self._host.endswith('/'):
                    self._host = self._host + "/"
            self._apikey = self._client_config.get('api_key')
            if self._host and self._apikey:
                self._libraries = self.__get_emby_librarys()
                self._user = self.get_admin_user()

    @classmethod
    def match(cls, ctype):
        return True if ctype in [cls.schema, cls.server_type] else False

    def get_status(self):
        """
        测试连通性
        """
        return True if self.get_medias_count() else False

    def get_web_item_url(self, item_id):
        """
        生成不包含API Key的Emby Web影片详情地址。
        """
        item_id = str(item_id or "").strip()
        if not item_id:
            return ""
        web_host = (self._client_config or {}).get("web_host") or self._host
        web_base = self._normalize_web_host(web_host)
        if not web_base:
            return ""
        query = {"id": item_id}
        server_id = self.__get_server_id()
        if server_id:
            query["serverId"] = server_id
        return "%s/web/index.html#!/item?%s" % (
            web_base,
            urlencode(query)
        )

    def add_to_continue_watching(self, user_id, item_id):
        """
        为指定用户写入一段满足媒体库续播阈值的未完成进度。
        已存在的真实进度不会被覆盖。
        """
        if not self._host or not self._apikey:
            return {"code": 1, "msg": "未配置Emby服务器地址或API Key"}
        user_id = str(user_id or "").strip()
        item_id = str(item_id or "").strip()
        if not self.__valid_emby_id(user_id):
            return {"code": 1, "msg": "未配置有效的Emby推荐用户"}
        if not self.__valid_emby_id(item_id):
            return {"code": 1, "msg": "影片ID无效"}

        item_url = "%semby/Users/%s/Items/%s" % (
            self._host,
            user_id,
            item_id
        )
        request = RequestUtils()
        response = request.get_res(
            item_url,
            params={"api_key": self._apikey}
        )
        if response is None or response.status_code != 200:
            status = response.status_code if response is not None else "无响应"
            return {"code": 1, "msg": "读取Emby影片状态失败（%s）" % status}

        item = response.json() or {}
        if item.get("Type") != "Movie":
            return {"code": 1, "msg": "当前条目不是电影"}
        user_data = item.get("UserData") or {}
        if user_data.get("Played"):
            return {"code": 1, "msg": "这部影片已经播放完成"}
        current_position = self.__positive_int(
            user_data.get("PlaybackPositionTicks")
        )
        if current_position:
            return {
                "code": 0,
                "added": False,
                "already": True,
                "position_ticks": current_position,
                "msg": "已在继续播放中"
            }

        runtime_ticks = self.__positive_int(item.get("RunTimeTicks"))
        if not runtime_ticks:
            return {"code": 1, "msg": "影片缺少有效时长，无法加入继续播放"}
        resume_percent = self.__continue_watching_seed_percent()
        position_ticks = max(
            1,
            int(round(runtime_ticks * resume_percent / 100.0))
        )
        payload = {
            "PlaybackPositionTicks": position_ticks,
            "PlayedPercentage": resume_percent,
            "PlayCount": self.__positive_int(user_data.get("PlayCount")),
            "IsFavorite": bool(user_data.get("IsFavorite")),
            "LastPlayedDate": datetime.datetime.now(
                datetime.timezone.utc
            ).isoformat().replace("+00:00", "Z"),
            "Played": False,
            "ItemId": item_id
        }
        if user_data.get("Rating") is not None:
            payload["Rating"] = user_data.get("Rating")

        update_url = "%semby/Users/%s/Items/%s/UserData?%s" % (
            self._host,
            user_id,
            item_id,
            urlencode({"api_key": self._apikey})
        )
        update_response = RequestUtils(
            content_type="application/json"
        ).post_res(
            update_url,
            json=payload
        )
        if update_response is None \
                or update_response.status_code not in (200, 204):
            status = update_response.status_code \
                if update_response is not None else "无响应"
            return {"code": 1, "msg": "写入Emby继续播放失败（%s）" % status}
        return {
            "code": 0,
            "added": True,
            "already": False,
            "position_ticks": position_ticks,
            "played_percentage": resume_percent,
            "msg": "已加入继续播放"
        }

    def __continue_watching_seed_percent(self):
        """
        使用已配置媒体库中最高的最小续播百分比，并略高于该阈值。
        """
        minimum_percent = 3.0
        maximum_percent = 90.0
        try:
            response = RequestUtils().get_res(
                "%semby/Library/VirtualFolders" % self._host,
                params={"api_key": self._apikey}
            )
            if response and response.status_code == 200:
                minimums = []
                maximums = []
                for folder in response.json() or []:
                    options = folder.get("LibraryOptions") or {}
                    try:
                        minimums.append(float(options.get("MinResumePct")))
                    except (TypeError, ValueError):
                        pass
                    try:
                        maximums.append(float(options.get("MaxResumePct")))
                    except (TypeError, ValueError):
                        pass
                if minimums:
                    minimum_percent = max(minimums)
                if maximums:
                    maximum_percent = min(maximums)
        except Exception as err:
            log.warn("【Emby】读取媒体库续播阈值失败：%s" % err)
        seed_percent = max(0.5, minimum_percent + 0.5)
        if maximum_percent > minimum_percent:
            seed_percent = min(seed_percent, maximum_percent - 0.5)
        return round(seed_percent, 2)

    @staticmethod
    def __valid_emby_id(value):
        return bool(
            value and re.fullmatch(r"[A-Za-z0-9-]+", str(value))
        )

    @staticmethod
    def __positive_int(value):
        try:
            return max(0, int(value or 0))
        except (TypeError, ValueError):
            return 0

    def __get_server_id(self):
        if self._server_id:
            return self._server_id
        if not self._host:
            return ""
        try:
            response = RequestUtils().get_res(
                "%semby/System/Info/Public" % self._host
            )
            if response and response.status_code == 200:
                self._server_id = str(
                    (response.json() or {}).get("Id") or ""
                ).strip()
        except Exception as err:
            log.warn("【Emby】读取服务器ID失败：%s" % err)
        return self._server_id or ""

    def __get_emby_librarys(self):
        """
        获取Emby媒体库列表
        """
        if not self._host or not self._apikey:
            return []
        req_url = "%semby/Library/SelectableMediaFolders?api_key=%s" % (self._host, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
            if res:
                return res.json()
            else:
                log.error(f"【{self.server_type}】Library/SelectableMediaFolders 未获取到返回数据")
                return []
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Library/SelectableMediaFolders 出错：" + str(e))
            return []

    def get_admin_user(self):
        """
        获得管理员用户
        """
        if not self._host or not self._apikey:
            return None
        req_url = "%sUsers?api_key=%s" % (self._host, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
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

    def get_user_count(self):
        """
        获得用户数量
        """
        if not self._host or not self._apikey:
            return 0
        req_url = "%semby/Users/Query?api_key=%s" % (self._host, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
            if res:
                return res.json().get("TotalRecordCount")
            else:
                log.error(f"【{self.server_type}】Users/Query 未获取到返回数据")
                return 0
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Users/Query出错：" + str(e))
            return 0

    def get_users(self):
        """
        获取可用于个性化推荐的Emby用户。
        """
        if not self._host or not self._apikey:
            return []
        req_url = "%semby/Users" % self._host
        try:
            res = RequestUtils().get_res(req_url, params={"api_key": self._apikey})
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

    def get_activity_log(self, num):
        """
        获取Emby活动记录
        """
        if not self._host or not self._apikey:
            return []
        req_url = "%semby/System/ActivityLog/Entries?api_key=%s&" % (self._host, self._apikey)
        ret_array = []
        try:
            res = RequestUtils().get_res(req_url)
            if res:
                ret_json = res.json()
                items = ret_json.get('Items')
                for item in items:
                    if item.get("Type") == "AuthenticationSucceeded":
                        event_type = "LG"
                        event_date = SystemUtils.get_local_time(item.get("Date"))
                        event_str = "%s, %s" % (item.get("Name"), item.get("ShortOverview"))
                        activity = {"type": event_type, "event": event_str, "date": event_date}
                        ret_array.append(activity)
                    if item.get("Type") == "VideoPlayback":
                        event_type = "PL"
                        event_date = SystemUtils.get_local_time(item.get("Date"))
                        event_str = item.get("Name")
                        activity = {"type": event_type, "event": event_str, "date": event_date}
                        ret_array.append(activity)
            else:
                log.error(f"【{self.server_type}】System/ActivityLog/Entries 未获取到返回数据")
                return []
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接System/ActivityLog/Entries出错：" + str(e))
            return []
        return ret_array[:num]

    def get_medias_count(self):
        """
        获得电影、电视剧、动漫媒体数量
        :return: MovieCount SeriesCount SongCount
        """
        if not self._host or not self._apikey:
            return {}
        req_url = "%semby/Items/Counts?api_key=%s" % (self._host, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
            if res:
                return res.json()
            else:
                log.error(f"【{self.server_type}】Items/Counts 未获取到返回数据")
                return {}
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Items/Counts出错：" + str(e))
            return {}

    def __get_emby_series_id_by_name(self, name, year):
        """
        根据名称查询Emby中剧集的SeriesId
        :param name: 标题
        :param year: 年份
        :return: None 表示连不通，""表示未找到，找到返回ID
        """
        if not self._host or not self._apikey:
            return None
        req_url = "%semby/Items?IncludeItemTypes=Series&Fields=ProductionYear&StartIndex=0&Recursive=true&SearchTerm=%s&Limit=10&IncludeSearchTypes=false&api_key=%s" % (
            self._host, name, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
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

    def get_movies(self, title, year=None):
        """
        根据标题和年份，检查电影是否在Emby中存在，存在则返回列表
        :param title: 标题
        :param year: 年份，可以为空，为空时不按年份过滤
        :return: 含title、year属性的字典列表
        """
        if not self._host or not self._apikey:
            return None
        req_url = "%semby/Items?IncludeItemTypes=Movie&Fields=ProductionYear&StartIndex=0&Recursive=true&SearchTerm=%s&Limit=10&IncludeSearchTypes=false&api_key=%s" % (
            self._host, title, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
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

    def __get_emby_tv_episodes(self, title, year, tmdb_id=None, season=None):
        """
        根据标题和年份和季，返回Emby中的剧集列表
        :param title: 标题
        :param year: 年份，可以为空，为空时不按年份过滤
        :param tmdb_id: TMDBID
        :param season: 季
        :return: 集号的列表
        """
        if not self._host or not self._apikey:
            return None
        # 电视剧
        item_id = self.__get_emby_series_id_by_name(title, year)
        if item_id is None:
            return None
        if not item_id:
            return []
        # 验证tmdbid是否相同
        item_tmdbid = self.get_iteminfo(item_id).get("ProviderIds", {}).get("Tmdb")
        if tmdb_id and item_tmdbid:
            if str(tmdb_id) != str(item_tmdbid):
                return []
        # /Shows/Id/Episodes 查集的信息
        if not season:
            season = 1
        req_url = "%semby/Shows/%s/Episodes?Season=%s&IsMissing=false&api_key=%s" % (
            self._host, item_id, season, self._apikey)
        try:
            res_json = RequestUtils().get_res(req_url)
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
        根据标题、年份、季、总集数，查询Emby中缺少哪几集
        :param meta_info: 已识别的需要查询的媒体信息
        :param season: 季号，数字
        :param total_num: 该季的总集数
        :return: 该季不存在的集号列表
        """
        if not self._host or not self._apikey:
            return None
        exists_episodes = self.__get_emby_tv_episodes(meta_info.title, meta_info.year, meta_info.tmdb_id, season)
        if not isinstance(exists_episodes, list):
            return None
        total_episodes = [episode for episode in range(1, total_num + 1)]
        return list(set(total_episodes).difference(set(exists_episodes)))

    def get_image_by_id(self, item_id, image_type):
        """
        根据ItemId从Emby查询图片地址
        :param item_id: 在Emby中的ID
        :param image_type: 图片的类弄地，poster或者backdrop等
        :return: 图片对应在TMDB中的URL
        """
        if not self._host or not self._apikey:
            return None
        req_url = "%semby/Items/%s/RemoteImages?api_key=%s" % (self._host, item_id, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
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

    def __refresh_emby_library_by_id(self, item_id):
        """
        通知Emby刷新一个项目的媒体库
        """
        if not self._host or not self._apikey:
            return False
        req_url = "%semby/Items/%s/Refresh?Recursive=true&api_key=%s" % (self._host, item_id, self._apikey)
        try:
            res = RequestUtils().post_res(req_url)
            if res:
                return True
            else:
                log.info(f"【{self.server_type}】刷新媒体库对象 {item_id} 失败，无法连接Emby！")
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Items/Id/Refresh出错：" + str(e))
            return False
        return False

    def refresh_item(self, item_id):
        """Keep subtitle updates separate from recursive library refreshes."""
        if not self._host or not self._apikey or not re.fullmatch(r"[a-zA-Z0-9-]{1,128}", item_id):
            return False
        url = f"{self._host}emby/Items/{item_id}/Refresh?Recursive=false&MetadataRefreshMode=Default&ImageRefreshMode=None"
        response = RequestUtils(headers={"X-Emby-Token": self._apikey}).post_res(url, allow_redirects=False)
        return response is not None and 200 <= response.status_code < 300

    def refresh_root_library(self):
        """
        通知Emby刷新整个媒体库
        """
        if not self._host or not self._apikey:
            return False
        req_url = "%semby/Library/Refresh?api_key=%s" % (self._host, self._apikey)
        try:
            res = RequestUtils().post_res(req_url)
            if res:
                return True
            else:
                log.info(f"【{self.server_type}】刷新媒体库失败，无法连接Emby！")
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】连接Library/Refresh出错：" + str(e))
            return False
        return False

    def refresh_library_by_items(self, items):
        """
        按类型、名称、年份来刷新媒体库
        :param items: 已识别的需要刷新媒体库的媒体信息列表
        """
        if not items:
            return
        # 收集要刷新的媒体库信息
        log.info(f"【{self.server_type}】开始刷新Emby媒体库...")
        library_ids = []
        for item in items:
            if not item:
                continue
            library_id = self.__get_emby_library_id_by_item(item)
            if library_id and library_id not in library_ids:
                library_ids.append(library_id)
        # 开始刷新媒体库
        if "/" in library_ids:
            self.refresh_root_library()
            return
        for library_id in library_ids:
            if library_id != "/":
                self.__refresh_emby_library_by_id(library_id)
        log.info(f"【{self.server_type}】Emby媒体库刷新完成")

    def __get_emby_library_id_by_item(self, item):
        """
        根据媒体信息查询在哪个媒体库，返回要刷新的位置的ID
        :param item: 由title、year、type组成的字典
        """
        if not item.get("title") or not item.get("year") or not item.get("type"):
            return None
        if item.get("type") == MediaType.TV:
            item_id = self.__get_emby_series_id_by_name(item.get("title"), item.get("year"))
            if item_id:
                # 存在电视剧，则直接刷新这个电视剧就行
                return item_id
        else:
            if self.get_movies(item.get("title"), item.get("year")):
                # 已存在，不用刷新
                return None
        # 查找需要刷新的媒体库ID
        for library in self._libraries:
            # 找同级路径最多的媒体库（要求容器内映射路径与实际一致）
            max_equal_path_id = None
            max_path_len = 0
            equal_path_num = 0
            for folder in library.get("SubFolders"):
                path_list = re.split(pattern='/+|\\\\+', string=folder.get("Path"))
                if item.get("category") != path_list[-1]:
                    continue
                try:
                    path_len = len(os.path.commonpath([item.get("target_path"), folder.get("Path")]))
                    if path_len >= max_path_len:
                        max_path_len = path_len
                        max_equal_path_id = folder.get("Id")
                        equal_path_num += 1
                except Exception as err:
                    ExceptionUtils.exception_traceback(err)
                    continue
            if max_equal_path_id:
                return max_equal_path_id if equal_path_num == 1 else library.get("Id")
            # 如果找不到，只要路径中有分类目录名就命中
            for folder in library.get("SubFolders"):
                if folder.get("Path") and re.search(r"[/\\]%s" % item.get("category"), folder.get("Path")):
                    return library.get("Id")
        # 刷新根目录
        return "/"

    def get_libraries(self):
        """
        获取媒体服务器所有媒体库列表
        """
        if self._host and self._apikey:
            self._libraries = self.__get_emby_librarys()
        libraries = []
        for library in self._libraries:
            libraries.append({"id": library.get("Id"), "name": library.get("Name")})
        return libraries

    def library_tracks(self, params):
        response = RequestUtils().get_res(f"{self._host}emby/Items", params={**params, "api_key": self._apikey})
        if response is None or response.status_code != 200:
            raise RuntimeError("Emby 影音规格暂不可用")
        return response.json()

    def viewer_movie(self, user_id, item_id):
        if not all(re.fullmatch(r"[a-zA-Z0-9-]{1,128}", value) for value in (user_id, item_id)):
            raise ValueError("无效的观看账号或影片编号")
        response = RequestUtils(timeout=5).get_res(f"{self._host}emby/Users/{user_id}/Items/{item_id}",
                                                  params={"api_key": self._apikey})
        if response is None or response.status_code != 200:
            raise RuntimeError("无法读取 Emby 观影记录")
        return response.json()

    def resume_episodes(self, user_id):
        if not self.__valid_emby_id(user_id):
            raise ValueError("无效的 Emby 用户")
        response = RequestUtils().get_res(f"{self._host}emby/Users/{user_id}/Items", params={
            "api_key": self._apikey, "Recursive": True, "IncludeItemTypes": "Episode",
            "Filters": "IsResumable", "EnableUserData": True, "EnableImages": False,
            "EnableTotalRecordCount": False, "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": 20,
        })
        if response is None or response.status_code != 200:
            raise RuntimeError("Emby 续播记录暂不可用")
        return response.json().get("Items") or []

    def film_episodes(self, series_id, season, *, images=False):
        if not self.__valid_emby_id(series_id):
            raise ValueError("无效的剧集编号")
        primary = images and season is not None
        response = RequestUtils().get_res(f"{self._host}emby/Shows/{series_id}/Episodes", params={
            "api_key": self._apikey, "IsMissing": False, "EnableImages": primary, "EnableUserData": False,
            **({"EnableImageTypes": "Primary", "ImageTypeLimit": 1} if primary else {}),
            **({"Season": season, "Fields": "Path,MediaSources,MediaStreams" + (",Overview" if primary else "")}
               if season is not None else {}),
        })
        if response is None or response.status_code != 200:
            raise RuntimeError("Emby 剧集暂不可用")
        return response.json()

    def get_iteminfo(self, itemid):
        """
        获取单个项目详情
        """
        if not itemid:
            return {}
        if not self._host or not self._apikey:
            return {}
        req_url = "%semby/Users/%s/Items/%s?api_key=%s" % (self._host, self._user, itemid, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
            if res and res.status_code == 200:
                return res.json()
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            return {}

    def get_items(self, parent):
        """
        批量获取媒体库中的电影和剧集
        """
        if not parent:
            return
        if not self._host or not self._apikey:
            raise RuntimeError("未配置Emby服务器地址或API Key")
        req_url = "%semby/Items" % self._host
        params = {
            "api_key": self._apikey,
            "ParentId": parent,
            "Recursive": True,
            "IncludeItemTypes": "Movie,Series",
            "Fields": "Path,ProviderIds,ParentId,ProductionYear,OriginalTitle,DateCreated",
            "EnableImages": False,
            "EnableUserData": False,
            "EnableTotalRecordCount": False
        }
        try:
            res = RequestUtils().get_res(req_url, params=params)
            if res is None or res.status_code != 200:
                status_code = res.status_code if res is not None else "无响应"
                raise RuntimeError(f"Emby批量查询失败，HTTP状态：{status_code}")
            for result in res.json().get("Items") or []:
                if not result or result.get("Type") not in ["Movie", "Series"]:
                    continue
                yield {"id": result.get("Id"),
                       "library": result.get("ParentId"),
                       "type": result.get("Type"),
                       "title": result.get("Name"),
                       "originalTitle": result.get("OriginalTitle"),
                       "year": result.get("ProductionYear"),
                       "tmdbid": (result.get("ProviderIds") or {}).get("Tmdb"),
                       "imdbid": (result.get("ProviderIds") or {}).get("Imdb"),
                       "path": result.get("Path"),
                       "dateCreated": result.get("DateCreated"),
                       "json": str(result)}
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
            log.error(f"【{self.server_type}】批量查询Items出错：" + str(e))
            raise

    def get_library_recommendation_data(self, user_id=None, history_limit=50):
        """
        获取馆内电影推荐候选和指定用户的最近观看题材。
        """
        if not self._host or not self._apikey:
            raise RuntimeError("未配置Emby服务器地址或API Key")
        user_id = str(user_id or "").strip()
        if user_id and not re.fullmatch(r"[A-Za-z0-9-]+", user_id):
            raise ValueError("Emby推荐用户ID无效")
        base_path = "emby/Users/%s/Items" % user_id if user_id else "emby/Items"
        params = {
            "api_key": self._apikey,
            "Recursive": True,
            "IncludeItemTypes": "Movie",
            "Fields": "Overview,CommunityRating,CriticRating,DateCreated,Genres,"
                      "ProviderIds,ProductionYear,OriginalTitle,RunTimeTicks" + (",Tags" if user_id else ""),
            "EnableImages": False,
            "EnableUserData": bool(user_id),
            "EnableTotalRecordCount": False
        }
        candidates = self.__get_recommendation_items(base_path, params)
        history = []
        if user_id:
            history_params = {
                "api_key": self._apikey,
                "Recursive": True,
                "IncludeItemTypes": "Movie",
                "Filters": "IsPlayed",
                "SortBy": "DatePlayed",
                "SortOrder": "Descending",
                "Fields": "Genres,ProviderIds,ProductionYear",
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
        res = RequestUtils().get_res(req_url, params=params)
        if res is None or res.status_code != 200:
            status_code = res.status_code if res is not None else "无响应"
            raise RuntimeError("Emby推荐数据查询失败，HTTP状态：%s" % status_code)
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
            "genres": item.get("Genres") or [],
            "collection_id": provider_ids.get("TmdbCollection") or item.get("CollectionId"),
            "tags": item.get("Tags") or [v.get("Name") for v in item.get("TagItems") or []],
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
        """
        获取正在播放的会话
        """
        if not self._host or not self._apikey:
            if strict:
                raise ConnectionError("未配置 Emby")
            return []
        playing_sessions = []
        req_url = "%semby/Sessions?api_key=%s" % (self._host, self._apikey)
        try:
            res = RequestUtils().get_res(req_url)
            sessions = res.json() if res and res.status_code == 200 else None
            if not isinstance(sessions, list):
                if strict:
                    raise ConnectionError("无法读取 Emby 播放会话")
                return []
            for session in sessions:
                if isinstance(session, dict) and session.get("NowPlayingItem"):
                    playing_sessions.append(session)
            return playing_sessions
        except Exception as e:
            if strict:
                raise ConnectionError("无法读取 Emby 播放会话") from None
            ExceptionUtils.exception_traceback(e)
            return []
