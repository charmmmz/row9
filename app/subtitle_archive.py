"""Bounded, in-memory access to text subtitles in Assrt archives."""

import hashlib
import io
import re
import stat
import unicodedata
import zipfile
import zlib
from pathlib import PurePosixPath

from app.subtitle_files import SubtitleError
from config import RMT_SUBEXT

MAX_BYTES = 8 * 1024 * 1024
MAX_ENTRIES = 512
RAR_HEADERS = (b"Rar!\x1a\x07\x00", b"Rar!\x1a\x07\x01\x00")
ZIP_HEADERS = (b"PK\x03\x04", b"PK\x05\x06")


def _path(name):
    if isinstance(name, bytes):
        name = name.decode("gb18030")
    name = unicodedata.normalize("NFC", name or "").replace("\\", "/")
    if (not name or name.startswith("/") or re.search(r"[:?\x00-\x1f]", name)
            or ".." in name.split("/") or PurePosixPath(name).suffix.lower() not in RMT_SUBEXT):
        return None
    return str(PurePosixPath(name))


def _zip_entries(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        if len(archive.infolist()) > MAX_ENTRIES:
            raise SubtitleError("压缩包文件过多，请更换候选", 422)
        for entry in archive.infolist():
            mode = stat.S_IFMT(entry.external_attr >> 16)
            if entry.is_dir() or mode not in (0, stat.S_IFREG) or entry.flag_bits & 1:
                continue
            name = entry.orig_filename
            if not entry.flag_bits & 0x800 and not name.isascii():
                # Older Chinese ZIP writers stored GBK filenames without the UTF-8 flag.
                try:
                    name = name.encode("cp437").decode("gb18030")
                except UnicodeError:
                    pass
            yield name, entry


def _rar_entries(data):
    # Read the directory and checksums independently. libarchive can return
    # damaged stored members without a CRC error.
    try:
        import rarfile
    except ImportError:
        raise SubtitleError("服务器缺少 RAR 支持，请安装 rarfile", 503) from None
    count = 0

    def limit(header):
        nonlocal count
        if header.type == rarfile.RAR_BLOCK_FILE:
            count += 1
            if count > MAX_ENTRIES:
                raise SubtitleError("压缩包文件过多，请更换候选", 422)

    try:
        with rarfile.RarFile(io.BytesIO(data), charset="gb18030", errors="strict", info_callback=limit) as archive:
            if archive.needs_password() or len(archive.volumelist()) > 1:
                raise SubtitleError("不支持加密或分卷的 RAR 字幕包", 422)
            for entry in archive.infolist():
                if entry.is_file() and not entry.is_symlink() and not entry.file_redir:
                    yield entry.filename, entry
    except (rarfile.Error, ValueError, OSError, EOFError):
        raise SubtitleError("无法读取 RAR 字幕包，请更换候选", 422) from None


def _rar_content(data, path, size):
    try:
        from libarchive import ArchiveError, memory_reader
    except (ImportError, OSError, AttributeError):
        raise SubtitleError("服务器缺少 RAR 支持，请安装 libarchive 和 libarchive-c", 503) from None
    fmt = "rar5" if data.startswith(b"Rar!\x1a\x07\x01\x00") else "rar"
    try:
        with memory_reader(data, format_name=fmt, filter_name="none") as archive:
            for index, entry in enumerate(archive):
                if index >= MAX_ENTRIES:
                    break
                if not entry.isreg or entry.islnk or _path(entry.pathname) != path:
                    continue
                if entry.size != size:
                    break
                buf = bytearray()
                for block in entry.get_blocks(65536):
                    if len(buf) + len(block) > size:
                        raise SubtitleError("压缩包内的字幕过大", 422)
                    buf.extend(block)
                return bytes(buf)
    except (ArchiveError, ValueError, OSError):
        raise SubtitleError("无法解压 RAR 字幕包，请更换候选", 422) from None
    raise SubtitleError("无法核对 RAR 包内的字幕文件", 422)


class SubtitleArchive:
    def __init__(self, data):
        if len(data) > MAX_BYTES:
            raise SubtitleError("字幕包过大，请更换候选", 422)
        # Assrt sometimes labels a RAR as .zip, including in its detail API.
        self._rar = data.startswith(RAR_HEADERS)
        if not self._rar and not data.startswith(ZIP_HEADERS):
            raise SubtitleError("未取得有效的 ZIP 或 RAR 字幕包，请更换候选", 422)
        self._data = data
        self._files = {}
        try:
            for name, entry in (_rar_entries if self._rar else _zip_entries)(data):
                path = _path(name)
                if not path or not 0 < (entry.file_size or 0) <= MAX_BYTES:
                    continue
                if path in self._files:
                    raise SubtitleError("压缩包中有重名文件，请更换候选", 422)
                self._files[path] = entry
        except (zipfile.BadZipFile, ValueError, OSError, EOFError):
            raise SubtitleError("无法读取字幕包，请更换候选", 422) from None
        # Some RAR5 headers omit CRCs. Bind those previews to the whole archive.
        stamp = hashlib.sha256(data).hexdigest() if self._rar else None
        self.members = {path: info.CRC if info.CRC is not None else stamp for path, info in self._files.items()}

    def read(self, path):
        entry = self._files[path]
        if self._rar:
            content = _rar_content(self._data, path, entry.file_size)
        else:
            try:
                with zipfile.ZipFile(io.BytesIO(self._data)) as archive, archive.open(entry) as member:
                    content = member.read(MAX_BYTES + 1)
            except (zipfile.BadZipFile, RuntimeError, ValueError, OSError, EOFError, zlib.error):
                raise SubtitleError("无法解压 ZIP 字幕包，请更换候选", 422) from None
        if len(content) != entry.file_size or (entry.CRC is not None and zlib.crc32(content) != entry.CRC):
            raise SubtitleError("压缩包中的字幕校验失败，请更换候选", 422)
        return content

    def matching(self, filename):
        """A filelist member must never fall back to a sibling language or episode."""
        name = _path(filename)
        if not name:
            raise SubtitleError("字幕文件名无效，请更换候选", 422)
        matches = [path for path in self.members
                   if (path if "/" in name else PurePosixPath(path).name).casefold() == name.casefold()]
        if len(matches) != 1:
            raise SubtitleError("单文件下载失败，压缩包内无法唯一匹配所选字幕，请更换候选", 422)
        return self.read(matches[0])
