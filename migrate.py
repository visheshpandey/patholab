"""Upgrade an existing PathoLab database to Phase 2 without erasing data.

    python migrate.py        # safe to run any number of times
"""
from db import get_conn
from init_db import SQL_DIR, run_file


def main():
    conn = get_conn()
    conn.autocommit = True
    cur = conn.cursor()
    # trg_audit_payment_del is the last object the script creates
    cur.execute("""SELECT COUNT(*) FROM information_schema.TRIGGERS
                   WHERE TRIGGER_SCHEMA = DATABASE() AND TRIGGER_NAME = 'trg_audit_payment_del'""")
    if cur.fetchone()[0]:
        print("Database is up to date.")
    else:
        print("Upgrading database to Phase 2 (your data is kept) ...")
        run_file(cur, SQL_DIR / "05_phase2.sql")
    # 1061 = an index with this name already exists
    run_file(cur, SQL_DIR / "06_indexes.sql", ignore=(1061,))
    conn.close()


if __name__ == "__main__":
    main()
