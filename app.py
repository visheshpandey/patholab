"""PathoLab - Pathology Management System (Flask + MySQL, raw SQL)."""
import os
from datetime import date, timedelta
from decimal import Decimal, InvalidOperation

import mysql.connector
from flask import Flask, flash, redirect, render_template, request, url_for

from db import call_proc, db_error_message, execute, query, transaction
from queries import ANALYTIC_QUERIES, DB_OBJECTS_SQL

app = Flask(__name__)
app.secret_key = os.getenv("SECRET_KEY", "patholab-dev-key")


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
    return render_template("dashboard.html", s=stats, recent=recent, week=week, max_val=max_val)


# ------------------------------------------------------------------ patients
@app.route("/patients")
def patients():
    q = request.args.get("q", "").strip()
    if q:
        rows = query(
            """SELECT p.*, TIMESTAMPDIFF(YEAR, p.dob, CURDATE()) AS age,
                      (SELECT COUNT(*) FROM lab_order o WHERE o.patient_id = p.patient_id) AS orders
               FROM patient p
               WHERE p.name LIKE %s OR p.phone LIKE %s
               ORDER BY p.name""",
            (f"%{q}%", f"%{q}%"),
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
    rows = query(
        """SELECT d.*, COUNT(o.order_id) AS orders
           FROM doctor d LEFT JOIN lab_order o ON o.doctor_id = d.doctor_id
           GROUP BY d.doctor_id ORDER BY d.name"""
    )
    return render_template("doctors.html", rows=rows)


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
    rows = query(
        """SELECT t.*, COUNT(ot.order_test_id) AS booked
           FROM test t LEFT JOIN order_test ot ON ot.test_id = t.test_id
           GROUP BY t.test_id ORDER BY t.category, t.name"""
    )
    return render_template("tests.html", rows=rows, sample_types=SAMPLE_TYPES)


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
            flash("Test updated. Existing bills keep their old price (price-lock trigger).", "success")
            return redirect(url_for("tests"))
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
    t = query("SELECT * FROM test WHERE test_id=%s", (tid,), one=True)
    return render_template("test_form.html", t=t, sample_types=SAMPLE_TYPES)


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
    sql = "SELECT * FROM v_order_summary WHERE 1=1"
    params = []
    if status in ("PENDING", "COMPLETED"):
        sql += " AND status=%s"
        params.append(status)
    if pay in ("PAID", "PARTIAL", "UNPAID"):
        sql += " AND payment_state=%s"
        params.append(pay)
    sql += " ORDER BY order_date DESC"
    return render_template("orders.html", rows=query(sql, params), status=status, pay=pay)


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
            flash(f"Order #{order_id} created. Bill was calculated by the database triggers.", "success")
            return redirect(url_for("order_detail", oid=order_id))
        except mysql.connector.Error as e:
            flash(db_error_message(e), "danger")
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
        """SELECT ot.*, t.code, t.name, t.unit, t.normal_min, t.normal_max, t.price AS current_price
           FROM order_test ot JOIN test t ON t.test_id = ot.test_id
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
        msg = "Results saved. Flags were set by trigger."
        if st == "COMPLETED":
            msg += " All results entered, so the order is now COMPLETED (auto-complete trigger)."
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
        flash("Discount updated. Net amount recalculated (generated column).", "success")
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


# ------------------------------------------------------------------ analytics
@app.route("/analytics")
def analytics():
    results = []
    for q in ANALYTIC_QUERIES:
        rows = query(q["sql"])
        results.append({**q, "rows": rows, "cols": list(rows[0].keys()) if rows else []})

    d_to = request.args.get("to") or date.today().isoformat()
    d_from = request.args.get("from") or (date.today() - timedelta(days=6)).isoformat()
    proc_rows = call_proc("sp_daily_revenue", (d_from, d_to))
    objects = query(DB_OBJECTS_SQL)
    return render_template(
        "analytics.html", results=results, proc_rows=proc_rows,
        d_from=d_from, d_to=d_to, objects=objects,
    )


if __name__ == "__main__":
    app.run(debug=True, port=int(os.getenv("PORT", "5000")))
