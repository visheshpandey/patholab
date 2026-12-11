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

**4. Build the database** (schema, triggers, views, routines and demo data):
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

---

## Project structure
```
patholab/
├── app.py                  Flask routes (all SQL is visible here)
├── db.py                   connection, query helpers, readable MySQL error messages
├── queries.py              the 5 analytic queries (SQL text shown in the app)
├── init_db.py              builds the DB from sql/ (handles DELIMITER)
├── sql/
│   ├── 01_schema.sql       6 tables, PK/FK/UNIQUE/CHECK/ENUM, generated column
│   ├── 02_triggers.sql     6 triggers
│   ├── 03_views_routines.sql  2 views, 1 function, 1 stored procedure
│   ├── 04_seed.sql         demo data (inserted through the triggers)
│   └── patholab_full.sql   all four files in one (for Workbench / phpMyAdmin)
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
