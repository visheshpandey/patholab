# PathoLab: Pathology Management System

This is a DBMS course project (topic #49). It is a working web app for a small pathology lab: patients, referring doctors, a test catalog, orders, result entry with abnormal flags, printable reports, payments and analytics.

**SQL is the core.** Billing, the price lock, LOW/NORMAL/HIGH flags, order completion and the overpayment check all run in **MySQL triggers**. The Flask app only inserts and updates rows.

| Layer | Tech |
|---|---|
| Database | MySQL 8.0.16+ |
| Backend | Python 3.9+, Flask, mysql-connector-python (raw SQL, no ORM) |
| UI | Jinja2 + Bootstrap 5 (bundled in `static/vendor`, so it works offline) |

---

## Setup (about 5 minutes)

**1. Install** MySQL 8 and Python 3.

**2. Open a terminal in this folder and install the packages:**
```bash
python -m venv venv
venv\Scripts\activate          # Windows
# source venv/bin/activate     # macOS / Linux
pip install -r requirements.txt
```

**3. Configure the DB:** copy `.env.example` to `.env` and put in your MySQL password:
```
DB_HOST=localhost
DB_USER=root
DB_PASSWORD=your_mysql_password
DB_NAME=patholab
```

**4. Build the database** (schema, triggers, views, routines and demo data). This **erases** any existing `patholab` database:
```bash
python init_db.py
```
You can run this any time to reset everything to the demo state.
*Alternative:* open `sql/patholab_full.sql` in MySQL Workbench and execute it, or import it in phpMyAdmin.

**5. Run:**
```bash
python app.py
```
Then open **http://127.0.0.1:5000**.

**Windows shortcut:** double-click `start_patholab.bat`. It runs a private MySQL on port 3307 (set `DB_PORT=3307` and an empty `DB_PASSWORD` in `.env`), keeps your data between runs and upgrades it when needed.

**Upgrading an existing database** without losing data: `python migrate.py`

**Showing the SQL:** the app looks like normal lab software by default. For the demo and viva, add `SHOW_SQL=1` to `.env` and restart. That brings back the SQL, the trigger notes, **Live SQL** and **Transactions**.

**Large data:** **Reports** and **Orders** let you type the rows per page (up to 300) and slide to any page (`paging.py`, using `LIMIT` / `OFFSET`), and `sql/06_indexes.sql` adds the matching indexes.

## Logins

| Username | Password | Role | Can open |
|---|---|---|---|
| `admin` | `admin123` | Admin | everything |
| `reception` | `reception123` | Receptionist | patients, new order, payments, transactions |
| `tech` | `tech123` | Lab technician | orders, enter results |

Change these with **Change password** after signing in.

## Phase 2 features (PRD items 1, 2, 3, 6, 9, 12)

| Feature | Database objects | Where to see it |
|---|---|---|
| Role-based login | `app_user` | sign-in page |
| Audit log | `audit_log`, 9 `trg_audit_*` triggers | Audit log |
| Ranges by age and gender | `test_range`, `fn_ref_min`, `fn_ref_max`, `trg_ot_flag` | Test catalog → edit a test |
| PDF with QR verification | `lab_order.verify_code`, `trg_order_verify_code` | Report → Download PDF with QR |
| Dashboard charts | aggregate queries | Dashboard (Admin) |
| Live SQL (extra) | statements as they run, with their triggers | Live SQL (Admin) |
| Transaction rollback | START TRANSACTION, SAVEPOINT, ROLLBACK | Transactions, and "Paid now" on New order |

The QR code holds the address the app was opened at. A phone can only open it if the app is reachable from the phone; set `PUBLIC_BASE_URL` in `.env` to that address.

---

## Project structure
```
patholab/
├── app.py                  Flask routes (all SQL is visible here)
├── db.py                   connection, query helpers, readable MySQL error messages
├── queries.py              the 5 analytic queries (SQL text shown in the app)
├── init_db.py              builds the DB from sql/ (handles DELIMITER)
├── migrate.py              upgrades an existing DB without erasing it
├── auth.py                 login and role permissions
├── pdf_report.py           PDF report with QR code
├── sql/
│   ├── 01_schema.sql       6 tables, PK/FK/UNIQUE/CHECK/ENUM, generated column
│   ├── 02_triggers.sql     6 triggers
│   ├── 03_views_routines.sql  2 views, 1 function, 1 stored procedure
│   ├── 04_seed.sql         demo data (inserted through the triggers)
│   ├── 05_phase2.sql       login, audit, reference ranges, verification
│   ├── 06_indexes.sql      indexes for lists and reports
│   └── patholab_full.sql   all five files in one (for Workbench / phpMyAdmin)
├── templates/              Jinja2 pages
└── static/vendor/          Bootstrap CSS/JS + icons (offline)
```

## Database objects

**Tables:** `patient`, `doctor`, `test`, `lab_order`, `order_test`, `payment`

| Trigger | Event | Rule |
|---|---|---|
| `trg_ot_price_lock` | BEFORE INSERT order_test | copies the current test price into the order (old bills never change) |
| `trg_ot_bill_add` | AFTER INSERT order_test | adds the price to the order total |
| `trg_ot_bill_sub` | AFTER DELETE order_test | subtracts the price |
| `trg_ot_flag` | BEFORE UPDATE order_test | sets LOW / NORMAL / HIGH from the normal range |
| `trg_ot_autocomplete` | AFTER UPDATE order_test | order becomes COMPLETED when every result is entered |
| `trg_pay_no_overpay` | BEFORE INSERT payment | `SIGNAL` error if the payment exceeds the amount due |

- **Views:** `v_patient_report` (the printable report), `v_order_summary` (net, paid, due, PAID/PARTIAL/UNPAID)
- **Function:** `fn_order_due(order_id)`
- **Procedure:** `sp_daily_revenue(from, to)`
- **Generated column:** `lab_order.net_amount = total_amount - discount`

---

## Demo script (about 3 minutes)

0. **Sign in** as `admin`.
1. **Dashboard:** the cards come from SQL, and the 7-day chart is `CALL sp_daily_revenue()`.
2. **Patients → Add patient:** save. Then add another patient with the **same phone**, which shows the *UNIQUE constraint* error.
3. **New order:** pick the patient, 3 tests and a ₹50 discount. The bill appears, computed by **trg_ot_price_lock + trg_ot_bill_add**.
4. **Enter results:** put one value outside the range, and it is flagged **HIGH/LOW** (trg_ot_flag). Fill all the values, and the order turns **COMPLETED** (trg_ot_autocomplete).
5. **Report:** a printable report from `v_patient_report` (Print → Save as PDF).
6. **Payment:** pay part of the bill (PARTIAL). Then try paying more than the due amount, which shows **"Blocked by trigger: Overpayment blocked"**.
7. **Test catalog:** change a test's price. Old orders still show the old billed price (price lock).
8. **Doctors:** try deleting Dr. Anil Sharma, which shows the *FOREIGN KEY RESTRICT* error.
9. **Analytics & SQL:** the 5 queries, each beside its SQL, plus the procedure and the list of DB objects from `information_schema`.

## Viva quick answers
- **Why `order_test`?** Order↔Test is many-to-many. The junction table also stores the per-test result and the locked price, which keeps the schema in 3NF.
- **Why store the price in `order_test` when `test` already has one?** A bill is a historical fact. If the catalog price changes later, old bills must not change.
- **Why triggers instead of app code?** The rules hold no matter who writes to the DB (the app, Workbench or a script), so the data stays consistent.
- **Why is `net_amount` a generated column?** It can never go out of sync with total and discount.
- **What does CASCADE vs RESTRICT do here?** Deleting an order removes its tests and payments (CASCADE). A test or doctor that is used in an order can't be deleted (RESTRICT).
