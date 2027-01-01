import re


def expand_atmos_label(title):
    """DDPA followed by a channel layout is a release claim. Plain DDP is not."""
    return re.sub(r"(?i)(?<![a-z0-9])DDPA(?=[ ._-]*(?:5|7)[ ._-]1(?![a-z0-9]))",
                  "DDP Atmos", title)


_FORMATS = {
    "truehd": (r"TRUE[ ._-]?HD", "TrueHD"),
    "ddplus": (r"DD\+|DDP(?:LUS)?|E[ ._-]?AC[ ._-]?3|EC[ ._-]?3|DOLBY[ ._-]+DIGITAL[ ._-]+PLUS", "DD+"),
    # The video encoder can follow a plain DTS track, e.g. DTS.x265.
    "dtsx": (r"DTS[ ._:-]*X(?!\d{3})", "DTS:X"),
    "dtshdma": (r"DTS[ ._-]*HD[ ._-]*MA", "DTS-HD MA"),
    "dtshd": (r"DTS[ ._-]*HD", "DTS-HD"),
    "dts": (r"DTS", "DTS"),
    "dd": (r"AC[ ._-]?3|DD(?!\+)|DOLBY[ ._-]+DIGITAL", "Dolby Digital"),
    "aac": (r"AAC", "AAC"),
    "flac": (r"FLAC", "FLAC"),
    "pcm": (r"L?PCM", "PCM"),
    "atmos": (r"ATMOS", "Atmos（编码未标注）"),
}
_AUDIO_TOKEN = re.compile(
    r"(?<![a-z0-9])(?:" + "|".join(f"(?P<{key}>{pattern})" for key, (pattern, _) in _FORMATS.items())
    + r")(?![a-z])", re.IGNORECASE,
)
_ATMOS_CARRIER = {"truehd": "TrueHD Atmos", "ddplus": "DD+ Atmos"}
_CHANNEL_GAP = re.compile(r"[\W_]*(?:\d(?:[. _]\d){0,2}[\W_]*)?(?:dolby[\W_]*)?", re.IGNORECASE)
SEARCH_AUDIO_FILTER_ORDER = (*_ATMOS_CARRIER.values(), "DTS:X",
                             *(label for key, (_, label) in _FORMATS.items() if key != "dtsx"),
                             "未标注")


def get_search_audio_tags(torrent_name, parsed_audio=None):
    """Label the audio advertised by the release, including older search results."""
    for value in (expand_atmos_label(torrent_name or ""), parsed_audio):
        tokens = list(_AUDIO_TOKEN.finditer(value or ""))
        if not tokens:
            continue
        tags = {index: _FORMATS[token.lastgroup][1] for index, token in enumerate(tokens)}
        for index, token in enumerate(tokens):
            if token.lastgroup != "atmos":
                continue
            for carrier_index in (index - 1, index + 1):
                if not 0 <= carrier_index < len(tokens):
                    continue
                carrier = tokens[carrier_index]
                label = _ATMOS_CARRIER.get(carrier.lastgroup)
                first, second = sorted((token, carrier), key=lambda match: match.start())
                if label and _CHANNEL_GAP.fullmatch(value[first.end():second.start()]):
                    tags[carrier_index] = label
                    del tags[index]
                    break
        return [label for label in SEARCH_AUDIO_FILTER_ORDER if label in tags.values()]
    return ["未标注"]
