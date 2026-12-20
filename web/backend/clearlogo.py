"""Title artwork for detail covers. Never substitute a poster or a studio logo."""

import re
from io import BytesIO

from PIL import Image

from app.media import Media
from app.media.tmdb_cache import tmdb_cache


def _language(value):
    code = value.lower().split("-")[0] if isinstance(value, str) else ""
    return code if re.fullmatch("[a-z]{2}", code) else ""


def tmdb_logo_path(kind, mid, original, locale):
    # Fetch /images only if the client has no usable library logo. Include the
    # server language in the URL so a language change cannot reuse the old art.
    return f"/tmdb/logo?kind={kind}&id={mid}&original={_language(original)}&lang={_language(locale)}"


def prepare_logo(data):
    """Remove transparent margins and reject art that is unreadable at banner size."""
    if not data or len(data) > 4 * 1024 * 1024:
        return None
    try:
        with Image.open(BytesIO(data), formats=("PNG", "WEBP")) as source:
            if source.width * source.height > 4_000_000 or source.is_animated:
                return None
            image = source.convert("RGBA")
        alpha = image.getchannel("A")
        low, high = alpha.getextrema()
        if low > 32 or high < 128:
            return None
        image = image.crop(alpha.getbbox())
        if image.width < 120 or image.height < 24 or not 1.1 <= image.width / image.height <= 12:
            return None
        # Black-on-transparent titles disappear against the cover's dark fade.
        # Test visible ink only; transparent pixels can contain arbitrary RGB.
        ink = image.getchannel("A").point(lambda a: 255 if a >= 96 else 0)
        tones = image.convert("L").histogram(mask=ink)
        if sum(tones[55:]) < sum(tones) * 0.05:
            return None
        output = BytesIO()
        image.save(output, format="PNG", compress_level=2)
        return output.getvalue()
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        return None


def tmdb_logo(kind, mid, original):
    media = Media()
    client = media.movie if kind == "MOV" else media.tv
    if not client:
        return None
    languages = list(dict.fromkeys(filter(None, (_language(original), _language(client.language), "en", "null"))))
    images = client.images(mid, include_image_language=",".join(languages))
    if not images or str(images.get("id")) != mid:
        return None
    # Preserve TMDB's ranking within each language. Bound the number of image
    # downloads even when a title has hundreds of localized alternatives.
    candidates = []
    for entry in images.get("logos") or []:
        if not hasattr(entry, "get"):
            continue
        language = entry.get("iso_639_1") or "null"
        path = entry.get("file_path")
        if language in languages and isinstance(path, str) and re.fullmatch(r"/[a-zA-Z0-9_-]+\.(?:png|webp)", path):
            candidates.append((languages.index(language), path))
    for _, path in sorted(candidates, key=lambda item: item[0])[:2]:
        image = tmdb_cache().image("https://image.tmdb.org/t/p/w500" + path)
        if image and (logo := prepare_logo(image[1])):
            return logo
    return None
