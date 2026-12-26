"""A display language is scoped to one read, never shared with automation."""
from contextlib import contextmanager
from contextvars import ContextVar

from config import Config

_display = ContextVar("tmdb_display_language", default=None)


def normalize_language(value):
    parts = str(value or "").strip().replace("_", "-").split("-")
    if len(parts) == 1:
        return "zh-CN" if parts[0].lower() in ("", "zh") else parts[0].lower()
    return "%s-%s" % (parts[0].lower(), parts[1].upper())


def server_language():
    return normalize_language((Config().get_config("app") or {}).get("tmdb_language"))


def display_language(default=None):
    return _display.get() or default or server_language()


@contextmanager
def using_language(language):
    token = _display.set(language)
    try:
        yield
    finally:
        _display.reset(token)
