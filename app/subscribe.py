import json
import re
from threading import Lock

import log
from app.activity import SHARED
from app.digital_release import first_digital_release, server_day
from app.douban_wish import edited_rule, library_check, stored_rule
from app.downloader import Downloader
from app.filter import Filter
from app.helper import DbHelper, MetaHelper
from app.media import Media, DouBan
from app.media.meta import MetaInfo
from app.message import Message
from app.searcher import Searcher
from app.sites import Sites
from app.indexer import Indexer
from app.subscription_selection import season_finished, stored_selection
from app.subscription_attempts import plan_for
from app.subscription_queue import exclude_pending, pending_episodes
from app.subscription_filters import normalize_filter_values, subscription_revision
from app.utils.types import MediaType, SearchType
from web.backend.web_utils import WebUtils

lock = Lock()


def season_need(mid, season, total, start, remaining, library=None, *, tv_info=None):
    """Build a single subscription's download range. [] means a whole season to the downloader."""
    first = int(start or 1)
    count = int(total or 0)
    if first < 1 or count < first:
        return {}
    needed = set(range(first, count + 1))
    if remaining:
        needed.intersection_update(remaining)
    for item in (library or {}).get(mid, []):
        if item["season"] == season and item.get("episodes"):
            needed.intersection_update(item["episodes"])
    if not needed:
        return {}
    whole = len(needed) == count
    row = dict(season=season, episodes=[] if whole else sorted(needed), total_episodes=count)
    if whole and season_finished(tv_info, season, count):
        row["prefer_pack"] = True
    return {mid: [row]}


class Subscribe:
    dbhelper = None
    metahelper = None
    searcher = None
    message = None
    media = None
    downloader = None
    sites = None
    douban = None
    filter = None

    def __init__(self):
        self.dbhelper = DbHelper()
        self.metahelper = MetaHelper()
        self.searcher = Searcher()
        self.message = Message()
        self.media = Media()
        self.downloader = Downloader()
        self.sites = Sites()
        self.douban = DouBan()
        self.indexer = Indexer()
        self.filter = Filter()

    def add_rss_subscribe(self, mtype, name, year,
                          keyword=None,
                          season=None,
                          fuzzy_match=False,
                          mediaid=None,
                          rss_sites=None,
                          search_sites=None,
                          over_edition=False,
                          filter_restype=None,
                          filter_audio=None,
                          filter_pix=None,
                          filter_team=None,
                          filter_rule=None,
                          save_path=None,
                          download_setting=None,
                          total_ep=None,
                          current_ep=None,
                          state="D",
                          rssid=None, filter_include=None, filter_exclude=None, wish_rule=None,
                          selection=None):
        """
        添加电影、电视剧订阅
        :param mtype: 类型，电影、电视剧、动漫
        :param name: 标题
        :param year: 年份，如要是剧集需要是首播年份
        :param keyword: 自定义搜索词
        :param season: 第几季，数字
        :param fuzzy_match: 是否模糊匹配
        :param mediaid: 媒体ID，DB:/BG:/TMDBID
        :param rss_sites: 订阅站点列表，为空则表示全部站点
        :param search_sites: 搜索站点列表，为空则表示全部站点
        :param over_edition: 是否选版
        :param filter_restype: 质量过滤
        :param filter_audio: 音频质量过滤
        :param filter_pix: 分辨率过滤
        :param filter_team: 制作组/字幕组过滤
        :param filter_rule: 关键字过滤
        :param save_path: 保存路径
        :param download_setting: 下载设置
        :param state: 添加订阅时的状态
        :param rssid: 修改订阅时传入
        :param total_ep: 总集数
        :param current_ep: 开始订阅集数
        :return: 错误码：0代表成功，错误信息
        """
        if not name:
            return -1, "标题或类型有误", None
        # Classic edits replace the row. Keep its notification owner, not the editor.
        activity_owner = None
        if rssid:
            lookup = self.dbhelper.get_rss_movies if mtype == MediaType.MOVIE else self.dbhelper.get_rss_tvs
            existing = lookup(rssid=rssid)
            if existing:
                activity_owner = existing[0].ACTIVITY_OWNER or SHARED
                selection = stored_selection(existing[0].SELECTION)
                wish_rule = edited_rule(existing[0], filter_pix)
                if wish_rule is not None:
                    over_edition = False
                filter_include = existing[0].FILTER_INCLUDE
                filter_exclude = existing[0].FILTER_EXCLUDE
        year = int(year) if str(year).isdigit() else ""
        rss_sites = rss_sites or []
        search_sites = search_sites or []
        over_edition = 1 if over_edition else 0
        filter_rule = int(filter_rule) if str(filter_rule).isdigit() or str(filter_rule) == "-1" else None
        total_ep = int(total_ep) if str(total_ep).isdigit() else None
        current_ep = int(current_ep) if str(current_ep).isdigit() else None
        download_setting = int(download_setting) if str(download_setting).replace("-", "").isdigit() else ""
        fuzzy_match = True if fuzzy_match else False
        # 检索媒体信息
        if not fuzzy_match:
            # 根据TMDBID查询，从推荐加订阅的情况
            if mediaid:
                # 根据ID查询
                media_info = WebUtils.get_mediainfo_from_id(mtype=mtype, mediaid=mediaid)
            else:
                # 根据名称和年份查询
                if season:
                    title = "%s %s 第%s季".strip() % (name, year, season)
                else:
                    title = "%s %s".strip() % (name, year)
                media_info = self.media.get_media_info(title=title,
                                                       mtype=mtype,
                                                       strict=True if year else False,
                                                       cache=False)
            # 检查TMDB信息
            if not media_info or not media_info.tmdb_info:
                return 1, "无法TMDB查询到媒体信息", None
            # 添加订阅
            if media_info.type != MediaType.MOVIE:
                # 电视剧
                if season:
                    total_episode = self.media.get_tmdb_season_episodes_num(tv_info=media_info.tmdb_info,
                                                                            season=int(season))
                else:
                    # 查询季及集信息
                    total_seasoninfo = self.media.get_tmdb_tv_seasons(tv_info=media_info.tmdb_info)
                    if not total_seasoninfo:
                        return 2, "获取剧集信息失败", media_info
                    # 按季号降序排序
                    total_seasoninfo = sorted(total_seasoninfo,
                                              key=lambda x: x.get("season_number"),
                                              reverse=True)
                    # 取最新季
                    season = total_seasoninfo[0].get("season_number")
                    total_episode = total_seasoninfo[0].get("episode_count")
                if not total_episode:
                    return 3, "第%s季获取剧集数失败，请确认该季是否存在" % season, media_info
                media_info.begin_season = int(season)
                media_info.total_episodes = total_episode
                if total_ep:
                    total = total_ep
                else:
                    total = media_info.total_episodes
                if current_ep:
                    lack = max(0, total - current_ep + 1)
                else:
                    lack = total
                if rssid:
                    self.dbhelper.delete_rss_tv(rssid=rssid)
                code = self.dbhelper.insert_rss_tv(media_info=media_info,
                                                   activity_owner=activity_owner, wish_rule=wish_rule, selection=selection,
                                                   filter_include=filter_include, filter_exclude=filter_exclude,
                                                   total=total,
                                                   lack=lack,
                                                   state=state,
                                                   rss_sites=rss_sites,
                                                   search_sites=search_sites,
                                                   over_edition=over_edition,
                                                   filter_restype=filter_restype,
                                                   filter_audio=filter_audio,
                                                   filter_pix=filter_pix,
                                                   filter_team=filter_team,
                                                   filter_rule=filter_rule,
                                                   save_path=save_path,
                                                   download_setting=download_setting,
                                                   total_ep=total_ep,
                                                   current_ep=current_ep,
                                                   fuzzy_match=0,
                                                   desc=media_info.overview,
                                                   note=self.gen_rss_note(media_info),
                                                   keyword=keyword)
            else:
                # 电影
                if rssid:
                    self.dbhelper.delete_rss_movie(rssid=rssid)
                code = self.dbhelper.insert_rss_movie(media_info=media_info,
                                                      activity_owner=activity_owner, wish_rule=wish_rule, selection=selection,
                                                      filter_include=filter_include, filter_exclude=filter_exclude,
                                                      state=state,
                                                      rss_sites=rss_sites,
                                                      search_sites=search_sites,
                                                      over_edition=over_edition,
                                                      filter_restype=filter_restype,
                                                      filter_audio=filter_audio,
                                                      filter_pix=filter_pix,
                                                      filter_team=filter_team,
                                                      filter_rule=filter_rule,
                                                      save_path=save_path,
                                                      download_setting=download_setting,
                                                      fuzzy_match=0,
                                                      desc=media_info.overview,
                                                      note=self.gen_rss_note(media_info),
                                                      keyword=keyword)
        else:
            # 模糊匹配
            media_info = MetaInfo(title=name, mtype=mtype)
            media_info.title = name
            media_info.type = mtype
            if season:
                media_info.begin_season = int(season)
            if mtype == MediaType.MOVIE:
                if rssid:
                    self.dbhelper.delete_rss_movie(rssid=rssid)
                code = self.dbhelper.insert_rss_movie(media_info=media_info,
                                                      activity_owner=activity_owner, wish_rule=wish_rule, selection=selection,
                                                      filter_include=filter_include, filter_exclude=filter_exclude,
                                                      state="R",
                                                      rss_sites=rss_sites,
                                                      search_sites=search_sites,
                                                      over_edition=over_edition,
                                                      filter_restype=filter_restype,
                                                      filter_audio=filter_audio,
                                                      filter_pix=filter_pix,
                                                      filter_team=filter_team,
                                                      filter_rule=filter_rule,
                                                      save_path=save_path,
                                                      download_setting=download_setting,
                                                      fuzzy_match=1,
                                                      keyword=keyword)
            else:
                if rssid:
                    self.dbhelper.delete_rss_tv(rssid=rssid)
                code = self.dbhelper.insert_rss_tv(media_info=media_info,
                                                   activity_owner=activity_owner, wish_rule=wish_rule, selection=selection,
                                                   filter_include=filter_include, filter_exclude=filter_exclude,
                                                   total=0,
                                                   lack=0,
                                                   state="R",
                                                   rss_sites=rss_sites,
                                                   search_sites=search_sites,
                                                   over_edition=over_edition,
                                                   filter_restype=filter_restype,
                                                   filter_audio=filter_audio,
                                                   filter_pix=filter_pix,
                                                   filter_team=filter_team,
                                                   filter_rule=filter_rule,
                                                   save_path=save_path,
                                                   download_setting=download_setting,
                                                   fuzzy_match=1,
                                                   keyword=keyword)

        if code is not False and code == 0:
            return code, "添加订阅成功", media_info
        elif code == 9:
            return code, "订阅已存在", media_info
        else:
            return code, "添加订阅失败", media_info

    def finish_rss_subscribe(self, rssid, media):
        """
        完成订阅
        :param rssid: 订阅ID
        :param media: 识别的媒体信息，发送消息使用
        """
        if not rssid or not media:
            return
        # 电影订阅
        rtype = "MOV" if media.type == MediaType.MOVIE else "TV"
        if media.type == MediaType.MOVIE:
            # 查询电影RSS数据
            rss = self.dbhelper.get_rss_movies(rssid=rssid)
            if not rss:
                return
            # 登记订阅历史
            self.dbhelper.insert_rss_history(rssid=rssid,
                                             rtype=rtype,
                                             name=rss[0].NAME,
                                             year=rss[0].YEAR,
                                             tmdbid=rss[0].TMDBID,
                                             image=media.get_poster_image(),
                                             desc=media.overview)

            # 删除订阅
            self.dbhelper.delete_rss_movie(rssid=rssid)

        # 电视剧订阅
        else:
            # 查询电视剧RSS数据
            rss = self.dbhelper.get_rss_tvs(rssid=rssid)
            if not rss:
                return
            total = rss[0].TOTAL_EP
            # 登记订阅历史
            self.dbhelper.insert_rss_history(rssid=rssid,
                                             rtype=rtype,
                                             name=rss[0].NAME,
                                             year=rss[0].YEAR,
                                             season=rss[0].SEASON,
                                             tmdbid=rss[0].TMDBID,
                                             image=media.get_poster_image(),
                                             desc=media.overview,
                                             total=total if total else rss[0].TOTAL,
                                             start=rss[0].CURRENT_EP)
            # 删除订阅
            self.dbhelper.delete_rss_tv(rssid=rssid)

        # 发送订阅完成的消息
        log.info("【Rss】%s %s %s 订阅完成，删除订阅..." % (
            media.type.value,
            media.get_title_string(),
            media.get_season_string()
        ))
        self.message.send_rss_finished_message(media_info=media)

    def get_subscribe_movies(self, rid=None, state=None, *, with_owner=False):
        """
        获取电影订阅
        """
        ret_dict = {}
        rss_movies = self.dbhelper.get_rss_movies(rssid=rid, state=state)
        rss_sites_valid = self.sites.get_site_names(rss=True)
        search_sites_valid = self.indexer.get_indexer_names()
        for rss_movie in rss_movies:
            desc = rss_movie.DESC
            note = rss_movie.NOTE
            tmdbid = rss_movie.TMDBID
            rss_sites = json.loads(rss_movie.RSS_SITES) if rss_movie.RSS_SITES else []
            search_sites = json.loads(rss_movie.SEARCH_SITES) if rss_movie.SEARCH_SITES else []
            over_edition = True if rss_movie.OVER_EDITION == 1 else False
            filter_restype = rss_movie.FILTER_RESTYPE
            filter_audio = rss_movie.FILTER_AUDIO
            filter_pix = rss_movie.FILTER_PIX
            filter_team = rss_movie.FILTER_TEAM
            filter_rule = rss_movie.FILTER_RULE
            download_setting = rss_movie.DOWNLOAD_SETTING
            save_path = rss_movie.SAVE_PATH
            fuzzy_match = True if rss_movie.FUZZY_MATCH == 1 else False
            keyword = rss_movie.KEYWORD
            # 兼容旧配置
            if not rss_movie.WISH_RULE and desc and desc.find('{') != -1:
                desc = self.__parse_rss_desc(desc)
                rss_sites = desc.get("rss_sites")
                search_sites = desc.get("search_sites")
                over_edition = True if desc.get("over_edition") == 'Y' else False
                filter_restype = desc.get("restype")
                filter_audio = desc.get("audio")
                filter_pix = desc.get("pix")
                filter_team = desc.get("team")
                filter_rule = desc.get("rule")
                download_setting = ""
                save_path = ""
                fuzzy_match = False if tmdbid else True
            filter_restype = normalize_filter_values(filter_restype)
            filter_audio = normalize_filter_values(filter_audio)
            if note:
                note_info = self.__parse_rss_desc(note)
            else:
                note_info = {}
            rss_sites = [site for site in rss_sites if site in rss_sites_valid]
            search_sites = [site for site in search_sites if site in search_sites_valid]
            ret_dict[str(rss_movie.ID)] = {
                **({"_owner": rss_movie.ACTIVITY_OWNER,
                    "_plan": plan_for(rss_movie),
                    "_revision": subscription_revision(rss_movie),
                    "selection": stored_selection(rss_movie.SELECTION),
                    "wish_rule": stored_rule(rss_movie.WISH_RULE)} if with_owner else {}),
                "filter_include": rss_movie.FILTER_INCLUDE,
                "filter_exclude": rss_movie.FILTER_EXCLUDE,
                "id": rss_movie.ID,
                "name": rss_movie.NAME,
                "year": rss_movie.YEAR,
                "tmdbid": rss_movie.TMDBID,
                "image": rss_movie.IMAGE,
                "overview": rss_movie.DESC,
                "rss_sites": rss_sites,
                "search_sites": search_sites,
                "over_edition": over_edition,
                "filter_restype": filter_restype,
                "filter_audio": filter_audio,
                "filter_pix": filter_pix,
                "filter_team": filter_team,
                "filter_rule": filter_rule,
                "save_path": save_path,
                "download_setting": download_setting,
                "fuzzy_match": fuzzy_match,
                "state": rss_movie.STATE,
                "poster": note_info.get("poster"),
                "release_date": note_info.get("release_date"),
                "vote": note_info.get("vote"),
                "keyword": keyword

            }
        return ret_dict

    def get_subscribe_tvs(self, rid=None, state=None, *, with_owner=False):
        ret_dict = {}
        rss_tvs = self.dbhelper.get_rss_tvs(rssid=rid, state=state)
        rss_sites_valid = self.sites.get_site_names(rss=True)
        search_sites_valid = self.indexer.get_indexer_names()
        for rss_tv in rss_tvs:
            desc = rss_tv.DESC
            note = rss_tv.NOTE
            tmdbid = rss_tv.TMDBID
            rss_sites = json.loads(rss_tv.RSS_SITES) if rss_tv.RSS_SITES else []
            search_sites = json.loads(rss_tv.SEARCH_SITES) if rss_tv.SEARCH_SITES else []
            over_edition = True if rss_tv.OVER_EDITION == 1 else False
            filter_restype = rss_tv.FILTER_RESTYPE
            filter_audio = rss_tv.FILTER_AUDIO
            filter_pix = rss_tv.FILTER_PIX
            filter_team = rss_tv.FILTER_TEAM
            filter_rule = rss_tv.FILTER_RULE
            download_setting = rss_tv.DOWNLOAD_SETTING
            save_path = rss_tv.SAVE_PATH
            total_ep = rss_tv.TOTAL_EP
            current_ep = rss_tv.CURRENT_EP
            fuzzy_match = True if rss_tv.FUZZY_MATCH == 1 else False
            keyword = rss_tv.KEYWORD
            # 兼容旧配置
            if not rss_tv.WISH_RULE and desc and desc.find('{') != -1:
                desc = self.__parse_rss_desc(desc)
                rss_sites = desc.get("rss_sites")
                search_sites = desc.get("search_sites")
                over_edition = True if desc.get("over_edition") == 'Y' else False
                filter_restype = desc.get("restype")
                filter_audio = desc.get("audio")
                filter_pix = desc.get("pix")
                filter_team = desc.get("team")
                filter_rule = desc.get("rule")
                save_path = ""
                download_setting = ""
                total_ep = desc.get("total")
                current_ep = desc.get("current")
                fuzzy_match = False if tmdbid else True
            filter_restype = normalize_filter_values(filter_restype)
            filter_audio = normalize_filter_values(filter_audio)
            if note:
                note_info = self.__parse_rss_desc(note)
            else:
                note_info = {}
            rss_sites = [site for site in rss_sites if site in rss_sites_valid]
            search_sites = [site for site in search_sites if site in search_sites_valid]
            ret_dict[str(rss_tv.ID)] = {
                **({"_owner": rss_tv.ACTIVITY_OWNER,
                    "_plan": plan_for(rss_tv),
                    "_revision": subscription_revision(rss_tv),
                    "selection": stored_selection(rss_tv.SELECTION),
                    "wish_rule": stored_rule(rss_tv.WISH_RULE)} if with_owner else {}),
                "filter_include": rss_tv.FILTER_INCLUDE,
                "filter_exclude": rss_tv.FILTER_EXCLUDE,
                "id": rss_tv.ID,
                "name": rss_tv.NAME,
                "year": rss_tv.YEAR,
                "season": rss_tv.SEASON,
                "tmdbid": rss_tv.TMDBID,
                "image": rss_tv.IMAGE,
                "overview": rss_tv.DESC,
                "rss_sites": rss_sites,
                "search_sites": search_sites,
                "over_edition": over_edition,
                "filter_restype": filter_restype,
                "filter_audio": filter_audio,
                "filter_pix": filter_pix,
                "filter_team": filter_team,
                "filter_rule": filter_rule,
                "save_path": save_path,
                "download_setting": download_setting,
                "total": rss_tv.TOTAL,
                "lack": rss_tv.LACK,
                "total_ep": total_ep,
                "current_ep": current_ep,
                "fuzzy_match": fuzzy_match,
                "state": rss_tv.STATE,
                "poster": note_info.get("poster"),
                "release_date": note_info.get("release_date"),
                "vote": note_info.get("vote"),
                "keyword": keyword
            }
        return ret_dict

    @staticmethod
    def __parse_rss_desc(desc):
        """
        解析订阅的JSON字段
        """
        if not desc:
            return {}
        return json.loads(desc) or {}

    @staticmethod
    def gen_rss_note(media):
        """
        生成订阅的JSON备注信息
        :param media: 媒体信息
        :return: 备注信息
        """
        if not media:
            return {}
        note = {
            "poster": media.get_poster_image(),
            "release_date": media.release_date,
            "vote": media.vote_average
        }
        return json.dumps(note)

    def refresh_rss_metainfo(self):
        """
        定时将豆瓣订阅转换为TMDB的订阅，并更新订阅的TMDB信息
        """
        # Independent of current subscriptions, which disappear when a season completes.
        from web.backend.subscription_settings import refresh_new_seasons
        try:
            refresh_new_seasons()
        except Exception as exc:
            log.warn(f"【订阅】无法读取新季订阅：{type(exc).__name__}")
        # 更新电影
        log.info("【Subscribe】开始刷新订阅TMDB信息...")
        rss_movies = self.get_subscribe_movies(state='R')
        for rid, rss_info in rss_movies.items():
            # 跳过模糊匹配的
            if rss_info.get("fuzzy_match"):
                continue
            rssid = rss_info.get("id")
            name = rss_info.get("name")
            year = rss_info.get("year") or ""
            tmdbid = rss_info.get("tmdbid")
            # 更新TMDB信息
            media_info = self.__get_media_info(tmdbid=tmdbid,
                                               name=name,
                                               year=year,
                                               mtype=MediaType.MOVIE,
                                               cache=False)
            if media_info and media_info.tmdb_id and media_info.title != name:
                log.info(f"【Subscribe】检测到TMDB信息变化，更新电影订阅 {name} 为 {media_info.title}")
                # 更新订阅信息
                self.dbhelper.update_rss_movie_tmdb(rid=rssid,
                                                    tmdbid=media_info.tmdb_id,
                                                    title=media_info.title,
                                                    year=media_info.year,
                                                    image=media_info.get_message_image(),
                                                    desc=media_info.overview,
                                                    note=self.gen_rss_note(media_info))
                # 清除TMDB缓存
                self.metahelper.delete_meta_data_by_tmdbid(media_info.tmdb_id)

        # 更新电视剧
        rss_tvs = self.get_subscribe_tvs(state='R')
        for rid, rss_info in rss_tvs.items():
            # 跳过模糊匹配的
            if rss_info.get("fuzzy_match"):
                continue
            rssid = rss_info.get("id")
            name = rss_info.get("name")
            year = rss_info.get("year") or ""
            tmdbid = rss_info.get("tmdbid")
            season = rss_info.get("season") or 1
            total = rss_info.get("total")
            total_ep = rss_info.get("total_ep")
            lack = rss_info.get("lack")
            # 更新TMDB信息
            media_info = self.__get_media_info(tmdbid=tmdbid,
                                               name=name,
                                               year=year,
                                               mtype=MediaType.TV,
                                               cache=False)
            if media_info and media_info.tmdb_id:
                # 获取总集数
                total_episode = self.media.get_tmdb_season_episodes_num(tv_info=media_info.tmdb_info,
                                                                        season=int(str(season).replace("S", "")))
                # 设置总集数的，不更新集数
                if total_ep:
                    total_episode = total_ep
                if total_episode and (name != media_info.title or total != total_episode):
                    # Keep gaps and the inclusive start when TMDB announces more episodes.
                    start = int(rss_info.get("current_ep") or 1)
                    cached = self.get_subscribe_tv_episodes(rssid)
                    remaining = None
                    if cached:
                        remaining = sorted({n for n in cached if start <= n <= total_episode}
                                           | set(range(max(total + 1, start), total_episode + 1)))
                        lack_episode = len(remaining)
                    else:
                        lack_episode = max(0, min(total_episode - start + 1, total_episode - (total - lack)))
                    log.info(
                        f"【Subscribe】检测到TMDB信息变化，更新电视剧订阅 {name} 为 {media_info.title}，总集数为：{total_episode}")
                    # 更新订阅信息
                    self.dbhelper.update_rss_tv_tmdb(rid=rssid,
                                                     tmdbid=media_info.tmdb_id,
                                                     title=media_info.title,
                                                     year=media_info.year,
                                                     total=total_episode,
                                                     lack=lack_episode,
                                                     image=media_info.get_message_image(),
                                                     desc=media_info.overview,
                                                     note=self.gen_rss_note(media_info))
                    if remaining:
                        self.dbhelper.update_rss_tv_episodes(rid=rssid, episodes=remaining)
                    elif remaining is not None:
                        self.dbhelper.delete_rss_tv_episodes(rssid)
                    # 清除TMDB缓存
                    self.metahelper.delete_meta_data_by_tmdbid(media_info.tmdb_id)
        log.info("【Subscribe】订阅TMDB信息刷新完成")

    def __get_media_info(self, tmdbid, name, year, mtype, cache=True):
        """
        综合返回媒体信息
        """
        if tmdbid and not str(tmdbid).startswith("DB:"):
            media_info = MetaInfo(title="%s %s".strip() % (name, year))
            tmdb_info = self.media.get_tmdb_info(mtype=mtype, tmdbid=tmdbid)
            media_info.set_tmdb_info(tmdb_info)
        else:
            media_info = self.media.get_media_info(title="%s %s" % (name, year), mtype=mtype, strict=True, cache=cache)
        return media_info

    def current_rss_matches(self, items):
        current = {}
        for movie, lookup in ((True, self.dbhelper.get_rss_movies), (False, self.dbhelper.get_rss_tvs)):
            if any((item.type == MediaType.MOVIE) == movie for item in items):
                for row in lookup(state="R"):
                    current[movie, str(row.ID)] = subscription_revision(row)
        return [item for item in items if getattr(item, "_rss_revision", None)
                and current.get((item.type == MediaType.MOVIE, str(item.rssid))) == item._rss_revision]

    def subscribe_search_all(self):
        """
        搜索R状态的所有订阅，由定时服务调用
        """
        self.subscribe_search(state="R")

    def subscribe_search(self, state="D"):
        """
        RSS订阅队列中状态的任务处理，先进行存量资源检索，缺失的才标志为RSS状态，由定时服务调用
        """
        try:
            lock.acquire()
            # 处理电影
            self.subscribe_search_movie(state=state)
            # 处理电视剧
            self.subscribe_search_tv(state=state)
        finally:
            lock.release()

    def subscribe_search_releases(self):
        for state in ("R", "D"):
            self.subscribe_search_movie(state=state, release_only=True)

    def subscribe_search_movie(self, rssid=None, state='D', *, release_only=False):
        """
        检索电影RSS
        :param rssid: 订阅ID，未输入时检索所有状态为D的，输入时检索该ID任何状态的
        :param state: 检索的状态，默认为队列中才检索
        """
        if rssid:
            rss_movies = self.get_subscribe_movies(rid=rssid, with_owner=True)
        else:
            rss_movies = self.get_subscribe_movies(state=state, with_owner=True)
        if rss_movies and not release_only:
            log.info("【Subscribe】共有 %s 个电影订阅需要检索" % len(rss_movies))
        for rid, rss_info in rss_movies.items():
            # 跳过模糊匹配的
            if rss_info.get("fuzzy_match"):
                continue
            plan = rss_info.get("_plan")
            if plan and plan.pending:
                continue
            mid = str(rss_info.get("tmdbid") or "")
            release_day = None
            # A retry or confirmation is not a second digital-release dispatch.
            follow_up = plan and (plan.started is not None or (plan.failed and state == "D"))
            if not follow_up and not rssid and re.fullmatch(r"[1-9][0-9]{0,15}", mid):
                today = server_day()
                if self.dbhelper.release_dispatched(mid, today):
                    # A re-added subscription still needs to leave the pending queue.
                    if state == "D" and self.dbhelper.claim_rss_search(
                            "MOV", rss_info["id"], rss_info.get("_revision"), digital=True):
                        self.dbhelper.update_rss_movie_state(rssid=rss_info["id"], state="R")
                    continue
                try:
                    release = first_digital_release(self.media.get_tmdb_movie_release_dates(mid))
                    if release == today:
                        release_day = release
                except Exception as exc:
                    log.warn(f"【Subscribe】无法核对电影 {mid} 的数字发行日：{type(exc).__name__}")
            if release_only and not release_day:
                continue
            rid = rss_info["id"]
            if not self.dbhelper.claim_rss_search("MOV", rid, rss_info.get("_revision"), digital=bool(release_day)):
                continue
            try:
                self._search_movie(rss_info, release_day)
            except Exception as exc:
                self.dbhelper.update_rss_movie_state(rssid=rid, state="R")
                log.error(f"【Subscribe】电影订阅 {rid} 搜索失败：{type(exc).__name__}")

    def _finish_started(self, rss_info, media):
        plan = rss_info.get("_plan")
        if not plan or plan.started is None:
            return False
        if rss_info.get("over_edition"):
            media.filter_rule = rss_info.get("filter_rule")
            media.res_order = max(0, plan.started)
            self.update_subscribe_over_edition(rtype=media.type, rssid=plan.rss_id, media=media)
        else:
            self.finish_rss_subscribe(rssid=plan.rss_id, media=media)
        return True

    def _search_movie(self, rss_info, release_day):
        rssid = rss_info["id"]
        name = rss_info.get("name")
        year = rss_info.get("year") or ""
        tmdbid = rss_info.get("tmdbid")
        over_edition = rss_info.get("over_edition")
        keyword = rss_info.get("keyword")
        # 识别
        media_info = self.__get_media_info(tmdbid, name, year, MediaType.MOVIE)
        # 未识别到媒体信息
        if not media_info or not media_info.tmdb_info:
            self.dbhelper.update_rss_movie_state(rssid=rssid, state='R')
            return
        if self._finish_started(rss_info, media_info):
            return
        media_info.set_download_info(download_setting=rss_info.get("download_setting"),
                                     save_path=rss_info.get("save_path"))
        # 自定义搜索词
        media_info.keyword = keyword
        floor = 0
        # 非洗版的情况检查是否存在
        if not over_edition:
            # 检查是否存在
            exist_flag, no_exists, floor = library_check(self.downloader, media_info, rss_info.get("wish_rule"))
            if exist_flag is None and rss_info.get("wish_rule") is not None:
                self.dbhelper.update_rss_movie_state(rssid=rssid, state="R")
                return
            # 已经存在
            if exist_flag:
                log.info("【Subscribe】电影 %s 已存在" % media_info.get_title_string())
                self.finish_rss_subscribe(rssid=rssid, media=media_info)
                return
        else:
            # 洗版时按缺失来下载
            no_exists = {}
            # 把洗版标志加入检索
            media_info.over_edition = over_edition
            # 将当前的优先级传入搜索
            media_info.res_order = self.dbhelper.get_rss_overedition_order(rtype=media_info.type,
                                                                           rssid=rssid)
        # 开始检索
        filter_dict = {
            "restype": rss_info.get('filter_restype'),
            "audio": rss_info.get('filter_audio'),
            "pix": rss_info.get('filter_pix') if rss_info.get("wish_rule") is None else None,
            "wish_rule": rss_info.get("wish_rule"),
            "wish_floor": floor,
            "selection": rss_info.get("selection"),
            "team": rss_info.get('filter_team'),
            "include": re.escape(rss_info.get("filter_include") or ""),
            "exclude": rss_info.get("filter_exclude") or "",
            "rule": rss_info.get('filter_rule'),
            "site": rss_info.get("search_sites")
        }
        media_info._activity_subscription = rss_info.get("_owner")
        media_info._subscription_plan = rss_info.get("_plan")
        if release_day and not self.dbhelper.start_release_search(rssid, tmdbid, release_day):
            self.dbhelper.update_rss_movie_state(rssid=rssid, state="R")
            return
        try:
            search_result, _, _, _ = self.searcher.search_one_media(
                media_info=media_info,
                in_from=SearchType.RSS,
                no_exists=no_exists,
                sites=rss_info.get("search_sites"),
                filters=filter_dict)
        except Exception:
            if release_day:
                self.dbhelper.finish_release_search(tmdbid, release_day, "failed")
            raise
        if release_day:
            self.dbhelper.finish_release_search(tmdbid, release_day, "matched" if search_result else "unmatched")
        if getattr(search_result, "_awaiting_magnet", False) is True:
            self.dbhelper.update_rss_movie_state(rssid=rssid, state="R")
        elif search_result:
            # 洗版
            if over_edition:
                self.update_subscribe_over_edition(rtype=search_result.type,
                                                   rssid=rssid,
                                                   media=search_result)
            else:
                self.finish_rss_subscribe(rssid=rssid, media=media_info)
        else:
            self.dbhelper.update_rss_movie_state(rssid=rssid, state='R')

    def tv_search_need(self, row, media, season, library, *, upgrading=False):
        """Return the uncovered range and whether any missing episodes are in flight."""
        mid, rid = media.tmdb_id, row["id"]
        total, start = int(row.get("total") or 0), int(row.get("current_ep") or 1)
        cached = self.get_subscribe_tv_episodes(rid)
        if upgrading or not total:
            return season_need(mid, season, total, start, cached, library), False

        # The saved list was reduced when downloads were submitted. A fresh
        # inventory can recover gaps even for tasks removed before this upgrade.
        checked = any(s["season"] == season for s in (library or {}).get(mid, []))
        missing = season_need(mid, season, total, start, None if checked else cached, library,
                              tv_info=media.tmdb_info)
        if not missing:
            return {}, False
        missing, waiting = exclude_pending(missing)
        remaining = (missing[mid][0]["episodes"] or list(range(1, total + 1))) if missing else []
        if checked and (row.get("lack") != len(remaining) or
                        (cached is not None and sorted(cached) != remaining)):
            self.dbhelper.update_rss_tv_lack(rssid=rid, lack_episodes=remaining)
        return missing, waiting

    def wait_for_library(self, rssid):
        # Keep the subscription and its rules until the library confirms delivery.
        self.dbhelper.update_rss_tv_lack(rssid=rssid, lack_episodes=[])
        self.dbhelper.update_rss_tv_state(rssid=rssid, state="R")

    def subscribe_search_tv(self, rssid=None, state="D"):
        """
        检索电视剧RSS
        :param rssid: 订阅ID，未输入时检索所有状态为D的，输入时检索该ID任何状态的
        :param state: 检索的状态，默认为队列中才检索
        """
        if rssid:
            rss_tvs = self.get_subscribe_tvs(rid=rssid, with_owner=True)
        else:
            rss_tvs = self.get_subscribe_tvs(state=state, with_owner=True)
        if rss_tvs:
            log.info("【Subscribe】共有 %s 个电视剧订阅需要检索" % len(rss_tvs))
        for rid, rss_info in rss_tvs.items():
            plan = rss_info.get("_plan")
            if plan and plan.pending:
                continue
            # 跳过模糊匹配的
            if rss_info.get("fuzzy_match"):
                continue
            rssid = rss_info.get("id")
            name = rss_info.get("name")
            year = rss_info.get("year") or ""
            tmdbid = rss_info.get("tmdbid")
            over_edition = rss_info.get("over_edition")
            keyword = rss_info.get("keyword")
            # 开始搜索
            if not self.dbhelper.claim_rss_search("TV", rssid, rss_info.get("_revision")):
                continue
            # 识别
            media_info = self.__get_media_info(tmdbid, name, year, MediaType.TV)
            # 未识别到媒体信息
            if not media_info or not media_info.tmdb_info:
                self.dbhelper.update_rss_tv_state(rssid=rssid, state='R')
                continue
            # 取下载设置
            media_info.set_download_info(download_setting=rss_info.get("download_setting"),
                                         save_path=rss_info.get("save_path"))
            # 从登记薄中获取缺失剧集
            season = 1
            if rss_info.get("season"):
                season = int(str(rss_info.get("season")).replace("S", ""))
            # 订阅季
            media_info.begin_season = season
            # 订阅ID
            media_info.rssid = rssid
            media_info._subscription_plan = plan
            if self._finish_started(rss_info, media_info):
                continue
            # 自定义集数
            total_ep = rss_info.get("total")
            current_ep = rss_info.get("current_ep")
            # 自定义搜索词
            media_info.keyword = keyword
            library_no_exists = None
            floor = 0
            if not over_edition:
                exist_flag, library_no_exists, floor = library_check(
                    self.downloader, media_info, rss_info.get("wish_rule"), season, total_ep)
                if exist_flag is None:
                    self.dbhelper.update_rss_tv_state(rssid=rssid, state="R")
                    continue
                # 当前剧集已存在，跳过
                if exist_flag:
                    # 已全部存在
                    if not library_no_exists \
                            or not library_no_exists.get(media_info.tmdb_id):
                        log.info("【Subscribe】电视剧 %s 订阅剧集已全部存在" % (
                            media_info.get_title_string()))
                        # 完成订阅
                        self.finish_rss_subscribe(rssid=rss_info.get("id"),
                                                  media=media_info)
                    continue
            else:
                # 把洗版标志加入检索
                media_info.over_edition = over_edition
                # 将当前的优先级传入检索
                media_info.res_order = self.dbhelper.get_rss_overedition_order(rtype=MediaType.TV,
                                                                               rssid=rssid)

            rss_no_exists, waiting = self.tv_search_need(
                rss_info, media_info, season, library_no_exists, upgrading=over_edition or floor)
            if not rss_no_exists:
                if waiting:
                    log.info(f"【Subscribe】{name} S{season:02} 缺集已在下载队列或等待入库，跳过检索")
                    self.dbhelper.update_rss_tv_state(rssid=rssid, state="R")
                elif total_ep and not over_edition:
                    self.finish_rss_subscribe(rssid=rssid, media=media_info)
                else:
                    self.dbhelper.update_rss_tv_state(rssid=rssid, state="R")
                continue

            # 开始检索
            filter_dict = {
                "episode_bounds": (current_ep, rss_info.get("total_ep")),
                "restype": rss_info.get('filter_restype'),
                "audio": rss_info.get('filter_audio'),
                "pix": rss_info.get('filter_pix') if rss_info.get("wish_rule") is None else None,
                "wish_rule": rss_info.get("wish_rule"),
                "wish_floor": floor,
                "selection": rss_info.get("selection"),
                "team": rss_info.get('filter_team'),
                "include": re.escape(rss_info.get("filter_include") or ""),
                "exclude": rss_info.get("filter_exclude") or "",
                "rule": rss_info.get('filter_rule'),
                "site": rss_info.get("search_sites")
            }
            media_info._activity_subscription = rss_info.get("_owner")
            search_result, no_exists, _, _ = self.searcher.search_one_media(
                media_info=media_info,
                in_from=SearchType.RSS,
                no_exists=rss_no_exists,
                sites=rss_info.get("search_sites"),
                filters=filter_dict)
            if getattr(search_result, "_awaiting_magnet", False) is True and over_edition:
                self.dbhelper.update_rss_tv_state(rssid=rssid, state="R")
            elif search_result \
                    or not no_exists \
                    or not no_exists.get(media_info.tmdb_id):
                # 洗版
                if over_edition:
                    self.update_subscribe_over_edition(rtype=media_info.type,
                                                       rssid=rssid,
                                                       media=search_result)
                elif not floor and (waiting or pending_episodes(media_info.tmdb_id, season, total_ep)):
                    self.wait_for_library(rssid)
                else:
                    # 完成订阅
                    self.finish_rss_subscribe(rssid=rssid, media=media_info)
            elif no_exists:
                # 更新状态
                self.update_subscribe_tv_lack(rssid=rssid,
                                              media_info=media_info,
                                              seasoninfo=no_exists.get(media_info.tmdb_id))

    def update_rss_state(self, rtype, rssid, state):
        """
        根据类型更新订阅状态
        :param rtype: 订阅类型
        :param rssid: 订阅ID
        :param state: 状态 R/D/S
        """
        if rtype == MediaType.MOVIE:
            self.dbhelper.update_rss_movie_state(rssid=rssid, state=state)
        else:
            self.dbhelper.update_rss_tv_state(rssid=rssid, state=state)

    def update_subscribe_over_edition(self, rtype, rssid, media):
        """
        更新洗版订阅
        :param rtype: 订阅类型
        :param rssid: 订阅ID
        :param media: 含订阅信息的媒体信息
        :return 完成订阅返回True，否则返回False
        """
        if not rssid or not media:
            return False
        if not media.res_order or not media.filter_rule:
            # A successful match with no priority ladder has no higher tier to wait for.
            self.finish_rss_subscribe(rssid=rssid, media=media)
            return True
        # 更新订阅命中的优先级
        self.dbhelper.update_rss_filter_order(rtype=media.type,
                                              rssid=rssid,
                                              res_order=media.res_order)
        # 检查是否匹配最高优先级规则
        over_edition_order = self.filter.get_rule_first_order(rulegroup=media.filter_rule)
        if int(media.res_order) >= int(over_edition_order):
            # 完成洗版订阅
            self.finish_rss_subscribe(rssid=rssid, media=media)
            return True
        else:
            self.update_rss_state(rtype=rtype, rssid=rssid, state='R')
        return False

    def check_subscribe_over_edition(self, rtype, rssid, res_order):
        """
        检查洗版订阅的优先级
        :param rtype: 订阅类型
        :param rssid: 订阅ID
        :param res_order: 优先级
        :return 资源更优先返回True，否则返回False
        """
        pre_res_order = self.dbhelper.get_rss_overedition_order(rtype=rtype, rssid=rssid)
        if not pre_res_order:
            return True
        return True if int(pre_res_order) < int(res_order) else False

    def update_subscribe_tv_lack(self, rssid, media_info, seasoninfo):
        """
        更新电视剧订阅缺失集数
        """
        if not seasoninfo:
            return
        self.dbhelper.update_rss_tv_state(rssid=rssid, state='R')
        for info in seasoninfo:
            if str(info.get("season")) == media_info.get_season_seq():
                if info.get("episodes"):
                    log.info("【Subscribe】更新电视剧 %s %s 缺失集数为 %s" % (
                        media_info.get_title_string(),
                        media_info.get_season_string(),
                        len(info.get("episodes"))))
                    self.dbhelper.update_rss_tv_lack(rssid=rssid, lack_episodes=info.get("episodes"))
                break

    def get_subscribe_tv_episodes(self, rssid):
        """
        查询数据库中订阅的电视剧缺失集数
        """
        return self.dbhelper.get_rss_tv_episodes(rssid)
