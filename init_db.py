"""Build the PathoLab database from scratch.

Runs sql/01..06 in order (understands the DELIMITER command used for
triggers and routines, just like the mysql client / Workbench).

    python init_db.py            # ERASES the database, then rebuilds it with demo data
    python init_db.py --no-seed  # empty database (no demo data)
"""
import re
import sys
from pathlib import Path

import mysql.connector

from db import get_conn

SQL_DIR = Path(__file__).parent / "sql"
FILES = ["01_schema.sql", "02_triggers.sql", "03_views_routines.sql", "04_seed.sql", "05_phase2.sql", "06_indexes.sql"]


def split_statements(text):
    """Split a .sql script into statements, honouring DELIMITER lines."""
    delimiter = ";"
    statements, buf = [], []
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.upper().startswith("DELIMITER "):
            delimiter = stripped.split(None, 1)[1]
            continue
        if not buf and (not stripped or stripped.startswith("--")):
            continue
        # a comment after the delimiter must not hide the end of the statement
        code = re.sub(r"\s+--\s[^'\"]*$", "", line).rstrip()
        buf.append(line)
        if code.endswith(delimiter):
            buf[-1] = code
            stmt = "\n".join(buf).rstrip()
            stmt = stmt[: -len(delimiter)].strip()
            if stmt:
                statements.append(stmt)
            buf = []
    if "".join(buf).strip():
        statements.append("\n".join(buf).strip())
    return statements


def run_file(cur, path, ignore=()):
    """Run a script. Errors whose number is in `ignore` are skipped."""
    stmts = split_statements(path.read_text(encoding="utf-8"))
    for stmt in stmts:
        try:
            cur.execute(stmt)
            if cur.with_rows:
                cur.fetchall()
        except mysql.connector.Error as e:
            if e.errno not in ignore:
                raise
    print(f"  ok  {path.name}  ({len(stmts)} statements)")


def main():
    files = [f for f in FILES if not ("--no-seed" in sys.argv and f == "04_seed.sql")]
    conn = get_conn(with_db=False)
    conn.autocommit = True
    cur = conn.cursor()
    print("Building database 'patholab' ...")
    for name in files:
        run_file(cur, SQL_DIR / name)
    conn.close()
    print("Done. Start the app with:  python app.py")


if __name__ == "__main__":
    main()
