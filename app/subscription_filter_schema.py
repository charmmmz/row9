# -*- coding: utf-8 -*-

import sqlite3


def ensure_subscription_filter_schema(db_location):
    """
    Add subscription quality-filter columns to existing SQLite databases.
    """
    if not db_location:
        return

    conn = sqlite3.connect(db_location)
    try:
        _ensure_columns(conn, "RSS_MOVIES", {
            "WISH_RULE": 'ALTER TABLE "RSS_MOVIES" ADD COLUMN "WISH_RULE" TEXT',
            "SELECTION": 'ALTER TABLE "RSS_MOVIES" ADD COLUMN "SELECTION" TEXT',
            "FILTER_INCLUDE": 'ALTER TABLE "RSS_MOVIES" ADD COLUMN "FILTER_INCLUDE" TEXT',
            "FILTER_EXCLUDE": 'ALTER TABLE "RSS_MOVIES" ADD COLUMN "FILTER_EXCLUDE" TEXT',
            "FILTER_AUDIO": 'ALTER TABLE "RSS_MOVIES" ADD COLUMN "FILTER_AUDIO" TEXT',
        })
        _ensure_columns(conn, "RSS_TVS", {
            "WISH_RULE": 'ALTER TABLE "RSS_TVS" ADD COLUMN "WISH_RULE" TEXT',
            "SELECTION": 'ALTER TABLE "RSS_TVS" ADD COLUMN "SELECTION" TEXT',
            "FILTER_INCLUDE": 'ALTER TABLE "RSS_TVS" ADD COLUMN "FILTER_INCLUDE" TEXT',
            "FILTER_EXCLUDE": 'ALTER TABLE "RSS_TVS" ADD COLUMN "FILTER_EXCLUDE" TEXT',
            "FILTER_AUDIO": 'ALTER TABLE "RSS_TVS" ADD COLUMN "FILTER_AUDIO" TEXT',
        })
        conn.commit()
    finally:
        conn.close()


def _ensure_columns(conn, table_name, column_sql):
    columns = {
        row[1]
        for row in conn.execute("PRAGMA table_info('%s')" % table_name)
    }
    if not columns:
        return
    for column, sql in column_sql.items():
        if column not in columns:
            conn.execute(sql)

