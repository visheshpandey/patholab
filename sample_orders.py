"""Add made-up orders until there are 300, to try paging and search with more data.

    python sample_orders.py          # top up to 300 orders
    python sample_orders.py 500      # or another total

Orders, results and payments are inserted the normal way, so the triggers
work out bills, flags and status. Existing rows are not changed.
"""
import random
import sys
from datetime import datetime, timedelta
from decimal import Decimal

from db import get_conn


def main(target=300):
    conn = get_conn()
    cur = conn.cursor(dictionary=True)

    def rows(sql):
        cur.execute(sql)
        return cur.fetchall()

    have = rows("SELECT COUNT(*) AS n FROM lab_order")[0]["n"]
    need = max(0, target - have)
    patients = [r["patient_id"] for r in rows("SELECT patient_id FROM patient")]
    doctors = [r["doctor_id"] for r in rows("SELECT doctor_id FROM doctor")] + [None]
    tests = rows("SELECT test_id, normal_min, normal_max FROM test")
    cur.execute("SET @app_user = 'sample data'")   # name shown in the audit log

    now = datetime.now().replace(microsecond=0)
    # spread over the last 90 days (none today), oldest first
    dates = sorted(now - timedelta(days=random.randint(1, 90), minutes=random.randint(0, 600))
                   for _ in range(need))
    for when in dates:
        cur.execute("INSERT INTO lab_order (patient_id, doctor_id, order_date) VALUES (%s, %s, %s)",
                    (random.choice(patients), random.choice(doctors), when))
        order_id = cur.lastrowid
        chosen = random.sample(tests, random.randint(1, 4))
        cur.executemany("INSERT INTO order_test (order_id, test_id) VALUES (%s, %s)",
                        [(order_id, t["test_id"]) for t in chosen])

        # older orders have results; a few recent ones are still pending
        if (now - when).days > 5 or random.random() < 0.4:
            for t in chosen:
                low, high = float(t["normal_min"]), float(t["normal_max"])
                spread = 0.25 * (high - low) if random.random() < 0.2 else 0
                value = max(0.1, random.uniform(low - spread, high + spread))
                cur.execute("UPDATE order_test SET result_value=%s WHERE order_id=%s AND test_id=%s",
                            (round(value, 2), order_id, t["test_id"]))

        total = rows(f"SELECT total_amount AS t FROM lab_order WHERE order_id = {int(order_id)}")[0]["t"]
        if random.random() < 0.15:
            discount = min(total, Decimal("50"))
            cur.execute("UPDATE lab_order SET discount=%s WHERE order_id=%s", (discount, order_id))
            total -= discount

        chance = random.random()
        amount = total if chance < 0.75 else (total / 2).quantize(Decimal("1")) if chance < 0.87 else 0
        if amount > 0:
            cur.execute("INSERT INTO payment (order_id, amount, mode, paid_at) VALUES (%s, %s, %s, %s)",
                        (order_id, amount, random.choice(["CASH", "UPI", "CARD"]), when + timedelta(minutes=20)))

    conn.commit()
    print(f"Added {need} sample orders. Total now: {have + need}.")
    conn.close()


if __name__ == "__main__":
    main(int(sys.argv[1]) if len(sys.argv) > 1 else 300)
