"""Manual subtitle selection for a single verified library file."""

import re
from concurrent.futures import ThreadPoolExecutor
from pathlib import PurePosixPath
from urllib.parse import urljoin, urlsplit

import requests

import log
from app.helper.assrt import Assrt, AssrtError
from app.media import Media
from app.subtitle import subtitle_language_tag
from app.subtitle_archive import MAX_BYTES, RAR_HEADERS, ZIP_HEADERS, SubtitleArchive
from app.subtitle_files import SubtitleError, digest
from app.utils.types import MediaType
from config import Config, RMT_MEDIAEXT, RMT_SUBEXT

_EPISODE = re.compile(r"(?i)(?:s(\d{1,3})[ ._-]*e|(?<!\d)(\d{1,3})x)(\d{1,4})(?!\d)")
_SEASON = re.compile(r"(?i)(?<![a-z0-9])s(\d{1,3})(?!\d)|第\s*(\d{1,3})\s*季")


def _filename(name):
    return PurePosixPath(str(name or "").replace("\\", "/")).name


def _label(value):
    text = str(value or "")
    if "://" in text or "?" in text or "\x00" in text:
        return ""
    return _filename(text)[:250]


def _episode_matches(name, code, parent=""):
    if not code:
        return True
    # Prefer the individual file over the headline of a season pack.
    for text in (name, parent):
        numbered = {f"S{int(a or b):02}E{int(e):02}" for a, b, e in _EPISODE.findall(text)}
        if numbered:
            return numbered == {code}
        episodes = re.findall(r"(?i)(?<![a-z0-9])ep?(\d{1,4})(?!\d)|第\s*(\d{1,4})\s*集", text)
        if not episodes and text == name:
            number = re.match(r"^(\d{1,3})[. _-]", name)
            if number:
                episodes = [(number[1], "")]
        if episodes:
            seasons = _SEASON.findall(text + " " + parent)
            return {f"S{int(a or b):02}E{int(e or n):02}" for a, b in seasons for e, n in episodes} == {code}
    return False


def _release(text):
    for pattern, name in ((r"remux", "Remux"), (r"web[. _-]?dl", "WEB-DL"),
                          (r"web[. _-]?rip", "WEBRip"), (r"blu[. _-]?ray|bdrip", "BluRay"),
                          (r"hdtv", "HDTV")):
        if re.search(pattern, text, re.I):
            return name
    return ""


def _quality(text):
    match = re.search(r"(?i)(2160p|4k|1080p|720p)", text)
    return match[1].lower().replace("4k", "2160p") if match else ""


def _release_key(name):
    path = PurePosixPath(name)
    stem = path.stem if path.suffix.lower() in RMT_SUBEXT + RMT_MEDIAEXT else path.name
    return re.sub(r"[.\s_-]+", " ", stem.casefold()).strip()


def describe(candidate, video, original=None):
    release = _label(candidate.get("video_name")) or _label(candidate.get("name"))
    source, quality = _release(release), _quality(release)
    rate = re.search(r"(?i)(?<!\d)(\d{2}(?:\.\d+)?)\s*fps", release)
    fmt = _label(candidate.get("format")).upper()
    # Compare against one release. Do not mix specs from two different filenames.
    reference = original if original and _release(original) and _quality(original) else video
    # Never infer sync or a frame rate from resolution alone.
    return {
        "name": release or "未标注发布名", "language": _label(candidate.get("language")) or "语言未知",
        "format": "SRT" if fmt in ("SUBRIP", "SUBRIP(SRT)") else fmt or "格式未知",
        "release": " ".join(filter(None, (quality, source))),
        "rate": rate[1] + " fps" if rate else "",
        "match": bool(source and source == _release(reference) and quality and quality == _quality(reference)),
        "filename_match": bool(original and release and _release_key(release) == _release_key(original)),
    }


def _aliases(item):
    """Supplement the library's two names without changing its metadata locale."""
    mid = str(item.get("tmdbid") or "")
    if not re.fullmatch(r"[1-9]\d{0,15}", mid):
        return []
    series = bool(item.get("episode_code"))
    field = "name" if series else "title"
    try:
        info = Media().get_tmdb_info(MediaType.TV if series else MediaType.MOVIE, int(mid),
                                     append_to_response="translations", chinese=False) or {}
        names = {}
        for row in (info.get("translations") or {}).get("translations") or []:
            value = (row.get("data") or {}).get(field)
            if value:
                names[(row.get("iso_639_1"), row.get("iso_3166_1"))] = value
        titles = [info.get("original_" + field), names.get(("en", "US")) or names.get(("en", "GB")),
                  names.get(("zh", "CN")) or names.get(("zh", "TW")) or names.get(("zh", "HK"))]
        return [title for title in titles if isinstance(title, str) and title.strip()]
    except (requests.RequestException, RuntimeError, ValueError, TypeError, AttributeError):
        # TMDB may be offline or unconfigured. The local identities still work.
        return []


def _fps(value):
    try:
        rate = float(value)
        return round(rate, 3) if 0 < rate < 1000 else None
    except (ValueError, TypeError):
        return None


def _rank(row):
    label = row[1]
    language = label["language"]
    if re.search(r"简|簡|chs|zh-cn", language, re.I):
        script = 0
    elif re.search(r"繁|cht|zh-tw", language, re.I):
        script = 1
    else:
        script = 2 if "中文" in language else 3
    return (not label["hash_match"], not label.get("filename_match"), not label["match"], script,
            label["rate_mismatch"], not (label["rate"] and label["video_rate"]))


def search_sources(providers, item):
    """One failed source must not discard candidates from another."""
    merged, warnings = [], []
    video_rate = _fps(item.get("video_rate"))
    with ThreadPoolExecutor(max_workers=2) as pool:
        jobs = [(provider, pool.submit(provider.search, item)) for provider in providers.values()]
        for provider, job in jobs:
            try:
                rows = job.result()
            except (AssrtError, requests.RequestException, RuntimeError, ValueError):
                warnings.append(f"{provider.name} 搜索失败，请检查连接、账号或请求额度")
                continue
            if provider.partial:
                warnings.append(f"{provider.name} 部分请求失败，结果可能不完整")
            for sid, label in rows:
                rate = _fps(label["rate"].removesuffix(" fps"))
                mismatch = bool(video_rate and rate and abs(video_rate - rate) > 0.005)
                merged.append((sid, {"hash_match": False, **label, "source": provider.source,
                                     "filename_match": bool(label.get("filename_match") and not mismatch),
                                     "match": label["match"] and not mismatch,
                                     "video_rate": f"{video_rate:g} fps" if video_rate else "",
                                     "rate_mismatch": mismatch}))
    if warnings and not merged:
        raise SubtitleError("。".join(warnings), 503)
    return sorted(merged, key=_rank), warnings


def _fetch(url, base_url):
    origin = urlsplit(base_url or "https://api.assrt.net")
    for _ in range(4):
        parsed = urlsplit(url)
        # Assrt still issues signed HTTP links for its numbered file servers.
        # Upgrade before the first request, including after a redirect.
        if parsed.scheme == "http" and re.fullmatch(r"file[0-9]+\.assrt\.net", parsed.netloc, re.I):
            parsed = parsed._replace(scheme="https")
            url = parsed.geturl()
        host = parsed.hostname or ""
        configured = (parsed.scheme, parsed.netloc) == (origin.scheme, origin.netloc)
        trusted = host == "assrt.net" or host.endswith(".assrt.net")
        if (not host or parsed.username or parsed.password or parsed.scheme not in ("http", "https")
                or not configured and not (trusted and parsed.scheme == "https")):
            raise SubtitleError("字幕下载地址不可用，请更换候选", 502)
        with requests.get(url, timeout=(4, 12), stream=True, allow_redirects=False,
                          proxies=Config().get_proxies() or {}) as response:
            if response.is_redirect:
                url = urljoin(url, response.headers["Location"])
                continue
            if response.status_code in (404, 410):
                log.info(f"【片库字幕】Assrt 下载链接返回 HTTP {response.status_code}")
                raise SubtitleError("Assrt 下载链接失效，请换一个候选", 502)
            if response.status_code != 200:
                break
            content = bytearray()
            for block in response.iter_content(65536):
                content.extend(block)
                if len(content) > MAX_BYTES:
                    raise SubtitleError("字幕文件过大，请更换候选", 422)
            if content:
                return bytes(content)
            break
    raise SubtitleError("未能下载字幕，请重新搜索", 502)


def _check_content(data, ext):
    if not data or len(data) > MAX_BYTES:
        raise SubtitleError("字幕为空或超出大小限制", 422)
    if data.startswith(RAR_HEADERS + ZIP_HEADERS):
        raise SubtitleError("收到压缩包，未取得可用的字幕文件", 422)
    # Only check structural ASCII markers; preserve original encoding and line endings.
    sample = data.decode("utf-16", errors="ignore") if data.startswith((b"\xff\xfe", b"\xfe\xff")) \
        else data.decode("ascii", errors="ignore")
    pattern = r"(?m)^\s*\d{1,3}:\d\d:\d\d[,.]\d+\s*-->" if ext == ".srt" else r"(?im)^\s*Dialogue\s*:"
    if not re.search(pattern, sample) or re.search(r"(?i)<(?:!doctype|html)\b", sample[:256]):
        raise SubtitleError("文件内容与字幕格式不符，请更换候选", 422)
    return data


class AssrtDownload:
    """Preview and read a single Assrt result, using only its own parent as fallback."""

    def __init__(self, download, base_url):
        self.base_url = base_url
        self.url = download["url"]
        self.parent = download.get("archive_url")
        self.name = _filename(download.get("filename"))
        self.archive = None
        self.members = {}
        if not _label(self.name):
            return
        ext = PurePosixPath(self.name).suffix.lower()
        if ext in (".zip", ".rar"):
            self.archive = SubtitleArchive(self._download(self.url))
            self.members = self.archive.members
        elif ext in RMT_SUBEXT:
            self.members = {download["filename"]: None}

    def _download(self, url):
        try:
            return _fetch(url, self.base_url)
        except requests.RequestException:
            raise SubtitleError("Assrt 下载失败，请稍后重试", 502) from None

    def read(self, member):
        if member not in self.members:
            raise SubtitleError("字幕候选已更新，请重新搜索")
        ext = PurePosixPath(member).suffix.lower()
        if self.archive:
            return _check_content(self.archive.read(member), ext)
        try:
            data = self._download(self.url)
            if data.startswith(RAR_HEADERS + ZIP_HEADERS):
                data = SubtitleArchive(data).matching(member)
            return _check_content(data, ext)
        except SubtitleError:
            if not self.parent or self.parent == self.url:
                raise
        archive = SubtitleArchive(self._download(self.parent))
        content = _check_content(archive.matching(member), ext)
        log.info("【片库字幕】Assrt 单文件下载失败，已从完整字幕包取回所选字幕")
        return content


class CandidateSource:
    source = "assrt"
    name = "Assrt"

    def __init__(self):
        settings = Config().get_config("subtitle") or {}
        cfg = settings.get("assrt") or {}
        self.base_url = cfg.get("base_url")
        self.api = Assrt(cfg.get("token"), self.base_url, strict=True)
        self.enabled = settings.get("server") == "assrt" and self.api.is_configured()

    def search(self, item):
        rows = self.api.search_candidates({**item, "aliases": _aliases(item)}, downloadable_only=True)
        self.partial = self.api.partial
        result = []
        for candidate in rows:
            sid = str(candidate.get("id") or "")
            if not sid.isdigit():
                continue
            label = describe(candidate, item["file"], item.get("original_file"))
            code = item.get("episode_code")
            if code:
                files = candidate.get("files") or []
                # When only the archive title is available, require an exact
                # episode on a member at review time before offering a save.
                pack = not files and not _EPISODE.search(label["name"]) and any(
                    code.startswith(f"S{int(a or b):02}E") for a, b in _SEASON.findall(label["name"]))
                if not pack and not any(_episode_matches(name, code, label["name"]) for name in files or [""]):
                    continue
                if pack:
                    label["match"] = False
                    label["filename_match"] = False
            result.append((sid, label))
        return result

    def options(self, sid, episode, release, chosen=None):
        """Only read an archive in memory. Never unpack provider paths into a directory."""
        for download in self.api.get_downloads(sid):
            source = AssrtDownload(download, self.base_url)
            for member, stamp in source.members.items():
                filename = _label(member)
                ext = PurePosixPath(filename).suffix.lower()
                if ext not in RMT_SUBEXT or not _episode_matches(filename, episode, source.name + " " + release):
                    continue
                tag = subtitle_language_tag(filename, download.get("language"))
                key = digest((sid, source.name, member, stamp, tag))
                if chosen is None:
                    yield key, filename, tag, ext
                elif key == chosen:
                    yield source.read(member)
                    return


class OpenSubtitleSource:
    """Chinese subtitles from the configured Jellyfin Open Subtitles plugin."""
    source = "opensubtitles"
    name = "OpenSubtitles"
    partial = False

    def __init__(self, server, item_id, primary):
        self.server = server
        self.item_id = item_id
        self.primary = primary

    @staticmethod
    def _language(name):
        if re.search(r"简|簡|(?<![a-z])(?:chs|zh[._-](?:cn|hans)|hans|simplified)(?![a-z])", name, re.I):
            return "简体中文", ".zh-CN"
        if re.search(r"繁|(?<![a-z])(?:cht|zh[._-](?:tw|hk|hant)|hant|traditional)(?![a-z])", name, re.I):
            return "繁体中文", ".zh-TW"
        return "中文", ".zho"

    def search(self, item):
        rows = self.server.search_chinese_subtitles(self.item_id)
        unique = {}
        for row in rows:
            if not isinstance(row, dict) or row.get("ProviderName") not in ("Open Subtitles", "OpenSubtitles"):
                continue
            sid = str(row.get("Id") or "")
            ext = "." + str(row.get("Format") or "").lower().lstrip(".")
            name = _label(row.get("Name"))
            if (not re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,255}", sid)
                    or ext not in RMT_SUBEXT or not name
                    or row.get("ThreeLetterISOLanguageName") not in ("zho", "chi", "zh")
                    or not _episode_matches(name, item.get("episode_code"))):
                continue
            language, tag = self._language(name)
            label = describe({"name": name, "format": ext[1:], "language": language},
                             item["file"], item.get("original_file"))
            rate = _fps(row.get("FrameRate"))
            if rate:
                label["rate"] = f"{rate:g} fps"
            # Jellyfin's item hash only applies to the main file of a multi-version item.
            label["hash_match"] = self.primary and row.get("IsHashMatch") is True
            unique.setdefault(sid, ({"id": sid, "ext": ext, "tag": tag}, label))
        return list(unique.values())

    def options(self, sid, episode, release, chosen=None):
        if not _episode_matches(release, episode):
            return
        ext = sid["ext"]
        key = digest((sid["id"], ext, sid["tag"]))
        if chosen is None:
            # Do not spend a download credit to preview the suggested filename.
            filename = release if release.lower().endswith(ext) else release + ext
            yield key, filename, sid["tag"], ext
        elif chosen == key:
            try:
                content = self.server.read_remote_subtitle(sid["id"], MAX_BYTES)
            except (requests.RequestException, ValueError, RuntimeError):
                raise SubtitleError("OpenSubtitles 下载失败，请检查账号、额度或重新搜索", 502) from None
            yield _check_content(content, ext)
