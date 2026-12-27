import hashlib

from flask_login import UserMixin
from sqlalchemy import select
from werkzeug.security import check_password_hash

from app.db.models import CONFIGUSERS
from app.helper import DbHelper
from config import Config


class User(UserMixin):
    """
    用户
    """
    dbhelper = None
    admin_users = []

    def __init__(self, user=None):
        self.dbhelper = DbHelper()
        if user:
            self.id = user.get('id')
            self.username = user.get('name')
            self.password_hash = user.get('password')
            self.pris = user.get('pris')
            self.account_key = user.get('account_key')
            if self.id == 0:
                self.account_key = "admin-" + hashlib.sha256(self.username.encode()).hexdigest()
        self.admin_users = [{
            "id": 0,
            "name": Config().get_config('app').get('login_user'),
            "password": Config().get_config('app').get('login_password')[6:],
            "pris": "我的媒体库,资源搜索,探索,站点管理,订阅管理,下载管理,媒体整理,服务,系统设置"
        }]

    def verify_password(self, password):
        """
        验证密码
        """
        if self.password_hash is None:
            return False
        return check_password_hash(self.password_hash, password)

    def get_id(self):
        """
        获取用户ID
        """
        return self.id

    def get(self, user_id):
        """
        根据用户ID获取用户实体，为 login_user 方法提供支持
        """
        if user_id is None:
            return None
        for user in self.admin_users:
            if user.get('id') == user_id:
                return User(user)
        for user in self.dbhelper.get_users():
            if not user:
                continue
            if user.ID == user_id:
                return self.from_record(user)
        return None

    def get_user(self, user_name, *, conn=None):
        """
        根据用户名获取用户对像
        """
        for user in self.admin_users:
            if user.get("name") == user_name:
                return User(user)
        if conn is not None:
            # Read the account in the login transaction, bypassing cached ORM rows.
            row = conn.execute(select(CONFIGUSERS.__table__).where(CONFIGUSERS.NAME == user_name)).first()
            return self.from_record(row) if row else None
        for user in self.dbhelper.get_users():
            if user.NAME == user_name:
                return self.from_record(user)
        return None

    @classmethod
    def from_record(cls, row):
        return cls({"id": row.ID, "name": row.NAME, "password": row.PASSWORD,
                    "pris": row.PRIS, "account_key": row.ACCOUNT_KEY})
