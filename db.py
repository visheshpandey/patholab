"""Database helpers - raw SQL via mysql-connector-python (no ORM)."""
import os
import re
from contextlib import contextmanager

import mysql.connector
from dotenv import load_dotenv
from flask import has_request_context, request, session

import sqllog

load_dotenv()

# SHOW_SQL=1 in .env shows the SQL and database notes in the app (for demo / viva)
SHOW_SQL = os.getenv("SHOW_SQL", "0") == "1"

DB_CONFIG = {
    "host": os.getenv("DB_HOST", "localhost"),
    "port": int(os.getenv("DB_PORT", "3306")),
    "user": os.getenv("DB_USER", "root"),
    "password": os.getenv("DB_PASSWORD", ""),
    "database": os.getenv("DB_NAME", "patholab"),
}


def get_conn(with_db=True):
    cfg = dict(DB_CONFIG)
    if not with_db:
        cfg.pop("database")
    conn = mysql.connector.connect(**cfg)
    # tell the audit triggers which login is making the change
    if has_request_context() and session.get("username"):
        cur = conn.cursor()
        cur.execute("SET @app_user = %s", (session["username"],))
        cur.close()
    # show the app's statements on the Live SQL page (not that page's own)
    if has_request_context() and not (request.endpoint or "").startswith("sql_live"):
        return sqllog.LoggedConnection(conn, session.get("username", ""))
    return conn


def query(sql, params=None, one=False):
    """Run a SELECT (or CALL) and return list of dicts (or one dict)."""
    conn = get_conn()
    try:
        cur = conn.cursor(dictionary=True)
        cur.execute(sql, params or ())
        rows = cur.fetchall()
        # drain extra result sets produced by CALL
        while cur.nextset():
            pass
        return (rows[0] if rows else None) if one else rows
    finally:
        conn.close()


def call_proc(name, args):
    """Call a stored procedure and return its first result set as dicts."""
    conn = get_conn()
    try:
        cur = conn.cursor(dictionary=True)
        cur.callproc(name, args)
        for result in cur.stored_results():
            cols = result.column_names
            # newer connector versions already return dicts here
            return [r if isinstance(r, dict) else dict(zip(cols, r)) for r in result.fetchall()]
        return []
    finally:
        conn.close()


def execute(sql, params=None):
    """Run one INSERT/UPDATE/DELETE and commit. Returns lastrowid."""
    conn = get_conn()
    try:
        cur = conn.cursor()
        cur.execute(sql, params or ())
        conn.commit()
        return cur.lastrowid
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


@contextmanager
def transaction():
    """Several statements in one transaction: commit on success, rollback on error."""
    conn = get_conn()
    cur = conn.cursor(dictionary=True)
    try:
        yield cur
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def db_error_message(err):
    """Turn a MySQL error into a short, readable message for the UI."""
    text = _technical_error(err)
    if SHOW_SQL:
        return text
    if getattr(err, "errno", None) == 3819:
        return "Please check the values entered. One of them is not allowed."
    # drop the database wording, e.g. "(UNIQUE constraint)"
    text = re.sub(r" \((?:UNIQUE|FOREIGN KEY)[^)]*\)", "", text)
    return text.removeprefix("Blocked by trigger: ")


def _technical_error(err):
    msg = getattr(err, "msg", str(err))
    errno = getattr(err, "errno", None)
    if errno == 1062:  # duplicate key
        if "uq_patient_phone" in msg or "uq_doctor_phone" in msg:
            return "Duplicate phone number - this phone is already registered (UNIQUE constraint)."
        if "uq_test_code" in msg:
            return "Duplicate test code (UNIQUE constraint)."
        if "uq_test_range" in msg:
            return "A range for this test, gender and starting age already exists (UNIQUE constraint)."
        if "uq_order_test" in msg:
            return "The same test was selected twice for one order (UNIQUE constraint)."
        return f"Duplicate value: {msg}"
    if errno == 1451:  # FK restrict on delete
        return "Cannot delete: this record is used by existing orders (FOREIGN KEY RESTRICT)."
    if errno == 3819:  # CHECK constraint
        return f"Rule violated (CHECK constraint): {msg}"
    if errno == 1644:  # SIGNAL from trigger
        return f"Blocked by trigger: {msg}"
    return msg
