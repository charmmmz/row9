import re
import unicodedata

import cn2an

from app.media import Media, Bangumi, DouBan
from app.media.meta import MetaInfo
from app.utils import StringUtils, ExceptionUtils, RequestUtils
from app.utils.types import MediaType
from config import Config
from version import APP_VERSION

GITHUB_REPOSITORY = "charmmmz/row9"
GITHUB_REPO_URL = f"https://github.com/{GITHUB_REPOSITORY}"
GITHUB_API_REPO_URL = f"https://api.github.com/repos/{GITHUB_REPOSITORY}"


class WebUtils:

    @staticmethod
    def __normalize_search_text(value):
        text = unicodedata.normalize("NFKC", str(value or "")).casefold()
        return re.sub(r"[\W_]+", "", text, flags=re.UNICODE)

    @staticmethod
    def __search_match_rank(keyword, media):
        query = WebUtils.__normalize_search_text(keyword)
        if not query:
            return 3
        titles = [
            WebUtils.__normalize_search_text(getattr(media, "title", "")),
            WebUtils.__normalize_search_text(getattr(media, "original_title", ""))
        ]
        titles = [title for title in titles if title]
        if query in titles:
            return 0
        if any(title.startswith(query) for title in titles):
            return 1
        if any(query in title for title in titles):
            return 2
        return 3

    @staticmethod
    def build_media_search_suggestions(medias, keyword, source=None, limit=8):
        try:
            result_limit = max(1, min(int(limit or 8), 10))
        except (TypeError, ValueError):
            result_limit = 8
        ranked = WebUtils.rank_media_search(medias, keyword, source)
        return [item for item, _ in ranked[:result_limit]]

    @staticmethod
    def rank_media_search(medias, keyword, source=None):
        """
        搜索结果和快捷建议使用相同的排序，保留原始媒体对象供完整列表补充资料。

        标题相关性优先；同一相关性层级内，TMDB 结果按热度、评分人数和评分排序。
        豆瓣结果缺少可比的热度字段，因此会自然保留提供方顺序作为最终兜底。
        """
        suggestions = []
        for provider_rank, media in enumerate(medias or []):
            if not media:
                continue
            media_dict = media.to_dict() or {}
            tmdb_info = getattr(media, "tmdb_info", {}) or {}
            media_type = getattr(media, "type", None)
            type_key = "MOV" if media_type == MediaType.MOVIE else "TV" if media_type else ""
            try:
                popularity = float(tmdb_info.get("popularity") or 0)
            except (TypeError, ValueError):
                popularity = 0
            try:
                vote_count = int(tmdb_info.get("vote_count") or 0)
            except (TypeError, ValueError):
                vote_count = 0
            try:
                vote = float(media_dict.get("vote") or 0)
            except (TypeError, ValueError):
                vote = 0

            suggestion = {
                "id": media_dict.get("id"),
                "tmdbid": media_dict.get("tmdb_id") or media_dict.get("id"),
                "title": media_dict.get("title") or "",
                "original_title": getattr(media, "original_title", "") or "",
                "year": str(media_dict.get("year") or ""),
                "type": type_key,
                "media_type": media_dict.get("media_type") or "",
                "vote": vote,
                "popularity": popularity,
                "vote_count": vote_count,
                "image": media_dict.get("image") or "",
                "overview": media_dict.get("overview") or "",
                "source": str(source or "").lower(),
                "_match_rank": WebUtils.__search_match_rank(keyword, media),
                "_provider_rank": provider_rank,
                "_media": media,
            }
            suggestions.append(suggestion)

        suggestions.sort(key=lambda item: (
            item["_match_rank"],
            -item["popularity"],
            -item["vote_count"],
            -item["vote"],
            item["_provider_rank"]
        ))
        ranked = []
        for suggestion in suggestions:
            suggestion.pop("_match_rank", None)
            suggestion.pop("_provider_rank")
            media = suggestion.pop("_media")
            ranked.append((suggestion, media))
        return ranked

    @staticmethod
    def get_location(ip):
        """
        根据IP址查询真实地址
        """
        url = 'https://sp0.baidu.com/8aQDcjqpAAV3otqbppnN2DJv/api.php?co=&resource_id=6006&t=1529895387942&ie=utf8' \
              '&oe=gbk&cb=op_aladdin_callback&format=json&tn=baidu&' \
              'cb=jQuery110203920624944751099_1529894588086&_=1529894588088&query=%s' % ip
        r = RequestUtils().get_res(url)
        r.encoding = 'gbk'
        html = r.text
        try:
            c1 = html.split('location":"')[1]
            c2 = c1.split('","')[0]
            return c2
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return ""

    @staticmethod
    def get_latest_version():
        """
        获取最新版本号
        """
        try:
            commit_res = RequestUtils(proxies=Config().get_proxies()).get_res(
                f"{GITHUB_API_REPO_URL}/commits/main")
            if commit_res:
                latest_commit = commit_res.json()
                commit_id = latest_commit.get("sha")
                if not commit_id:
                    return None, None, False
                version = f"{APP_VERSION} {commit_id[:7]}"
                url = latest_commit.get("html_url") or f"{GITHUB_REPO_URL}/commits/main"
                return version, url, True
        except Exception as e:
            ExceptionUtils.exception_traceback(e)
        return None, None, False

    @staticmethod
    def get_mediainfo_from_id(mtype, mediaid):
        """
        根据TMDB/豆瓣/BANGUMI获取媒体信息
        """
        if not mediaid:
            return None
        media_info = None
        if str(mediaid).startswith("DB:"):
            # 豆瓣
            doubanid = mediaid[3:]
            info = DouBan().get_douban_detail(doubanid=doubanid, mtype=mtype)
            if not info:
                return None
            title = info.get("title")
            original_title = info.get("original_title")
            year = info.get("year")
            if original_title:
                media_info = Media().get_media_info(title=f"{original_title} {year}",
                                                    mtype=mtype,
                                                    append_to_response="all")
            if not media_info or not media_info.tmdb_info:
                media_info = Media().get_media_info(title=f"{title} {year}",
                                                    mtype=mtype,
                                                    append_to_response="all")
            media_info.douban_id = doubanid
        elif str(mediaid).startswith("BG:"):
            # BANGUMI
            bangumiid = str(mediaid)[3:]
            info = Bangumi().detail(bid=bangumiid)
            if not info:
                return None
            title = info.get("name")
            title_cn = info.get("name_cn")
            year = info.get("date")[:4] if info.get("date") else ""
            media_info = Media().get_media_info(title=f"{title} {year}",
                                                mtype=MediaType.TV,
                                                append_to_response="all")
            if not media_info or not media_info.tmdb_info:
                media_info = Media().get_media_info(title=f"{title_cn} {year}",
                                                    mtype=MediaType.TV,
                                                    append_to_response="all")
        else:
            # TMDB
            info = Media().get_tmdb_info(tmdbid=mediaid,
                                         mtype=mtype,
                                         append_to_response="all")
            if not info:
                return None
            media_info = MetaInfo(title=info.get("title") if mtype == MediaType.MOVIE else info.get("name"))
            media_info.set_tmdb_info(info)

        return media_info

    @staticmethod
    def search_media_infos(keyword, source=None, page=1):
        """
        搜索TMDB或豆瓣词条
        :param: keyword 关键字
        :param: source 渠道 tmdb/douban
        :param: season 季号
        :param: episode 集号
        """
        if not keyword:
            return []
        mtype, key_word, season_num, episode_num, _, content = StringUtils.get_keyword_from_string(keyword)
        if source == "tmdb":
            use_douban_titles = False
        elif source == "douban":
            use_douban_titles = True
        else:
            use_douban_titles = Config().get_config("laboratory").get("use_douban_titles")
        if use_douban_titles:
            medias = DouBan().search_douban_medias(keyword=key_word,
                                                   mtype=mtype,
                                                   season=season_num,
                                                   episode=episode_num,
                                                   page=page)
        else:
            meta_info = MetaInfo(title=content)
            tmdbinfos = Media().get_tmdb_infos(title=meta_info.get_name(),
                                               year=meta_info.year,
                                               mtype=mtype,
                                               page=page)
            medias = []
            for tmdbinfo in tmdbinfos:
                tmp_info = MetaInfo(title=keyword)
                tmp_info.set_tmdb_info(tmdbinfo)
                if meta_info.type != MediaType.MOVIE and tmp_info.type == MediaType.MOVIE:
                    continue
                if tmp_info.begin_season:
                    tmp_info.title = "%s 第%s季" % (tmp_info.title, cn2an.an2cn(meta_info.begin_season, mode='low'))
                if tmp_info.begin_episode:
                    tmp_info.title = "%s 第%s集" % (tmp_info.title, meta_info.begin_episode)
                medias.append(tmp_info)
        return medias
