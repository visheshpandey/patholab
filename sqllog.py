"""Keeps the latest SQL statements the app ran, for the Live SQL page (in memory only)."""
import itertools
import re
from collections import deque
from datetime import datetime
from threading import Lock

_entries = deque(maxlen=300)
_ids = itertools.count(1)
_lock = Lock()


def _literal(value):
    if value is None:
        return "NULL"
    if isinstance(value, (int, float)):
        return str(value)
    return "'" + str(value).replace("'", "''") + "'"


def record(sql, params=None, who="", error=None, rows=1):
    text = " ".join(str(sql).split())
    if params:
        # never show login data or password hashes
        values = ["'***'" if "app_user" in text else _literal(p) for p in params]
        parts = text.split("%s")
        text = parts[0] + "".join((values[i] if i < len(values) else "%s") + p for i, p in enumerate(parts[1:]))
    first = text.split(" ", 1)[0].upper() if text else ""
    kind = "read" if first in ("SELECT", "CALL") else "write"
    match = re.match(r"(INSERT)(?: IGNORE)? INTO (\w+)|(UPDATE) (\w+)|(DELETE) FROM (\w+)", text, re.I)
    event = table = None
    if match:
        event, table = [g for g in match.groups() if g]
    with _lock:
        _entries.append({
            "id": next(_ids), "time": datetime.now().strftime("%H:%M:%S"), "who": who, "kind": kind,
            "sql": text, "rows": rows, "error": error,
            "event": event.upper() if event else None, "table": table,
        })


def since(last_id):
    with _lock:
        return [dict(e) for e in _entries if e["id"] > last_id]


class LoggedCursor:
    def __init__(self, cursor, who):
        self._cursor, self._who = cursor, who

    def __getattr__(self, name):
        return getattr(self._cursor, name)

    def _run(self, method, shown, params, args, rows=1):
        try:
            result = method(*args)
        except Exception as e:
            record(shown, params, self._who, getattr(e, "msg", str(e)), rows)
            raise
        record(shown, params, self._who, rows=rows)
        return result

    def execute(self, sql, params=()):
        return self._run(self._cursor.execute, sql, params, (sql, params))

    def executemany(self, sql, seq):
        seq = list(seq)
        # shows the first row's values and how many rows were sent
        return self._run(self._cursor.executemany, sql, seq[0] if seq else None, (sql, seq), len(seq))

    def callproc(self, name, args=()):
        shown = f"CALL {name}({', '.join(['%s'] * len(args))})"
        return self._run(self._cursor.callproc, shown, args, (name, args))


class LoggedConnection:
    def __init__(self, conn, who):
        self._conn, self._who = conn, who

    def __getattr__(self, name):
        return getattr(self._conn, name)

    def cursor(self, *args, **kwargs):
        return LoggedCursor(self._conn.cursor(*args, **kwargs), self._who)

    def commit(self):
        self._conn.commit()
        record("COMMIT", who=self._who)

    def rollback(self):
        self._conn.rollback()
        record("ROLLBACK", who=self._who)
