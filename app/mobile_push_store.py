# -*- coding: utf-8 -*-

import json

from app.mobile_push import normalize_apns_token, now_text

# A token disabled by APNs (0) can be refreshed automatically. An explicit
# device opt-out must survive both token rotation and background registration.
PUSH_PAUSED = -1


def _note(raw):
    try:
        value = json.loads(raw or "{}")
        return value if isinstance(value, dict) else {}
    except ValueError:
        return {}


class MobilePushStore:
    def __init__(self, db=None):
        if db is None:
            from app.db import MainDb
            db = MainDb()
        self._db = db

    def device_push_allowed(self, device_id, user_name):
        from app.db.models import MOBILEDEVICE

        device = self._db.query(MOBILEDEVICE).filter(MOBILEDEVICE.DEVICE_ID == device_id).first()
        if device and device.USER_NAME != user_name:
            return None
        return device is None or device.ENABLED != PUSH_PAUSED

    def set_device_push_allowed(self, device_id, user_name, allowed):
        from app.db.models import MOBILEDEVICE

        device = self._db.query(MOBILEDEVICE).filter(MOBILEDEVICE.DEVICE_ID == device_id).first()
        if device and device.USER_NAME != user_name:
            return False
        if not device:
            # Live activities may exist even before a normal alert token does.
            device = MOBILEDEVICE(DEVICE_ID=device_id, USER_NAME=user_name)
            self._db.insert(device)
        if not allowed:
            device.ENABLED = PUSH_PAUSED
            device.NOTE = None
        elif device.ENABLED != 1:
            # Wait for a fresh registration rather than reviving an invalid token.
            device.ENABLED = 0
        device.UPDATE_TIME = now_text()
        self._db.commit()
        return True

    def register_device(self, device_id, user_name, device_token, bundle_id, environment, app_version,
                        *, account=None, scope=None):
        from app.db.models import MOBILEDEVICE, MOBILELIVEACTIVITY, ActivityEvent
        from sqlalchemy import func

        token = normalize_apns_token(device_token)
        update_time = now_text()
        record = self._db.query(MOBILEDEVICE).filter(MOBILEDEVICE.DEVICE_ID == device_id).first()
        # Only deliver events created after the installation was bound to this account.
        # Token rotation must not lose events that arrived while the app was asleep.
        binding = _note(record.NOTE if record else None)
        previous_account = binding.get("account")
        if account and (binding.get("account") != account or not record or record.ENABLED != 1):
            binding = {"account": account, "after": self._db.query(func.max(ActivityEvent.id)).scalar() or 0}
        note = json.dumps(dict(binding, scope=scope)) if account else None
        if record:
            if record.USER_NAME != user_name and (not token or token != record.DEVICE_TOKEN):
                return False
            if record.ENABLED == PUSH_PAUSED:
                return False
            if record.USER_NAME != user_name or (previous_account and account and previous_account != account):
                self._db.query(MOBILELIVEACTIVITY).filter_by(DEVICE_ID=device_id, ENDED=0).update({
                    "ENDED": 1, "END_REASON": "account-changed", "UPDATE_TIME": update_time
                })
            record.USER_NAME = user_name
            record.NOTE = note
            record.DEVICE_TOKEN = token
            record.BUNDLE_ID = bundle_id
            record.ENVIRONMENT = environment
            record.APP_VERSION = app_version
            record.ENABLED = 1
            record.UPDATE_TIME = update_time
        else:
            self._db.insert(MOBILEDEVICE(
                DEVICE_ID=device_id,
                USER_NAME=user_name,
                NOTE=note,
                DEVICE_TOKEN=token,
                BUNDLE_ID=bundle_id,
                ENVIRONMENT=environment,
                APP_VERSION=app_version,
                ENABLED=1,
                UPDATE_TIME=update_time
            ))
        self._db.commit()
        return True

    def register_live_activity(self, device_id, activity_id, download_id, push_token,
                               environment, title, state, progress, speed, *, binding=None):
        from app.db.models import MOBILELIVEACTIVITY

        token = normalize_apns_token(push_token)
        note = json.dumps(binding) if binding else None
        update_time = now_text()
        record = self._db.query(MOBILELIVEACTIVITY).filter(
            MOBILELIVEACTIVITY.DEVICE_ID == device_id,
            MOBILELIVEACTIVITY.ACTIVITY_ID == activity_id
        ).first()
        if record:
            if record.ENDED or (record.NOTE and _note(record.NOTE) != binding):
                return False
            record.NOTE = note
            record.DOWNLOAD_ID = download_id
            record.PUSH_TOKEN = token
            record.ENVIRONMENT = environment
            record.TITLE = title
            record.STATE = state
            record.PROGRESS = progress
            record.SPEED = speed
            record.ENDED = 0
            record.END_REASON = ""
            record.UPDATE_TIME = update_time
        else:
            self._db.insert(MOBILELIVEACTIVITY(
                DEVICE_ID=device_id,
                ACTIVITY_ID=activity_id,
                NOTE=note,
                DOWNLOAD_ID=download_id,
                PUSH_TOKEN=token,
                ENVIRONMENT=environment,
                TITLE=title,
                STATE=state,
                PROGRESS=progress,
                SPEED=speed,
                LAST_PAYLOAD="",
                LAST_PUSH_TIME="",
                ENDED=0,
                END_REASON="",
                UPDATE_TIME=update_time
            ))
        self._db.commit()
        return True

    def list_active_activities(self):
        from app.db.models import MOBILEDEVICE, MOBILELIVEACTIVITY

        rows = self._db.query(MOBILELIVEACTIVITY, MOBILEDEVICE).outerjoin(
            MOBILEDEVICE, MOBILELIVEACTIVITY.DEVICE_ID == MOBILEDEVICE.DEVICE_ID
        ).filter(MOBILELIVEACTIVITY.ENDED != 1).all()
        activities = []
        for activity, device in rows:
            if device and device.ENABLED == PUSH_PAUSED:
                continue
            binding = _note(activity.NOTE)
            if device and binding:
                account = _note(device.NOTE).get("account")
                if binding.get("user") != device.USER_NAME or (account and binding.get("account") != account):
                    continue
            activities.append({
                "device_id": activity.DEVICE_ID,
                "activity_id": activity.ACTIVITY_ID,
                "download_id": activity.DOWNLOAD_ID,
                "binding": binding,
                "push_token": activity.PUSH_TOKEN,
                "device_token": device.DEVICE_TOKEN if device else "",
                "bundle_id": device.BUNDLE_ID if device else "",
                "environment": activity.ENVIRONMENT,
                "title": activity.TITLE,
                "state": activity.STATE,
                "progress": activity.PROGRESS,
                "speed": activity.SPEED,
                "last_payload": activity.LAST_PAYLOAD,
                "last_push_time": activity.LAST_PUSH_TIME,
                "ended": bool(activity.ENDED),
                "end_reason": activity.END_REASON,
                "update_time": activity.UPDATE_TIME
            })
        return activities

    def update_activity_push_state(self, device_id, activity_id, payload, pushed_at):
        from app.db.models import MOBILELIVEACTIVITY

        ret = self._db.query(MOBILELIVEACTIVITY).filter(
            MOBILELIVEACTIVITY.DEVICE_ID == device_id,
            MOBILELIVEACTIVITY.ACTIVITY_ID == activity_id
        ).update({
            "LAST_PAYLOAD": json.dumps(payload, ensure_ascii=False, sort_keys=True),
            "LAST_PUSH_TIME": pushed_at,
            "UPDATE_TIME": now_text()
        })
        self._db.commit()
        return ret

    def list_enabled_devices(self):
        from app.db.models import MOBILEDEVICE

        rows = self._db.query(MOBILEDEVICE).filter(
            MOBILEDEVICE.ENABLED == 1
        ).all()
        return [{
            "device_id": row.DEVICE_ID,
            "user_name": row.USER_NAME,
            "binding": _note(row.NOTE),
            "device_token": row.DEVICE_TOKEN,
            "bundle_id": row.BUNDLE_ID,
            "environment": row.ENVIRONMENT,
            "app_version": row.APP_VERSION,
            "enabled": bool(row.ENABLED),
            "update_time": row.UPDATE_TIME
        } for row in rows if row.DEVICE_TOKEN]

    def advance_device(self, device, revision):
        from app.db.models import MOBILEDEVICE
        previous = device["binding"]
        if revision <= previous["after"]:
            return
        updated = dict(previous, after=revision)
        self._db.query(MOBILEDEVICE).filter_by(
            DEVICE_ID=device["device_id"], NOTE=json.dumps(previous), ENABLED=1
        ).update({"NOTE": json.dumps(updated)})
        self._db.commit()

    def skip_muted_notifications(self):
        """A shared preference can be turned back on before sleeping phones re-register."""
        from app.db.models import ActivityEvent
        from sqlalchemy import func
        high = self._db.query(func.max(ActivityEvent.id)).scalar() or 0
        for device in self.list_enabled_devices():
            if "after" in device["binding"]:
                self.advance_device(device, high)

    def retry_notification(self, event_type, event_key):
        from app.db.models import MOBILENOTIFICATIONEVENT
        self._db.query(MOBILENOTIFICATIONEVENT).filter_by(EVENT_TYPE=event_type, EVENT_KEY=event_key).delete()
        self._db.commit()

    def notification_event_exists(self, event_type, event_key):
        from app.db.models import MOBILENOTIFICATIONEVENT

        return self._db.query(MOBILENOTIFICATIONEVENT).filter(
            MOBILENOTIFICATIONEVENT.EVENT_TYPE == event_type,
            MOBILENOTIFICATIONEVENT.EVENT_KEY == event_key
        ).first() is not None

    def mark_notification_event_sent(self, event_type, event_key, title, note=""):
        from app.db.models import MOBILENOTIFICATIONEVENT
        from sqlalchemy.exc import IntegrityError

        if self.notification_event_exists(event_type, event_key):
            return False
        try:
            self._db.insert(MOBILENOTIFICATIONEVENT(
                EVENT_TYPE=event_type,
                EVENT_KEY=event_key,
                TITLE=title,
                CREATE_TIME=now_text(),
                NOTE=note
            ))
            self._db.commit()
            return True
        except IntegrityError:
            self._db.rollback()
            return False

    def mark_activity_ended(self, device_id, activity_id, reason="finished"):
        from app.db.models import MOBILELIVEACTIVITY

        ret = self._db.query(MOBILELIVEACTIVITY).filter(
            MOBILELIVEACTIVITY.DEVICE_ID == device_id,
            MOBILELIVEACTIVITY.ACTIVITY_ID == activity_id
        ).update({
            "ENDED": 1,
            "END_REASON": reason,
            "UPDATE_TIME": now_text()
        })
        self._db.commit()
        return ret

    def disable_device(self, device_id):
        from app.db.models import MOBILEDEVICE

        ret = self._db.query(MOBILEDEVICE).filter(
            MOBILEDEVICE.DEVICE_ID == device_id, MOBILEDEVICE.ENABLED == 1
        ).update({
            "ENABLED": 0,
            "UPDATE_TIME": now_text()
        })
        self._db.commit()
        return ret
