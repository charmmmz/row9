# -*- coding: utf-8 -*-

from app.mobile_push import build_push_availability, matches_push_app
from app.utils import ExceptionUtils


class MobileEventNotifier:
    """
    Sends reusable mobile alert notifications for completed server-side events.
    """
    def __init__(self, store=None, sender=None, config=None):
        self.config = config if config is not None else ({} if sender else self._default_config())
        self.store = store or self._default_store()
        self.sender = sender or self._default_sender(self.config)
        self._sender_injected = sender is not None

    def dispatch(self, feed):
        if not self.config.get("enabled") or not self.config.get("completion_notifications_enabled"):
            return
        if not self._sender_injected and not build_push_availability(self.config)["push_available"]:
            return
        for device in self.store.list_enabled_devices():
            binding = device.get("binding") or {}
            if not binding.get("account") or not matches_push_app(device, self.config):
                continue
            try:
                notices, revision = feed.pending(device)
                for category, fields in notices:
                    if not self._deliver(device, category, fields):
                        break
                else:
                    self.store.advance_device(device, revision)
            except Exception as err:
                ExceptionUtils.exception_traceback(err)

    def _deliver(self, device, category, fields):
        # One receipt per installation, so a transient error does not replay the
        # same notification on every other phone on the account.
        key = f'{device["device_id"]}:{fields["revision"]}'
        kind = "activity"
        payload = self._build_payload(fields["title"], fields["body"], "activity")
        scope = device["binding"].get("scope")
        if scope:
            payload["row9"] = dict(fields, scope=scope)
            payload["aps"].update(category=category, **{"thread-id": f'row9-{fields["task"]}'})
            if fields.get("art"):
                payload["aps"]["mutable-content"] = 1
        if not self.store.mark_notification_event_sent(kind, key, fields["title"]):
            return True
        try:
            result = self.sender.send_alert(device["device_token"], payload)
        except Exception:
            self.store.retry_notification(kind, key)
            raise
        if result.permanent_token_error:
            self.store.disable_device(device["device_id"])
        elif not result.ok:
            self.store.retry_notification(kind, key)
        return result.ok

    def notify(self, event_type, event_key, title, body="", target=""):
        event_type = str(event_type or "").strip()
        event_key = str(event_key or "").strip()
        if not event_type or not event_key:
            return {"sent": 0, "failed": 0, "skipped": "missing_event"}
        if not self.config.get("enabled"):
            return {"sent": 0, "failed": 0, "skipped": "disabled"}
        if not self._sender_injected and not build_push_availability(self.config).get("push_available"):
            return {"sent": 0, "failed": 0, "skipped": "unavailable"}
        if self.store.notification_event_exists(event_type, event_key):
            return {"sent": 0, "failed": 0, "skipped": "duplicate"}

        devices = [device for device in self.store.list_enabled_devices() if matches_push_app(device, self.config)]
        if not devices:
            return {"sent": 0, "failed": 0, "skipped": "no_devices"}
        if not self.store.mark_notification_event_sent(
            event_type=event_type,
            event_key=event_key,
            title=title,
            note=body or ""
        ):
            return {"sent": 0, "failed": 0, "skipped": "duplicate"}

        payload = self._build_payload(
            title=title,
            body=body,
            target=target or event_type
        )
        sent = 0
        failed = 0
        for device in devices:
            token = device.get("device_token") or device.get("DEVICE_TOKEN")
            if not token:
                continue
            result = self.sender.send_alert(token, payload)
            if result.ok:
                sent += 1
                continue
            failed += 1
            if result.permanent_token_error:
                device_id = device.get("device_id") or device.get("DEVICE_ID")
                if device_id:
                    self.store.disable_device(device_id)

        return {
            "sent": sent,
            "failed": failed,
            "skipped": "" if sent else ("send_failed" if failed else "no_devices")
        }

    @staticmethod
    def _build_payload(title, body, target):
        return {
            "aps": {
                "alert": {
                    "title": title or "Row 9",
                    "body": body or title or "Row 9 通知"
                },
                "sound": "default"
            },
            "target": target or ""
        }

    @staticmethod
    def _default_config():
        from app.conf import SystemConfig
        return SystemConfig().get_system_config("MobilePush") or {}

    @staticmethod
    def _default_store():
        from app.mobile_push_store import MobilePushStore
        return MobilePushStore()

    @staticmethod
    def _default_sender(config):
        from app.mobile_apns import APNsClient
        return APNsClient(config)
