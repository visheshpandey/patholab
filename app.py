"""PathoLab - Pathology Management System (Flask + MySQL, raw SQL)."""
import os
from datetime import date, timedelta
from decimal import Decimal, InvalidOperation

import mysql.connector
from flask import Flask, Response, flash, jsonify, redirect, render_template, request, session, url_for

from auth import init_auth
from db import SHOW_SQL, call_proc, db_error_message, execute, get_conn, query, transaction
from paging import PER_PAGE, page_info, paginate, rows_per_page
from pdf_report import build_report_pdf
import sqllog
from queries import ANALYTIC_QUERIES, DB_OBJECTS_SQL

app = Flask(__name__)
app.secret_key = os.getenv("SECRET_KEY", "patholab-dev-key")
init_auth(app)
app.jinja_env.globals["show_sql"] = SHOW_SQL


def note(text):
    """Extra database explanation for a message, only when SHOW_SQL=1."""
    return f" {text}" if SHOW_SQL else ""


@app.template_filter("inr")
def inr(value):
    try:
        return f"₹{Decimal(value or 0):,.2f}"
    except (InvalidOperation, TypeError):
        return value


def to_decimal(text, default=None):
    try:
        return Decimal(str(text).strip()) if str(text).strip() != "" else default
    except InvalidOperation:
        return default


# ------------------------------------------------------------------ dashboard
@app.route("/")
def dashboard():
    stats = query(
        """SELECT
             (SELECT COUNT(*) FROM patient)                                        AS patients,
             (SELECT COUNT(*) FROM lab_order WHERE DATE(order_date) = CURDATE())   AS orders_today,
             (SELECT COALESCE(SUM(amount),0) FROM payment
                WHERE DATE(paid_at) = CURDATE())                                   AS collected_today,
             (SELECT COUNT(*) FROM lab_order WHERE status = 'PENDING')             AS pending_reports,
             (SELECT COALESCE(SUM(due),0) FROM v_order_summary WHERE due > 0)      AS total_due,
             (SELECT COUNT(*) FROM order_test WHERE flag IN ('LOW','HIGH'))        AS abnormal""",
        one=True,
    )
    recent = query("SELECT * FROM v_order_summary ORDER BY order_date DESC LIMIT 8")
    week = call_proc("sp_daily_revenue", (date.today() - timedelta(days=6), date.today()))
    max_val = max([float(r["billed"]) for r in week] + [float(r["collected"]) for r in week] + [1])
    charts = dashboard_charts() if session.get("role") == "ADMIN" else None
    return render_template("dashboard.html", s=stats, recent=recent, week=week, max_val=max_val, charts=charts)


def dashboard_charts():
    days = [date.today() - timedelta(days=n) for n in range(29, -1, -1)]
    by_day = {r["day"]: r for r in call_proc("sp_daily_revenue", (days[0], days[-1]))}
    category = query(
        """SELECT t.category AS label, SUM(ot.price) AS value
           FROM order_test ot JOIN test t ON t.test_id = ot.test_id
           GROUP BY t.category ORDER BY value DESC""")
    referrals = query(
        """SELECT COALESCE(d.name, 'Self / walk-in') AS label, COUNT(*) AS value
           FROM lab_order o LEFT JOIN doctor d ON d.doctor_id = o.doctor_id
           GROUP BY d.doctor_id, d.name ORDER BY value DESC""")
    return {
        "days": [d.strftime("%d %b") for d in days],
        "billed": [float(by_day.get(d, {}).get("billed", 0)) for d in days],
        "collected": [float(by_day.get(d, {}).get("collected", 0)) for d in days],
        "category": {"labels": [r["label"] for r in category], "values": [float(r["value"]) for r in category]},
        "referrals": {"labels": [r["label"] for r in referrals], "values": [r["value"] for r in referrals]},
    }


# ------------------------------------------------------------------ patients
@app.route("/patients")
def patients():
    q = request.args.get("q", "").strip()
    if q:   # name, phone, address, or a short number for the patient ID
        number = q.lstrip("#")
        pid = int(number) if number.isdecimal() and len(number) < 6 else 0
        rows = query(
            """SELECT p.*, TIMESTAMPDIFF(YEAR, p.dob, CURDATE()) AS age,
                      (SELECT COUNT(*) FROM lab_order o WHERE o.patient_id = p.patient_id) AS orders
               FROM patient p
               WHERE p.name LIKE %s OR p.phone LIKE %s OR p.address LIKE %s OR p.patient_id = %s
               ORDER BY p.name""",
            (f"%{q}%", f"%{q}%", f"%{q}%", pid),
        )
    else:
        rows = query(
            """SELECT p.*, TIMESTAMPDIFF(YEAR, p.dob, CURDATE()) AS age,
                      (SELECT COUNT(*) FROM lab_order o WHERE o.patient_id = p.patient_id) AS orders
               FROM patient p ORDER BY p.patient_id DESC"""
        )
    return render_template("patients.html", rows=rows, q=q)


def _patient_form_values():
    f = request.form
    return (
        f["name"].strip(), f["gender"], f["dob"], f["phone"].strip(),
        f.get("email", "").strip() or None, f.get("address", "").strip() or None,
    )


@app.route("/patients/new", methods=["GET", "POST"])
def patient_new():
    if request.method == "POST":
        try:
            pid = execute(
                """INSERT INTO patient (name, gender, dob, phone, email, address)
                   VALUES (%s, %s, %s, %s, %s, %s)""",
                _patient_form_values(),
            )
            flash(f"Patient #{pid} registered.", "success")
            if request.form.get("next") == "order":
                return redirect(url_for("order_new", patient_id=pid))
            return redirect(url_for("patient_detail", pid=pid))
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
            return render_template("patient_form.html", p=request.form, mode="new")
    return render_template("patient_form.html", p={}, mode="new")


@app.route("/patients/<int:pid>/edit", methods=["GET", "POST"])
def patient_edit(pid):
    if request.method == "POST":
        try:
            execute(
                """UPDATE patient SET name=%s, gender=%s, dob=%s, phone=%s, email=%s, address=%s
                   WHERE patient_id=%s""",
                _patient_form_values() + (pid,),
            )
            flash("Patient updated.", "success")
            return redirect(url_for("patient_detail", pid=pid))
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
    p = query("SELECT * FROM patient WHERE patient_id=%s", (pid,), one=True)
    if not p:
        flash("Patient not found.", "warning")
        return redirect(url_for("patients"))
    return render_template("patient_form.html", p=p, mode="edit")


@app.route("/patients/<int:pid>")
def patient_detail(pid):
    p = query(
        "SELECT p.*, TIMESTAMPDIFF(YEAR, p.dob, CURDATE()) AS age FROM patient p WHERE patient_id=%s",
        (pid,), one=True,
    )
    if not p:
        flash("Patient not found.", "warning")
        return redirect(url_for("patients"))
    orders = query("SELECT * FROM v_order_summary WHERE patient_id=%s ORDER BY order_date DESC", (pid,))
    return render_template("patient_detail.html", p=p, orders=orders)


# ------------------------------------------------------------------ doctors
@app.route("/doctors", methods=["GET", "POST"])
def doctors():
    if request.method == "POST":
        f = request.form
        try:
            execute(
                "INSERT INTO doctor (name, specialization, phone, clinic) VALUES (%s, %s, %s, %s)",
                (f["name"].strip(), f["specialization"].strip(), f["phone"].strip(),
                 f.get("clinic", "").strip() or None),
            )
            flash("Doctor added.", "success")
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
        return redirect(url_for("doctors"))
    q = request.args.get("q", "").strip()
    where, params = "", ()
    if q:   # name, specialization, phone or clinic
        where = "WHERE d.name LIKE %s OR d.specialization LIKE %s OR d.phone LIKE %s OR d.clinic LIKE %s"
        params = (f"%{q}%",) * 4
    rows = query(
        f"""SELECT d.*, COUNT(o.order_id) AS orders
           FROM doctor d LEFT JOIN lab_order o ON o.doctor_id = d.doctor_id
           {where}
           GROUP BY d.doctor_id ORDER BY d.name""",
        params,
    )
    return render_template("doctors.html", rows=rows, q=q)


@app.route("/doctors/<int:did>/delete", methods=["POST"])
def doctor_delete(did):
    try:
        execute("DELETE FROM doctor WHERE doctor_id=%s", (did,))
        flash("Doctor deleted.", "success")
    except mysql.connector.Error as e:
        flash(db_error_message(e), "danger")
    return redirect(url_for("doctors"))


# ------------------------------------------------------------------ test catalog
SAMPLE_TYPES = ["Blood", "Urine", "Stool", "Swab", "Other"]


def _test_form_values():
    f = request.form
    return (
        f["code"].strip().upper(), f["name"].strip(), f["category"].strip(),
        f["price"], f["unit"].strip(), f["normal_min"], f["normal_max"], f["sample_type"],
    )


@app.route("/tests", methods=["GET", "POST"])
def tests():
    if request.method == "POST":
        try:
            execute(
                """INSERT INTO test (code, name, category, price, unit, normal_min, normal_max, sample_type)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s)""",
                _test_form_values(),
            )
            flash("Test added to catalog.", "success")
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
        return redirect(url_for("tests"))
    q = request.args.get("q", "").strip()
    where, params = "", ()
    if q:   # test name, code or category
        where = "WHERE t.name LIKE %s OR t.code LIKE %s OR t.category LIKE %s"
        params = (f"%{q}%",) * 3
    rows = query(
        f"""SELECT t.*, COUNT(ot.order_test_id) AS booked
           FROM test t LEFT JOIN order_test ot ON ot.test_id = t.test_id
           {where}
           GROUP BY t.test_id ORDER BY t.category, t.name""",
        params,
    )
    return render_template("tests.html", rows=rows, q=q, sample_types=SAMPLE_TYPES)


@app.route("/tests/<int:tid>/edit", methods=["GET", "POST"])
def test_edit(tid):
    if request.method == "POST":
        try:
            execute(
                """UPDATE test SET code=%s, name=%s, category=%s, price=%s, unit=%s,
                                   normal_min=%s, normal_max=%s, sample_type=%s
                   WHERE test_id=%s""",
                _test_form_values() + (tid,),
            )
            flash("Test updated. Existing bills keep their old price." + note("(price-lock trigger)"), "success")
            return redirect(url_for("tests"))
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
    t = query("SELECT * FROM test WHERE test_id=%s", (tid,), one=True)
    ranges = query("SELECT * FROM test_range WHERE test_id=%s ORDER BY age_min, gender", (tid,))
    return render_template("test_form.html", t=t, sample_types=SAMPLE_TYPES, ranges=ranges)


@app.route("/tests/<int:tid>/delete", methods=["POST"])
def test_delete(tid):
    try:
        execute("DELETE FROM test WHERE test_id=%s", (tid,))
        flash("Test deleted.", "success")
    except mysql.connector.Error as e:
        flash(db_error_message(e), "danger")
    return redirect(url_for("tests"))


# ------------------------------------------------------------------ orders
@app.route("/orders")
def orders():
    status = request.args.get("status", "")
    pay = request.args.get("pay", "")
    q = request.args.get("q", "").strip()
    sql = "SELECT * FROM v_order_summary WHERE 1=1"
    params = []
    number = q.lstrip("#")
    if number.isdecimal() and len(number) < 6:   # a short number is an order number
        sql += " AND order_id = %s"
        params.append(int(number))
    elif q:                                      # otherwise part of a name or phone
        sql += " AND (patient_name LIKE %s OR phone LIKE %s)"
        params += [f"%{q}%", f"%{q}%"]
    if status in ("PENDING", "COMPLETED"):
        sql += " AND status=%s"
        params.append(status)
    if pay in ("PAID", "PARTIAL", "UNPAID"):
        sql += " AND payment_state=%s"
        params.append(pay)
    sql += " ORDER BY order_date DESC, order_id DESC"
    rows, pg = paginate(sql, params)
    return render_template("orders.html", rows=rows, pg=pg, per=rows_per_page(), limits=PER_PAGE, status=status, pay=pay, q=q)


@app.route("/orders/new", methods=["GET", "POST"])
def order_new():
    if request.method == "POST":
        f = request.form
        patient_id = f.get("patient_id")
        doctor_id = f.get("doctor_id") or None
        test_ids = f.getlist("test_ids")
        discount = to_decimal(f.get("discount"), Decimal("0"))
        if not patient_id or not test_ids:
            flash("Select a patient and at least one test.", "warning")
            return redirect(url_for("order_new", patient_id=patient_id or ""))
        try:
            # One transaction: order + its tests + discount. Triggers compute the bill.
            with transaction() as cur:
                cur.execute("INSERT INTO lab_order (patient_id, doctor_id) VALUES (%s, %s)",
                            (patient_id, doctor_id))
                order_id = cur.lastrowid
                cur.executemany("INSERT INTO order_test (order_id, test_id) VALUES (%s, %s)",
                                [(order_id, tid) for tid in test_ids])
                if discount:
                    cur.execute("UPDATE lab_order SET discount=%s WHERE order_id=%s",
                                (discount, order_id))
                paid_now = to_decimal(f.get("paid_now"))
                if paid_now is not None:
                    cur.execute("INSERT INTO payment (order_id, amount, mode) VALUES (%s, %s, %s)",
                                (order_id, paid_now, f.get("mode", "CASH")))
            flash(f"Order #{order_id} created." + note("Bill was calculated by the database triggers."), "success")
            return redirect(url_for("order_detail", oid=order_id))
        except mysql.connector.Error as e:
            flash(db_error_message(e) + " Nothing was saved." + note("The whole order was rolled back."), "danger")
            return redirect(url_for("order_new", patient_id=patient_id))

    patients_ = query("SELECT patient_id, name, phone FROM patient ORDER BY name")
    doctors_ = query("SELECT doctor_id, name, specialization FROM doctor ORDER BY name")
    tests_ = query("SELECT * FROM test ORDER BY category, name")
    categories = {}
    for t in tests_:
        categories.setdefault(t["category"], []).append(t)
    return render_template(
        "order_new.html", patients=patients_, doctors=doctors_, categories=categories,
        selected_patient=request.args.get("patient_id", type=int),
    )


@app.route("/orders/<int:oid>")
def order_detail(oid):
    o = query("SELECT * FROM v_order_summary WHERE order_id=%s", (oid,), one=True)
    if not o:
        flash("Order not found.", "warning")
        return redirect(url_for("orders"))
    items = query(
        """SELECT ot.*, t.code, t.name, t.unit, t.price AS current_price,
                  COALESCE(ot.ref_min, fn_ref_min(t.test_id, o.patient_id, DATE(o.order_date))) AS normal_min,
                  COALESCE(ot.ref_max, fn_ref_max(t.test_id, o.patient_id, DATE(o.order_date))) AS normal_max
           FROM order_test ot JOIN test t ON t.test_id = ot.test_id
           JOIN lab_order o ON o.order_id = ot.order_id
           WHERE ot.order_id=%s ORDER BY t.category, t.name""",
        (oid,),
    )
    payments = query("SELECT * FROM payment WHERE order_id=%s ORDER BY paid_at", (oid,))
    due = query("SELECT fn_order_due(%s) AS due", (oid,), one=True)["due"]
    return render_template("order_detail.html", o=o, items=items, payments=payments, due=due)


@app.route("/orders/<int:oid>/results", methods=["POST"])
def order_results(oid):
    updates = []
    for key, val in request.form.items():
        if key.startswith("result_"):
            ot_id = int(key.split("_", 1)[1])
            updates.append((to_decimal(val), ot_id, oid))
    try:
        with transaction() as cur:
            cur.executemany(
                "UPDATE order_test SET result_value=%s WHERE order_test_id=%s AND order_id=%s", updates
            )
        st = query("SELECT status FROM lab_order WHERE order_id=%s", (oid,), one=True)["status"]
        msg = "Results saved." + note("Flags were set by trigger.")
        if st == "COMPLETED":
            msg += " All results entered, so the order is now COMPLETED." + note("(auto-complete trigger)")
        flash(msg, "success")
    except mysql.connector.Error as e:
        flash(db_error_message(e), "danger")
    return redirect(url_for("order_detail", oid=oid))


@app.route("/orders/<int:oid>/pay", methods=["POST"])
def order_pay(oid):
    amount = to_decimal(request.form.get("amount"))
    mode = request.form.get("mode", "CASH")
    if amount is None:
        flash("Enter a valid amount.", "warning")
        return redirect(url_for("order_detail", oid=oid))
    try:
        execute("INSERT INTO payment (order_id, amount, mode) VALUES (%s, %s, %s)", (oid, amount, mode))
        flash(f"Payment of {inr(amount)} recorded.", "success")
    except mysql.connector.Error as e:
        flash(db_error_message(e), "danger")
    return redirect(url_for("order_detail", oid=oid))


@app.route("/orders/<int:oid>/discount", methods=["POST"])
def order_discount(oid):
    try:
        execute("UPDATE lab_order SET discount=%s WHERE order_id=%s",
                (to_decimal(request.form.get("discount"), Decimal("0")), oid))
        flash("Discount updated." + note("Net amount recalculated (generated column)."), "success")
    except mysql.connector.Error as e:
        flash(db_error_message(e), "danger")
    return redirect(url_for("order_detail", oid=oid))


@app.route("/orders/<int:oid>/report")
def order_report(oid):
    rows = query("SELECT * FROM v_patient_report WHERE order_id=%s ORDER BY category, test_name", (oid,))
    if not rows:
        flash("Order not found.", "warning")
        return redirect(url_for("orders"))
    summary = query("SELECT * FROM v_order_summary WHERE order_id=%s", (oid,), one=True)
    return render_template("report.html", rows=rows, h=rows[0], s=summary)


# ------------------------------------------------------------------ reference ranges
@app.route("/tests/<int:tid>/ranges", methods=["POST"])
def range_add(tid):
    f = request.form
    try:
        execute("""INSERT INTO test_range (test_id, gender, age_min, age_max, normal_min, normal_max)
                   VALUES (%s, %s, %s, %s, %s, %s)""",
                (tid, f["gender"], f["age_min"], f["age_max"], f["normal_min"], f["normal_max"]))
        flash("Reference range added. It applies to results entered from now on.", "success")
    except mysql.connector.Error as e:
        flash(db_error_message(e), "danger")
    return redirect(url_for("test_edit", tid=tid))


@app.route("/tests/<int:tid>/ranges/<int:rid>/delete", methods=["POST"])
def range_delete(tid, rid):
    execute("DELETE FROM test_range WHERE range_id=%s AND test_id=%s", (rid, tid))
    flash("Reference range removed.", "success")
    return redirect(url_for("test_edit", tid=tid))


# ------------------------------------------------------------------ PDF + verification
def verification_url(order_id):
    code = query("SELECT verify_code FROM lab_order WHERE order_id=%s", (order_id,), one=True)["verify_code"]
    base = os.getenv("PUBLIC_BASE_URL") or request.host_url
    return base.rstrip("/") + url_for("verify", code=code)


@app.route("/orders/<int:oid>/report.pdf")
def order_pdf(oid):
    rows = query("SELECT * FROM v_patient_report WHERE order_id=%s ORDER BY category, test_name", (oid,))
    if not rows:
        flash("Order not found.", "warning")
        return redirect(url_for("orders"))
    summary = query("SELECT * FROM v_order_summary WHERE order_id=%s", (oid,), one=True)
    return Response(
        build_report_pdf(rows, summary, verification_url(oid)), mimetype="application/pdf",
        headers={"Content-Disposition": f"attachment; filename=patholab-report-{oid}.pdf"},
    )


@app.route("/verify/<code>")
def verify(code):
    """Public page: confirms that a printed report matches the database."""
    o = query("SELECT order_id FROM lab_order WHERE verify_code=%s", (code,), one=True)
    rows = query("SELECT * FROM v_patient_report WHERE order_id=%s ORDER BY category, test_name",
                 (o["order_id"],)) if o else []
    return render_template("verify.html", rows=rows), 200 if rows else 404


# ------------------------------------------------------------------ audit log
# column heading -> what to sort by (only these can reach ORDER BY)
AUDIT_SORTS = {"when": "audit_id", "who": "changed_by", "action": "action", "table": "table_name", "row": "row_id"}


@app.route("/audit")
def audit():
    table = request.args.get("table", "")
    action = request.args.get("action", "")
    q = request.args.get("q", "").strip()
    start, end = date_arg("from"), date_arg("to")
    if start and end and start > end:
        start, end = end, start
    sort = request.args.get("sort", "when")
    sort = sort if sort in AUDIT_SORTS else "when"
    order = "asc" if request.args.get("order") == "asc" else "desc"

    conditions, params = [], []
    if table in ("lab_order", "order_test", "payment"):
        conditions.append("table_name = %s")
        params.append(table)
    if action in ("INSERT", "UPDATE", "DELETE"):
        conditions.append("action = %s")
        params.append(action)
    number = q.lstrip("#")
    if number.isdecimal() and len(number) < 9:   # a number is a row (order / result / payment) number
        conditions.append("row_id = %s")
        params.append(int(number))
    elif q:                                      # text: who did it, or a value such as UPI or PENDING
        conditions.append("(changed_by LIKE %s OR LOWER(CAST(old_values AS CHAR)) LIKE LOWER(%s)"
                          " OR LOWER(CAST(new_values AS CHAR)) LIKE LOWER(%s))")
        params += [f"%{q}%"] * 3
    if start:
        conditions.append("changed_at >= %s")
        params.append(start)
    if end:
        conditions.append("changed_at < DATE_ADD(%s, INTERVAL 1 DAY)")
        params.append(end)

    sql = "SELECT * FROM audit_log"
    if conditions:
        sql += " WHERE " + " AND ".join(conditions)
    sql += f" ORDER BY {AUDIT_SORTS[sort]} {order}, audit_id DESC"
    rows, pg = paginate(sql, params)
    return render_template("audit.html", rows=rows, pg=pg, per=rows_per_page(), limits=PER_PAGE, table=table,
                           action=action, q=q, start=start, end=end, sort=sort, order=order)


# ------------------------------------------------------------------ transaction demo
def run_transaction_demo(patient_id, test_id, amount, on_error):
    """Order + payment inside one transaction. Returns (log, rows before, rows after)."""
    log = []
    conn = get_conn()
    cur = conn.cursor(dictionary=True)

    def run(sql, params=()):
        cur.execute(sql, params)
        shown = sql
        for p in params:
            shown = shown.replace("%s", repr(str(p)), 1)
        log.append(("ok", shown))
        return cur.lastrowid

    def counts():
        cur.execute("""SELECT (SELECT COUNT(*) FROM lab_order) AS orders,
                              (SELECT COUNT(*) FROM order_test) AS tests,
                              (SELECT COUNT(*) FROM payment) AS payments""")
        return cur.fetchone()

    try:
        before = counts()
        conn.commit()
        run("START TRANSACTION")
        order_id = run("INSERT INTO lab_order (patient_id) VALUES (%s)", (patient_id,))
        run("INSERT INTO order_test (order_id, test_id) VALUES (%s, %s)", (order_id, test_id))
        run("SAVEPOINT order_saved")
        try:
            run("INSERT INTO payment (order_id, amount, mode) VALUES (%s, %s, 'CASH')", (order_id, amount))
            run("COMMIT")
        except mysql.connector.Error as e:
            log.append(("error", db_error_message(e)))
            if on_error == "savepoint":
                run("ROLLBACK TO SAVEPOINT order_saved")
                run("COMMIT")
            else:
                run("ROLLBACK")
        after = counts()
        return log, before, after
    except mysql.connector.Error as e:
        conn.rollback()
        log.append(("error", db_error_message(e)))
        log.append(("ok", "ROLLBACK"))
        return log, None, None
    finally:
        conn.close()


@app.route("/transactions", methods=["GET", "POST"])
def transaction_demo():
    result = None
    if request.method == "POST":
        f = request.form
        amount = to_decimal(f.get("amount"))
        if amount is None:
            flash("Enter a payment amount.", "warning")
        else:
            result = run_transaction_demo(f["patient_id"], f["test_id"], amount, f.get("on_error"))
    return render_template(
        "transactions.html", result=result, form=request.form,
        patients=query("SELECT patient_id, name FROM patient ORDER BY name"),
        tests=query("SELECT test_id, name, price FROM test ORDER BY name"),
    )


# ------------------------------------------------------------------ live SQL (admin)
@app.route("/sql-live")
def sql_live():
    triggers = {}
    for t in query("""SELECT TRIGGER_NAME AS name, EVENT_MANIPULATION AS event, EVENT_OBJECT_TABLE AS tbl
                      FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE()
                      ORDER BY ACTION_TIMING = 'AFTER', ACTION_ORDER"""):
        triggers.setdefault(f"{t['event']} {t['tbl']}", []).append(t["name"])
    return render_template("sql_live.html", triggers=triggers)


@app.route("/sql-live/data")
def sql_live_data():
    return jsonify(sqllog.since(request.args.get("after", 0, type=int)))


# ------------------------------------------------------------------ analytics
def date_arg(name):
    """A date from the address bar as YYYY-MM-DD, or "" if missing or not a date."""
    try:
        return date.fromisoformat(request.args.get(name, "")).isoformat()
    except ValueError:
        return ""


def filter_revenue_by_date(sql, start, end):
    """Add a date range to the revenue-per-day query (uses the index on paid_at)."""
    conditions, params = [], []
    if start:
        conditions.append("paid_at >= %s")
        params.append(start)
    if end:     # everything before the next midnight, so the end day is included
        conditions.append("paid_at < DATE_ADD(%s, INTERVAL 1 DAY)")
        params.append(end)
    if conditions:
        sql = sql.replace("GROUP BY", "WHERE " + " AND ".join(conditions) + "\nGROUP BY", 1)
    return sql, params


@app.route("/analytics")
def analytics():
    results = []
    pay_from, pay_to = date_arg("pay_from"), date_arg("pay_to")
    if pay_from and pay_to and pay_from > pay_to:
        pay_from, pay_to = pay_to, pay_from
    for q in ANALYTIC_QUERIES:
        sql, params = q["sql"], ()
        if q["key"] == "revenue_per_day":
            sql, params = filter_revenue_by_date(sql, pay_from, pay_to)
        rows, pg = paginate(sql, params, param="p_" + q["key"])
        results.append({**q, "pg": pg, "rows": rows, "cols": list(rows[0].keys()) if rows else []})

    d_to = request.args.get("to") or date.today().isoformat()
    d_from = request.args.get("from") or (date.today() - timedelta(days=6)).isoformat()
    proc_rows = call_proc("sp_daily_revenue", (d_from, d_to))
    # a procedure returns all its rows, so this one is cut into pages here
    proc_pg = page_info("p_daily", len(proc_rows))
    proc_rows = proc_rows[proc_pg["offset"]:proc_pg["offset"] + proc_pg["per"]]
    objects = query(DB_OBJECTS_SQL)
    return render_template(
        "analytics.html", results=results, proc_rows=proc_rows,
        d_from=d_from, d_to=d_to, objects=objects,
        proc_pg=proc_pg, per=rows_per_page(), limits=PER_PAGE, pay_from=pay_from, pay_to=pay_to,
    )


if __name__ == "__main__":
    app.run(debug=True, port=int(os.getenv("PORT", "5000")))
