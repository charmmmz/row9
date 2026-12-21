"""Read-only previews of a single rule group or representative media files."""

import os
import re
from copy import copy, deepcopy
from pathlib import Path
from string import Formatter
from types import SimpleNamespace

from ruamel.yaml import YAML
from sqlalchemy import Integer, cast

from app.db.models import CONFIGFILTERGROUP, CONFIGFILTERRULES
from app.filter import Filter
from app.media.category import CategoryRules
from app.movie_cut import movie_cut
from app.utils.types import MediaType
from web.backend.management import ManagementError, _text
from web.backend.studio import CONFIG, assign, changes, read_path
from config import Config, DEFAULT_MOVIE_FORMAT, DEFAULT_TV_FORMAT


def rule(db, card, body):
    """Replace just one rule in an isolated, ordered copy of the selected group."""
    title = _text(body, "title")
    size = body.get("size", 0)
    episodes = body.get("episodes", 0)
    if type(episodes) is not int or not 0 <= episodes <= 9999:
        raise ManagementError("样例集数应为 0 到 9999 的整数")
    if type(size) not in (int, float) or not 0 <= size <= 100000:
        raise ManagementError("请填写有效的样例大小")
    values = {**card["values"], **changes(card["fields"], body)}
    group_id = str(values["GROUP_ID"])
    group = db.get(CONFIGFILTERGROUP, int(group_id)) if group_id.isdigit() else None
    if not group:
        raise ManagementError("请先选择规则组")
    old = None if card.get("create") else db.get(CONFIGFILTERRULES, int(card["id"]))
    try:
        for field in ("INCLUDE", "EXCLUDE"):
            for line in values[field].splitlines():
                re.compile(line.strip(), re.IGNORECASE)
    except (re.error, OverflowError):
        raise ManagementError("请检查匹配表达式")
    if values.get("SIZE_LIMIT") and not re.fullmatch(r"(?:\d{0,8},)?\d{1,8}", values["SIZE_LIMIT"]):
        raise ManagementError("体积条件请填写最大 GB 数或最小,最大")
    ordered = (
        db.query(CONFIGFILTERRULES)
        .filter_by(GROUP_ID=group_id)
        .order_by(cast(CONFIGFILTERRULES.PRIORITY, Integer), CONFIGFILTERRULES.ID)
        .all()
    )
    draft = CONFIGFILTERRULES(**values, ID=old.ID if old else None, NOTE=old.NOTE if old else "")
    candidates = [draft if r is old else r for r in ordered]
    if draft not in candidates:
        candidates.append(draft)
    candidates.sort(key=lambda r: int(r.PRIORITY or 0))

    sandbox = copy(Filter())
    sandbox._groups = [group]
    # Use only the sample fields checked by Filter. Constructing a full MetaInfo
    # initializes directory classification and can create a missing settings file.
    meta = SimpleNamespace(org_string=title, type=MediaType.TV if episodes else MediaType.MOVIE,
                           total_episodes=episodes, size=round(size * 1024**3), subtitle="",
                           upload_volume_factor=None, download_volume_factor=None)
    # The production matcher treats the first successful rule as the winner.
    # Use the same matcher to distinguish a match shadowed by an earlier rule.
    winner = None
    matched = False
    for record in candidates:
        sandbox._rules = [record]
        if sandbox.check_rules(copy(meta), group_id)[0]:
            if winner is None:
                winner = record
            if record is draft:
                matched = True
    result = "当前草稿匹配" if matched else "当前草稿未匹配"
    if winner is draft:
        result += "，优先级 " + str(draft.PRIORITY)
    elif winner is not None:
        result += f"，组内优先命中「{winner.ROLE_NAME}」"
    else:
        result += "，组内无匹配"
    return {"message": f"{group.GROUP_NAME} · {result}。仅试算，未保存。", "matched": matched,
            "winner": "draft" if winner is draft else str(winner.ID) if winner else None}


_SAMPLES = {
    "movie": ("Interstellar", "星际穿越", "2014", "en", "US", [12, 18, 878], 67.8),
    "tv": ("The Expanse", "苍穹浩瀚", "2015", "en", "US", [18, 10765], 8.6),
    "anime": ("Frieren", "葬送的芙莉莲", "2023", "ja", "JP", [16], 2.4),
}
_MODES = {"copy": "复制", "move": "移动", "link": "硬链接", "softlink": "软链接",
          "rclone": "远程移动", "rclonecopy": "远程复制"}


def _category(rule, kind, info):
    if not rule:
        return "", ""
    if not isinstance(rule, str) or not re.fullmatch(r"[\w.-]{1,100}", rule) or ".." in rule:
        raise ManagementError("请填写分类策略文件名，不带路径或后缀")
    path = Path(Config().get_config_path()) / (rule + ".yaml")
    fallback = False
    if not path.exists() and rule == "default-category":
        path = Path(Config().get_inner_config_path()) / "default-category.yaml"
        fallback = True
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 1024 ** 2:
        raise ManagementError("分类策略不存在或不可读取。请先核对策略名称。")
    try:
        rules = YAML(typ="safe").load(path) or {}
        result = CategoryRules.get_category(rules.get(kind), info)
        if result and (not isinstance(result, str) or result in {".", ".."} or "/" in result or "\\" in result):
            raise ValueError
        return result, "使用内置分类样例" if fallback else ""
    except Exception:
        raise ManagementError("分类策略格式有误，请检查后重试")


def _first(value):
    return (value[0] if value else None) if isinstance(value, list) else value


def _filename(pattern, values):
    try:
        for _, name, spec, conversion in Formatter().parse(pattern):
            if name is not None and (name not in values or spec or conversion):
                raise ValueError
        text = re.sub(r"[-_\s.]*None", "", pattern.format(**values))
        if (not text or len(text) > 2048 or text.startswith("/") or "\\" in text
                or any(p in ("", ".", "..") for p in text.split("/"))):
            raise ValueError
        return text + ".mkv"
    except (ValueError, KeyError, AttributeError, TypeError):
        raise ManagementError("无法按当前重命名格式生成样例，请检查目录和字段名")


def layout(cfg, body, patch, directory=None):
    kind = body.get("kind", "movie")
    if not isinstance(kind, str) or kind not in _SAMPLES:
        raise ManagementError("请选择有效的媒体类型")
    config = deepcopy(cfg)
    for key, value in patch.items():
        assign(config, key, value)
    media = config.get("media") or {}
    movie = kind == "movie"
    pattern = (media.get("movie_name_format") or DEFAULT_MOVIE_FORMAT) if movie else (
        media.get("tv_name_format") or DEFAULT_TV_FORMAT)
    english, chinese, year, lang, region, genres, gb = _SAMPLES[kind]
    show_cut = movie and body.get("id") == "rename" and "{cut}" in pattern
    if show_cut:
        english, chinese, year, genres = "Apocalypse Now", "现代启示录", "1979", [18, 10752]
    title = english if read_path(config, "app.tmdb_language") == "en-US" else chinese
    marker = ".Final.Cut" if show_cut else "" if movie else ".S01E09"
    film = f"{english.replace(' ', '.')}.{year}{marker}.2160p.WEB-DL"
    sample_file = film + ".mkv"
    info = {"genre_ids": genres, "original_language": lang, "origin_country": [region],
            "production_countries": [{"iso_3166_1": region}]}
    directory = directory or {}
    target_kind = "tv" if kind == "anime" and not media.get("anime_path") else kind
    root = directory.get("DEST") or _first(media.get(target_kind + "_path"))
    src = directory.get("SOURCE")
    mode = directory.get("MODE") or read_path(config, "pt.rmt_mode") or "copy"
    warnings = []
    if directory.get("RENAME", True):
        category, note = _category(media.get("category"), target_kind, info)
        if note:
            warnings.append(note)
        cut = movie_cut(film, title, english) if movie else None
        path = _filename(pattern, {
            "title": title, "name": title, "en_title": english, "original_title": english, "original_name": film,
            "cut": cut["name"] if cut else None,
            "videoFormat": "2160p", "year": year, "part": None, "edition": "WEB-DL", "releaseGroup": None,
            "effect": None, "videoCodec": "HEVC", "audioCodec": "DDP", "season": "01", "episode": "09",
            "episode_title": None, "season_episode": "S01E09",
            "tmdbid": {"movie": 28 if show_cut else 157336, "tv": 63639, "anime": 209867}[kind],
        })
    else:
        category, path = "", sample_file
    if not directory.get("DEST") and isinstance(media.get(target_kind + "_path"), list):
        if len(media[target_kind + "_path"]) > 1:
            warnings.append("以首个片库目录演示，实际会按磁盘和空间选择")
    if not root:
        warnings.append("尚未设置对应片库目录")
    same = None
    if src and root:
        try:
            same = os.stat(src).st_dev == os.stat(root).st_dev
        except OSError:
            warnings.append("目标目录不可访问，无法确认磁盘")
    if mode == "link" and same is False:
        warnings.append("跨盘无法硬链接，需要改用复制")
    extra = None
    if mode in ("copy", "rclonecopy") or (mode == "move" and same is False):
        extra = f"{gb:g} GB"
    elif mode == "softlink" or same and mode in ("link", "move"):
        extra = "0 B"
    key = "movie" if movie else "tv"
    items = []
    for card, _, fields in CONFIG["tmdbcache"]:
        if card not in ("metadata", "pictures"):
            continue
        for field in fields:
            if f".{key}." in field["key"] and read_path(config, field["key"]):
                items.append(field["label"].split(" · ")[-1])
    return {"layout": {
        "source": os.path.join(src or "示例下载目录", sample_file),
        "target": os.path.join(root or "待配置片库目录", category, path),
        "category": category or "不分二级目录", "mode": _MODES.get(mode, "待核对"),
        "extra": extra or "待核对", "size": f"{gb:g} GB", "warnings": warnings,
        "metadata": items, "scrape": bool(media.get("nfo_poster")),
    }}
