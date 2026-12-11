"""Login and role-based access."""
from flask import abort, flash, redirect, render_template, request, session, url_for
from werkzeug.security import check_password_hash, generate_password_hash

from db import execute, query

ADMIN, RECEPTIONIST, TECHNICIAN = "ADMIN", "RECEPTIONIST", "TECHNICIAN"
ALL = {ADMIN, RECEPTIONIST, TECHNICIAN}
FRONT_DESK = {ADMIN, RECEPTIONIST}
LAB = {ADMIN, TECHNICIAN}

PUBLIC = {"login", "verify", "static"}

# endpoint -> roles allowed. Anything not listed is ADMIN only.
PERMISSIONS = {
    **dict.fromkeys(
        ["dashboard", "orders", "order_detail", "order_report", "order_pdf", "logout", "password"], ALL),
    **dict.fromkeys(
        ["patients", "patient_new", "patient_edit", "patient_detail", "order_new", "order_pay",
         "order_discount", "transaction_demo"], FRONT_DESK),
    "order_results": LAB,
}


def can(endpoint):
    return session.get("role") in PERMISSIONS.get(endpoint, {ADMIN})


def init_auth(app):
    app.config["SESSION_COOKIE_SAMESITE"] = "Lax"

    @app.before_request
    def guard():
        ep = request.endpoint
        if ep is None or ep in PUBLIC:
            return None
        if "user_id" not in session:
            return redirect(url_for("login", next=request.path))
        if not can(ep):
            abort(403)
        return None

    @app.context_processor
    def helpers():
        return {"can": can}

    @app.errorhandler(403)
    def forbidden(_):
        return render_template("forbidden.html"), 403

    @app.route("/login", methods=["GET", "POST"])
    def login():
        if request.method == "POST":
            user = query("SELECT * FROM app_user WHERE username=%s",
                         (request.form.get("username", "").strip(),), one=True)
            if user and check_password_hash(user["password_hash"], request.form.get("password", "")):
                session.clear()
                session.update(user_id=user["user_id"], username=user["username"],
                               full_name=user["full_name"], role=user["role"])
                target = request.args.get("next", "")
                # only follow paths inside this app
                if not target.startswith("/") or target.startswith("//") or "\\" in target:
                    target = url_for("dashboard")
                return redirect(target)
            flash("Wrong username or password.", "danger")
        return render_template("login.html")

    @app.route("/logout", methods=["POST"])
    def logout():
        session.clear()
        return redirect(url_for("login"))

    @app.route("/password", methods=["GET", "POST"])
    def password():
        if request.method == "POST":
            f = request.form
            user = query("SELECT * FROM app_user WHERE user_id=%s", (session["user_id"],), one=True)
            if not check_password_hash(user["password_hash"], f.get("current", "")):
                flash("Current password is wrong.", "danger")
            elif len(f.get("new", "")) < 6:
                flash("The new password needs at least 6 characters.", "warning")
            elif f.get("new") != f.get("again"):
                flash("The two new passwords don't match.", "warning")
            else:
                execute("UPDATE app_user SET password_hash=%s WHERE user_id=%s",
                        (generate_password_hash(f["new"]), user["user_id"]))
                flash("Password changed.", "success")
                return redirect(url_for("dashboard"))
        return render_template("password.html")
