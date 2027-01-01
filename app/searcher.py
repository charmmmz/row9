import log
from app.helper import DbHelper
from app.indexer import Indexer
from config import Config
from app.message import Message
from app.downloader import Downloader
from app.douban_wish import match_release
from app.subscription_selection import SeasonPack
from app.subscription_attempts import apply_preference, eligible
from app.media import Media
from app.helper import ProgressHelper
from app.utils.types import SearchType
from app.search_result_scope import build_search_meta, build_search_result_key, new_search_id, should_record_query_history


def media_search_filters(media):
    seasons = None if media.begin_season is None else media.get_season_list()
    episodes = media.get_episode_list()
    if episodes and not seasons:
        seasons = [1]
    return {"season": seasons, "episode": episodes, "year": media.year, "type": media.type}


def media_search_titles(media):
    """Choose title order for an identified release. Callers decide when to retry."""
    primary = media.cn_name or media.title
    english = media.en_name
    if not english:
        english = media.original_title if media.original_language == "en" else Media().get_tmdb_en_title(media)
    if not english or english == primary:
        return primary, None
    if Config().get_config("laboratory").get("search_en_title"):
        return english, primary
    return primary, english


class Searcher:
    downloader = None
    media = None
    message = None
    indexer = None
    progress = None
    dbhelper = None

    _search_auto = True

    def __init__(self):
        self.downloader = Downloader()
        self.media = Media()
        self.message = Message()
        self.progress = ProgressHelper()
        self.dbhelper = DbHelper()
        self.indexer = Indexer()
        self.init_config()

    def init_config(self):
        self._search_auto = Config().get_config("pt").get('search_auto', True)

    def search_medias(self,
                      key_word: [str, list],
                      filter_args: dict,
                      match_media=None,
                      in_from: SearchType = None):
        """
        根据关键字调用索引器检查媒体
        :param key_word: 检索的关键字，不能为空
        :param filter_args: 过滤条件
        :param match_media: 区配的媒体信息
        :param in_from: 搜索渠道
        :return: 命中的资源媒体信息列表
        """
        if not key_word:
            return []
        if not self.indexer:
            return []
        return self.indexer.search_by_keyword(key_word=key_word,
                                              filter_args=filter_args,
                                              match_media=match_media,
                                              in_from=in_from)

    def search_one_media(self, media_info,
                         in_from: SearchType,
                         no_exists: dict,
                         sites: list = None,
                         filters: dict = None,
                         user_name=None):
        """
        只检索和下载一个资源，用于精确检索下载，由微信、Telegram或豆瓣调用
        :param media_info: 已识别的媒体信息
        :param in_from: 搜索渠道
        :param no_exists: 缺失的剧集清单
        :param sites: 检索哪些站点
        :param filters: 过滤条件，为空则不过滤
        :param user_name: 用户名
        :return: 请求的资源是否全部下载完整，如完整则返回媒体信息
                 请求的资源如果是剧集则返回下载后仍然缺失的季集信息
                 搜索到的结果数量
                 下载到的结果数量，如为None则表示未开启自动下载
        """
        if not media_info:
            return None, {}, 0, 0
        # 进度计数重置
        self.progress.start('search')
        filter_args = media_search_filters(media_info)
        filter_args.update(site=sites, seeders=True)
        if filters:
            filter_args.update(filters)
        if media_info.keyword:
            first_search_name, second_search_name = media_info.keyword, None
        else:
            first_search_name, second_search_name = media_search_titles(media_info)
        rule = filter_args.pop("wish_rule", None)
        floor = filter_args.pop("wish_floor", 0)
        selection = filter_args.pop("selection", None)
        plan = getattr(media_info, "_subscription_plan", None)
        if in_from == SearchType.RSS:
            apply_preference(filter_args, plan)

        def candidates(name):
            items = self.search_medias(key_word=name, filter_args=filter_args,
                                       match_media=media_info, in_from=in_from)
            if rule is None:
                return items
            return [item for item in items if match_release(item, rule, floor)]

        pack = SeasonPack.from_needs(no_exists) if in_from == SearchType.RSS else None
        names = [first_search_name, second_search_name]
        if pack and not media_info.keyword:
            # A show-only query can fill the indexer's result limit with newer seasons.
            primary = media_info.cn_name or media_info.title
            english = media_info.en_name or next((name for name in names if name and name != primary), first_search_name)
            names.insert(0, f"{english} S{pack.season:02d}")
        media_list = []
        seen = set()
        for name in dict.fromkeys(filter(None, names)):
            log.info("【Searcher】开始检索 %s ..." % name)
            found = candidates(name)
            for item in found:
                if pack and item.enclosure:
                    if item.enclosure in seen:
                        continue
                    seen.add(item.enclosure)
                media_list.append(item)
            # A single episode or lower-resolution fallback must not suppress
            # the remaining title searches for a qualifying season pack.
            if any((not rule or item._wish_rank[0]) and (not pack or pack.matches(item))
                   and (in_from != SearchType.RSS or eligible(item, plan, primary_only=True)) for item in found):
                break
        if len(media_list) == 0:
            log.info("【Searcher】%s 未搜索到任何资源" % (second_search_name or first_search_name))
            return None, no_exists, 0, 0
        else:
            interactive_search_types = self.message.get_search_types()
            if in_from in interactive_search_types:
                # 保存搜索记录
                self.dbhelper.delete_all_search_torrents()
                # 搜索结果排序
                media_list = sorted(media_list, key=lambda x: "%s%s%s%s" % (str(x.title).ljust(100, ' '),
                                                                            str(x.res_order).rjust(3, '0'),
                                                                            str(x.site_order).rjust(3, '0'),
                                                                            str(x.seeders or 0).rjust(10, '0')),
                                    reverse=True)
                # 插入数据库
                self.dbhelper.insert_search_results(media_list)
                # 微信未开自动下载时返回
                if not self._search_auto:
                    return None, no_exists, len(media_list), None
            elif should_record_query_history(in_from, interactive_search_types):
                history_media_list = sorted(media_list, key=lambda x: "%s%s%s%s" % (str(x.title).ljust(100, ' '),
                                                                                    str(x.res_order).rjust(3, '0'),
                                                                                    str(x.site_order).rjust(3, '0'),
                                                                                    str(x.seeders or 0).rjust(10, '0')),
                                            reverse=True)
                self.__record_query_history(media_list=history_media_list,
                                            media_info=media_info,
                                            search_name=first_search_name,
                                            filters=filters,
                                            in_from=in_from)
            # 择优下载
            if in_from == SearchType.RSS:
                for item in media_list:
                    item._activity_subscription = getattr(media_info, "_activity_subscription", None)
                    item._subscription_plan = plan
                    item._subscription_selection = selection
                    item._check_subscription_queue = (hasattr(media_info, "_activity_subscription")
                                                      and not media_info.over_edition and not floor)
            download_items, left_medias = self.downloader.batch_download(in_from=in_from,
                                                                         media_list=media_list,
                                                                         need_tvs=no_exists,
                                                                         user_name=user_name)
            # 统计下载情况，下全了返回True，没下全返回False
            if not download_items:
                log.info("【Searcher】%s 未下载到资源" % media_info.title)
                return None, left_medias, len(media_list), 0
            else:
                log.info("【Searcher】实际下载了 %s 个资源" % len(download_items))
                # 还有剩下的缺失，说明没下完，返回False
                if left_medias:
                    return None, left_medias, len(media_list), len(download_items)
                # 全部下完了
                else:
                    return download_items[0], no_exists, len(media_list), len(download_items)

    def __record_query_history(self, media_list, media_info, search_name, filters=None, in_from=None):
        """
        保存自动触发的资源检索结果，使其与手动搜索同处 Query 历史。
        """
        search_id = new_search_id()
        content = self.__query_history_title(media_info, search_name)
        identity_tmdbid = getattr(media_info, "tmdb_id", None)
        identity_type = getattr(media_info, "type", None)
        search_key = build_search_result_key(content=content,
                                             ident_flag=True,
                                             filters=filters or {},
                                             tmdbid=identity_tmdbid,
                                             media_type=identity_type)
        search_meta = build_search_meta(search_word=content,
                                        filters=filters or {},
                                        unident=False,
                                        tmdbid=identity_tmdbid,
                                        media_type=identity_type,
                                        search_key=search_key,
                                        source=getattr(in_from, "value", str(in_from or "")),
                                        media_info=media_info)
        self.dbhelper.delete_search_torrents_by_search_key(owner="background", search_key=search_key,
                                                           tmdbid=identity_tmdbid,
                                                           media_type=identity_type,
                                                           exclude_search_id=search_id)
        self.dbhelper.insert_search_results(owner="background", media_items=media_list,
                                            ident_flag=True,
                                            title=content,
                                            search_id=search_id,
                                            search_key=search_key,
                                            search_meta=search_meta)

    @staticmethod
    def __query_history_title(media_info, search_name):
        if getattr(media_info, "keyword", None):
            return media_info.keyword
        get_title_string = getattr(media_info, "get_title_string", None)
        if callable(get_title_string):
            title = get_title_string()
            if title:
                return title
        return search_name
