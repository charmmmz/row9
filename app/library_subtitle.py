# -*- coding: utf-8 -*-

import os


SUPPORTED_SUBTITLE_EXTENSIONS = {".srt", ".ass", ".ssa", ".vtt", ".sub", ".idx"}
VIDEO_EXTENSIONS = {".mp4", ".mkv", ".avi", ".mov", ".m4v", ".ts", ".m2ts", ".wmv", ".flv", ".webm"}
LANGUAGE_ALIASES = {
    "zh-cn": "zh-CN",
    "zh": "zh-CN",
    "zho": "zh",
    "chi": "zh",
    "cmn": "zh",
    "yue": "yue",
    "zh-hans": "zh-CN",
    "chs": "zh-CN",
    "sc": "zh-CN",
    "zh-tw": "zh-TW",
    "zh-hant": "zh-TW",
    "cht": "zh-TW",
    "tc": "zh-TW",
    "zh-hk": "zh-HK",
    "eng": "eng",
    "en": "eng",
    "english": "eng",
}


class LibrarySubtitleService:
    def __init__(self, media_db=None, media_paths=None):
        if media_db is None:
            from app.db import MediaDb
            media_db = MediaDb()
        self.media_db = media_db
        if media_paths is None:
            media_paths = self.__load_movie_paths()
        self.media_paths = self.__normalize_media_paths(media_paths)

    def list_items(self, page=1, page_size=30, keyword=None, sort_by="title"):
        page, page_size = self.__normalize_page(page, page_size)
        sort_by = "date_created" if sort_by == "date_created" else "title"
        rows, total = self.media_db.list_synced_items(item_type=["Movie", "movie"],
                                                      keyword=(keyword or "").strip() or None,
                                                      page=page,
                                                      page_size=page_size,
                                                      sort_by=sort_by)
        items = []
        for row in rows:
            if not self.__is_movie(row):
                continue
            items.append(self.__row_to_item(row))
        return {
            "code": 0,
            "items": items,
            "total": total,
            "page": page,
            "page_size": page_size,
        }

    def build_download_payload(self, item_id):
        row = self.__get_item(item_id)
        if not row:
            raise ValueError("媒体库项目不存在")
        if not self.__is_movie(row):
            raise ValueError("当前仅支持电影字幕下载")
        path = self.__resolve_media_path(getattr(row, "PATH", None))
        if not path:
            raise ValueError("媒体库项目没有文件路径")
        return {
            "path": path,
            "name": os.path.basename(path) or getattr(row, "TITLE", ""),
        }

    def scan_existing_subtitles(self, media_path):
        if not media_path or not os.path.isfile(media_path):
            return []
        directory = os.path.dirname(media_path)
        media_stem = os.path.splitext(os.path.basename(media_path))[0]
        if not os.path.isdir(directory):
            return []

        subtitles = []
        try:
            filenames = sorted(os.listdir(directory))
        except OSError:
            return []
        # Movie.4K.zh.srt belongs to Movie.4K.mkv, even if Movie.mkv is also present.
        other_versions = tuple(
            os.path.splitext(name)[0] + "." for name in filenames
            if name.startswith(media_stem + ".") and os.path.splitext(name)[1].lower() in VIDEO_EXTENSIONS
            and os.path.splitext(name)[0] != media_stem
        )
        for filename in filenames:
            if filename.startswith(other_versions):
                continue
            subtitle = self.__subtitle_info(directory, filename, media_stem)
            if subtitle:
                subtitles.append(subtitle)
        return subtitles

    @staticmethod
    def __normalize_page(page, page_size):
        try:
            page = max(1, int(page or 1))
        except (TypeError, ValueError):
            page = 1
        try:
            page_size = max(1, min(100, int(page_size or 30)))
        except (TypeError, ValueError):
            page_size = 30
        return page, page_size

    @staticmethod
    def __is_movie(row):
        return getattr(row, "ITEM_TYPE", None) in ("Movie", "movie")

    def __get_item(self, item_id):
        if hasattr(self.media_db, "get_synced_item"):
            return self.media_db.get_synced_item(item_id)
        rows, _ = self.media_db.list_synced_items(item_type="Movie", page=1, page_size=100)
        for row in rows:
            if str(getattr(row, "ID", "")) == str(item_id):
                return row
        return None

    def __row_to_item(self, row):
        server_path = getattr(row, "PATH", None) or ""
        path = self.__resolve_media_path(server_path)
        exists = os.path.isfile(path)
        subtitles = self.scan_existing_subtitles(path) if exists else []
        return {
            "id": str(getattr(row, "ID", "") or ""),
            "server": getattr(row, "SERVER", None),
            "library": getattr(row, "LIBRARY", None),
            "item_id": getattr(row, "ITEM_ID", None),
            "type": getattr(row, "ITEM_TYPE", None),
            "title": getattr(row, "TITLE", None),
            "original_title": getattr(row, "ORGIN_TITLE", None),
            "year": getattr(row, "YEAR", None),
            "tmdbid": getattr(row, "TMDBID", None),
            "imdbid": getattr(row, "IMDBID", None),
            "path": path,
            "server_path": server_path,
            "date_created": getattr(row, "DATE_CREATED", None),
            "name": os.path.basename(path) if path else getattr(row, "TITLE", None),
            "exists": exists,
            "downloadable": exists and self.__is_supported_video(path),
            "subtitles": subtitles,
            "subtitle_count": len(subtitles),
        }

    @staticmethod
    def __load_movie_paths():
        try:
            from config import Config
            media = Config().get_config("media") or {}
        except Exception:
            return []
        movie_paths = media.get("movie_path")
        if isinstance(movie_paths, list):
            return movie_paths
        if movie_paths:
            return [movie_paths]
        return []

    @classmethod
    def __normalize_media_paths(cls, paths):
        normalized_paths = []
        for path in paths or []:
            normalized_path = cls.__normalize_path(path)
            if normalized_path and normalized_path not in normalized_paths:
                normalized_paths.append(normalized_path)
        return normalized_paths

    @staticmethod
    def __normalize_path(path):
        if not path:
            return ""
        return os.path.normpath(str(path).replace("\\", "/"))

    def __resolve_media_path(self, media_server_path):
        path = self.__normalize_path(media_server_path)
        if not path:
            return ""
        if os.path.isfile(path):
            return path
        fallback = ""
        for media_path in self.media_paths:
            mapped_path = self.map_to_media_root(path, media_path)
            if not mapped_path:
                continue
            if os.path.isfile(mapped_path):
                return mapped_path
            if not fallback:
                fallback = mapped_path
        return fallback or path

    @classmethod
    def map_to_media_root(cls, media_server_path, media_root):
        server_parts = cls.__split_path(media_server_path)
        root_parts = cls.__split_path(media_root)
        if not server_parts or not root_parts:
            return ""
        max_tail_len = min(len(root_parts), len(server_parts))
        for tail_len in range(max_tail_len, 0, -1):
            root_tail = root_parts[-tail_len:]
            for index in range(0, len(server_parts) - tail_len + 1):
                if server_parts[index:index + tail_len] == root_tail:
                    return "/" + "/".join(root_parts + server_parts[index + tail_len:])
        return ""

    @staticmethod
    def __split_path(path):
        return [part for part in (path or "").split("/") if part]

    @staticmethod
    def __is_supported_video(path):
        return os.path.splitext(path or "")[-1].lower() in VIDEO_EXTENSIONS

    def __subtitle_info(self, directory, filename, media_stem):
        stem, ext = os.path.splitext(filename)
        if ext.lower() not in SUPPORTED_SUBTITLE_EXTENSIONS:
            return None
        if stem != media_stem and not stem.startswith("%s." % media_stem):
            return None
        path = os.path.join(directory, filename)
        if not os.path.isfile(path):
            return None
        suffix = stem[len(media_stem):].lstrip(".")
        tokens = [token for token in suffix.split(".") if token]
        return {
            "filename": filename,
            "path": path,
            "extension": ext.lstrip(".").lower(),
            "language": self.__detect_language(tokens),
            "source": self.__detect_source(tokens),
            "size": os.path.getsize(path),
        }

    @staticmethod
    def __detect_language(tokens):
        for token in tokens:
            language = LANGUAGE_ALIASES.get(token.lower().replace("_", "-"))
            if language:
                return language
        return ""

    @staticmethod
    def __detect_source(tokens):
        for token in tokens:
            if token.lower() == "assrt":
                return "assrt"
            if token.lower() in ("opensubtitles", "opensubtitle"):
                return "opensubtitles"
        return ""
