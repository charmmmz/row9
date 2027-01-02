"""Interpret downloader state without inferring library import or watchability."""
from dataclasses import dataclass


def torrent_fields(row):
    """The bundled Transmission client wraps each raw RPC field in a Field."""
    if callable(getattr(row, "get", None)):
        return row
    return {key: field.value for key, field in row._fields.items()}


@dataclass(frozen=True)
class DownloadState:
    # Keep the unrounded fraction for completion checks. The mobile feed uses percent.
    fraction: float
    state: str
    metadata: bool = False
    # The queue can show a paused seed. Activity still needs its completion event.
    activity: str | None = None

    @property
    def percent(self):
        return round(max(0.0, min(self.fraction, 1.0)) * 100, 1)

    @property
    def complete(self):
        return not self.metadata and (
            self.fraction >= 1 or self.state.lower() in {"finished", "complete", "completed", "seeding", "seed_pending"}
        )

    @classmethod
    def from_mobile(cls, task):
        try:
            percent = float(task.get("progress") or 0)
        except (TypeError, ValueError):
            percent = 0
        return cls(percent / 100, str(task.get("state") or ""))


def torrent_state(row, *, qb):
    code = row.get("state" if qb else "status")
    fraction = float(row.get("progress" if qb else "percentDone") or 0)
    metadata = code in ("metaDL", "forcedMetaDL") or (
        not qb and float(row.get("metadataPercentComplete", 1) or 0) < 1
    )
    if code in ("error", "missingFiles") or (not qb and row.get("error") == 3):
        state = "Error"
    elif code in ("pausedDL", "stoppedDL", "pausedUP", "stoppedUP", 0):
        state = "Stoped"  # Existing client spelling.
    elif code in ("queuedDL", "queuedUP", 3, 5):
        state = "Queued"
    elif code in ("checkingDL", "checkingUP", "checkingResumeData", "moving", 1, 2):
        state = "Checking"
    elif metadata:
        state = "Metadata"
    else:
        state = "Seeding" if fraction >= 1 else "Downloading"

    # Never advance the timeline during verification or a move. For qBittorrent,
    # require an upload-side state as well as a full file before declaring completion.
    if code in (1, 2) or state == "Checking":
        activity = None
    elif state == "Error":
        activity = "download_error"
    elif not qb:
        activity = "complete" if fraction >= 1 else {0: "paused", 3: "queued"}.get(code, "running")
    elif code in ("uploading", "stalledUP", "forcedUP", "pausedUP", "stoppedUP", "queuedUP"):
        activity = "complete" if fraction >= 1 else None
    elif state == "Stoped":
        activity = "paused"
    elif state == "Queued":
        activity = "queued"
    elif code in ("downloading", "forcedDL", "metaDL", "forcedMetaDL", "stalledDL"):
        activity = "running"
    else:
        activity = None
    # A rounded 100% or stale upload state can precede the final bytes.
    remaining = row.get("amount_left" if qb else "leftUntilDone")
    if activity == "complete" and (metadata or (remaining is not None and int(remaining) != 0)):
        activity = None
    return DownloadState(fraction, state, metadata, activity)
