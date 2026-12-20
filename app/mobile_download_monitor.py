# -*- coding: utf-8 -*-

import json
import time

from app.download_media_identity import build_download_identity_index, download_lookup_id, find_download_identity_for_torrent, \
    merge_download_identity, tmdb_key
from app.download_state import DownloadState
from app.mobile_push import build_live_activity_media_info_text, build_live_activity_payload, \
    live_activity_display_title, matches_push_app, now_text
from app.search_result_scope import normalize_media_type
from app.utils import ExceptionUtils


class MobileDownloadMonitor:
    def __init__(
            self,
            store=None,
            downloader=None,
            sender=None,
            config=None,
            event_notifier=None,
            activity_feed=None,
            dbhelper=None,
            media_handler=None
    ):
        self.store = store or self._default_store()
        self.downloader = downloader or self._default_downloader()
        self.config = config if config is not None else ({} if sender else self._default_config())
        self.sender = sender or self._default_sender(self.config)
        self.event_notifier = event_notifier or self._default_event_notifier(self.store, self.config)
        self.activity_feed = activity_feed
        self.dbhelper = dbhelper
        self.media_handler = media_handler
        self._load_default_dbhelper = dbhelper is None and sender is None
        self._load_default_media_handler = media_handler is None and sender is None
        self._respect_config = config is not None or sender is None

    def run_once(self):
        if self._respect_config and not self.config.get("enabled"):
            return
        notify = self.config.get("completion_notifications_enabled", False)
        activities = []
        if not self._respect_config or self.config.get("live_activity_updates_enabled"):
            try:
                activities = [row for row in self.store.list_active_activities()
                              if matches_push_app(row, self.config)]
            except Exception as err:
                ExceptionUtils.exception_traceback(err)
        if notify or any(a.get("binding") for a in activities):
            if self.activity_feed is None:
                from app.mobile_activity import MobileActivityFeed
                self.activity_feed = MobileActivityFeed()
        if activities:
            try:
                self._refresh(activities)
            except Exception as err:
                ExceptionUtils.exception_traceback(err)
        if notify:
            # Inbox milestones can arrive after the torrent has left the queue,
            # even if the downloader or the ActivityKit connection is offline.
            self.event_notifier.dispatch(self.activity_feed)

    def _refresh(self, activities):
        ids = {str(row["download_id"]) for row in activities}
        tracked = {}
        try:
            tasks = self.downloader.get_downloading_progress() or []
            tracked = {str(t["id"]): dict(t) for t in tasks if t and str(t.get("id")) in ids}
            self._merge_saved_media_identities(list(tracked.values()))
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            if not tracked:
                # An unavailable downloader is not evidence of removal.
                activities = [a for a in activities if a.get("binding")]
        for activity in activities:
            try:
                task = tracked.get(str(activity["download_id"]))
                if activity.get("binding"):
                    self._update_bound(activity, task)
                elif task:
                    complete = DownloadState.from_mobile(task).complete
                    self._send(activity, task, "finished" if complete else None)
                else:
                    self._send(activity, {"state": "Removed", "progress": activity.get("progress")}, "removed")
            except Exception as err:
                ExceptionUtils.exception_traceback(err)

    def _update_bound(self, activity, task):
        binding = activity["binding"]
        entry = self.activity_feed.tracked(binding)
        # Transmission may reuse a numeric ID. Never take presentation data
        # from a different release or a different downloader.
        if not task or str(task.get("_digest") or task.get("id")).lower() != binding["digest"]:
            task = {}
        state = entry["state"]
        if state == "Removed":
            self._send(activity, {"state": state, "progress": activity.get("progress")}, "removed")
            return
        if state in ("Ready", "Saved", "Importing", "Handled", "Review"):
            entry["progress"] = 100
        elif state in ("Failed", "Paused", "Queued"):
            entry["progress"] = entry.get("progress") or activity.get("progress")
        elif task:
            entry["progress"] = task.get("progress")
            if not DownloadState.from_mobile(task).complete:
                entry["state"] = task.get("state") or state
                entry["speed"] = task.get("speed")
        elif entry.get("progress") is None:
            return
        elif entry.get("rate"):
            entry["speed"] = f'↓{entry["rate"] / 1048576:.1f}MB/s'
        reason = {"Ready": "ready", "Saved": "finished", "Review": "review",
                  "Failed": "failed", "Handled": "handled"}.get(state)
        merged = {**task, **{k: v for k, v in entry.items() if v is not None and v != ""}}
        if state != "Downloading":
            merged["speed"] = ""
        self._send(activity, merged, reason)

    def _send(self, activity, task, reason):
        poster = task.get("image") or ""
        if activity.get("binding"):
            from app.activity import _image
            poster = _image(poster)
        payload = build_live_activity_payload(
            event="end" if reason else "update",
            title=live_activity_display_title(task),
            speed=task.get("speed") or "",
            state=task.get("state") or "",
            progress=100 if reason == "finished" else task.get("progress") or 0,
            media_info_text=build_live_activity_media_info_text(task),
            poster_url=poster
        )
        if not reason and not self._payload_changed(activity, payload):
            return
        result = self.sender.send_live_activity(activity.get("push_token"), payload)
        if result.permanent_token_error:
            self.store.mark_activity_ended(activity["device_id"], activity["activity_id"], "expired")
        elif result.ok and reason:
            self.store.mark_activity_ended(activity["device_id"], activity["activity_id"], reason)
        elif result.ok:
            self.store.update_activity_push_state(activity["device_id"], activity["activity_id"], payload, now_text())

    def _merge_saved_media_identities(self, tasks):
        if not tasks:
            return
        identity_index = self._download_identity_index(tasks)
        for task in tasks:
            identity = find_download_identity_for_torrent(task, identity_index)
            if identity:
                merge_download_identity(task, identity)
            if not tmdb_key(task.get("type"), task.get("tmdbid")) and self._needs_media_recognition(task):
                self._merge_recognized_media_info(task)

    def _download_identity_index(self, tasks):
        dbhelper = self._identity_dbhelper()
        if not dbhelper:
            return build_download_identity_index([])
        download_ids = [download_lookup_id(task) for task in tasks if task and task.get("id")]
        torrent_names = [task.get("name") for task in tasks if task and task.get("name")]
        try:
            records = dbhelper.get_download_media_identities(download_ids=download_ids, torrent_names=torrent_names)
            return build_download_identity_index(records)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return build_download_identity_index([])

    @staticmethod
    def _needs_media_recognition(task):
        if not task:
            return False
        has_technical_info = any(
            str(task.get(key) or "").strip()
            for key in (
                "respix", "pix", "restype", "effect", "reseffect",
                "video_codec", "video_encode", "audio_codec", "audio_encode"
            )
        )
        return not (
            str(task.get("title") or "").strip()
            and str(task.get("image") or "").strip()
            and has_technical_info
        )

    def _merge_recognized_media_info(self, task):
        name = str(task.get("name") or "").strip()
        media_handler = self._media_handler()
        if not name or not media_handler:
            return
        try:
            media_info = media_handler.get_media_info(title=name)
        except Exception as err:
            ExceptionUtils.exception_traceback(err)
            return
        if not media_info:
            return

        self._set_task_value(task, "title", self._recognized_title(media_info))
        self._set_task_value(task, "image", self._call_media_info(media_info, "get_poster_image"))
        self._set_task_value(task, "tmdbid", getattr(media_info, "tmdb_id", ""))
        media_type = normalize_media_type(getattr(media_info, "type", ""))
        self._set_task_value(task, "type", media_type)
        self._set_task_value(task, "media_type", media_type)
        self._set_task_value(task, "year", getattr(media_info, "year", ""))
        self._set_task_value(task, "respix", getattr(media_info, "resource_pix", ""))
        self._set_task_value(task, "restype", getattr(media_info, "resource_type", ""))
        self._set_task_value(task, "effect", getattr(media_info, "resource_effect", ""))
        self._set_task_value(task, "video_codec", getattr(media_info, "video_encode", ""))
        self._set_task_value(task, "audio_codec", getattr(media_info, "audio_encode", ""))

    @staticmethod
    def _recognized_title(media_info):
        season_episode = MobileDownloadMonitor._call_media_info(media_info, "get_season_episode_string")
        if getattr(media_info, "tmdb_info", None):
            return "%s %s" % (
                MobileDownloadMonitor._call_media_info(media_info, "get_title_string"),
                season_episode
            )
        year = str(getattr(media_info, "year", "") or "").strip()
        name = MobileDownloadMonitor._call_media_info(media_info, "get_name")
        if year:
            return "%s (%s) %s" % (name, year, season_episode)
        return "%s %s" % (name, season_episode)

    @staticmethod
    def _call_media_info(media_info, method_name):
        method = getattr(media_info, method_name, None)
        if not method:
            return ""
        try:
            return method()
        except Exception:
            return ""

    @staticmethod
    def _set_task_value(task, key, value):
        if str(task.get(key) or "").strip():
            return
        text = str(value or "").strip()
        if text and text not in ("None", "null"):
            task[key] = text

    def _identity_dbhelper(self):
        if self.dbhelper is not None:
            return self.dbhelper
        if not self._load_default_dbhelper:
            return None
        self.dbhelper = self._default_dbhelper()
        return self.dbhelper

    def _media_handler(self):
        if self.media_handler is not None:
            return self.media_handler
        if not self._load_default_media_handler:
            return None
        self.media_handler = self._default_media_handler()
        return self.media_handler

    @staticmethod
    def _payload_changed(activity, payload):
        try:
            prior = json.loads(activity.get("last_payload") or "{}")["aps"]
            current = payload["aps"]
            # Refresh the stale date, but don't spend the update budget on timestamps.
            if time.time() - prior["timestamp"] >= 300:
                return True
            def visible(aps):
                return {k: v for k, v in aps["content-state"].items() if k != "updatedAt"}
            return visible(prior) != visible(current)
        except (KeyError, TypeError, ValueError, AttributeError):
            return True

    @staticmethod
    def _default_store():
        from app.mobile_push_store import MobilePushStore
        return MobilePushStore()

    @staticmethod
    def _default_downloader():
        from app.downloader import Downloader
        return Downloader()

    @staticmethod
    def _default_dbhelper():
        from app.helper import DbHelper
        return DbHelper()

    @staticmethod
    def _default_media_handler():
        from app.media import Media
        return Media()

    @staticmethod
    def _default_config():
        from app.conf import SystemConfig
        return SystemConfig().get_system_config("MobilePush") or {}

    @staticmethod
    def _default_sender(config):
        from app.mobile_apns import APNsClient
        return APNsClient(config)

    @staticmethod
    def _default_event_notifier(store, config):
        from app.mobile_event_notifier import MobileEventNotifier
        return MobileEventNotifier(store=store, config=config)


def run_mobile_download_monitor():
    MobileDownloadMonitor().run_once()
