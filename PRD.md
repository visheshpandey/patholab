# PathoLab — Pathology Management System PRD

Dec 11, 2026 · vishu

## Overview

PathoLab is a web app for a small pathology lab. It covers patient registration, ordering tests, auto-billing, entering results with abnormal flags, printing reports, and taking payments. MySQL holds all the business rules through triggers, views, a stored procedure and a function, and the app layer stays thin.

**Problem.** Small labs track orders, results and dues on paper or in spreadsheets. That leads to wrong bills, missed abnormal values, and no clear view of pending reports or unpaid amounts.

**Goal.** Build a working system for the DBMS course project (topic #49, team of 2) where SQL is the main component and every step in the live demo shows a visible database effect.

**Success criteria**

- One normalized schema (3NF) of 6 tables with PK, FK, UNIQUE, CHECK and ENUM constraints
- 6 triggers, 2 views, 1 stored procedure and 1 function, all exercised from the UI
- 5 analytic queries shown on screen together with their SQL text
- The full demo flow runs in under 3 minutes on seeded data

## Users and roles

| Role | Uses | Main tasks |
|---|---|---|
| Receptionist | Patients, New order, Payments | Register patients, book tests, collect payment |
| Lab technician | Orders, Enter results | Enter test values and check flags |
| Admin / owner | Doctors, Test catalog, Analytics | Maintain masters and see revenue and dues |

Phase 1 has no login, and all roles use the same UI. Phase 2 adds role-based login.

## Functional requirements

| ID | Module | Requirement |
|---|---|---|
| F1 | Dashboard | Show today's orders, revenue, pending reports and total dues |
| F2 | Patients | Add, edit and search by name or phone; phone is unique |
| F3 | Patients | Patient page lists all past orders |
| F4 | Doctors | Add and list referring doctors |
| F5 | Test catalog | Add and edit tests with code, category, price, unit, normal range and sample type |
| F6 | New order | Pick patient, optional doctor, one or more tests and a discount; the bill is computed by triggers |
| F7 | Orders | List with status (PENDING / COMPLETED) and payment state (PAID / PARTIAL / UNPAID) |
| F8 | Enter results | Technician enters a value per test; the trigger sets LOW / NORMAL / HIGH |
| F9 | Auto-complete | When every test has a result, the order becomes COMPLETED automatically |
| F10 | Report | Printable report from the report view, with abnormal values highlighted |
| F11 | Payments | Record cash, UPI or card payments; a trigger blocks overpayment |
| F12 | Analytics | Run the 5 queries plus the daily-revenue procedure, showing each SQL text beside its result |
| F13 | Data rules | No deleting a test or doctor that is used in an order (FK RESTRICT) |

## Database design

The database has 6 tables in 3NF. `order_test` resolves the many-to-many link between orders and tests, and stores the price at booking time so later price changes don't alter old bills.

| Table | Key columns | Constraints |
|---|---|---|
| patient | patient_id PK, name, gender, dob, phone, email, address, created_at | phone UNIQUE, gender ENUM(M,F,O) |
| doctor | doctor_id PK, name, specialization, phone, clinic | phone UNIQUE |
| test | test_id PK, code, name, category, price, unit, normal_min, normal_max, sample_type | code UNIQUE, CHECK price > 0, CHECK normal_min <= normal_max |
| lab_order | order_id PK, patient_id FK, doctor_id FK (nullable), order_date, status, total_amount, discount, net_amount | net_amount = total - discount (generated column), CHECK discount <= total |
| order_test | order_test_id PK, order_id FK, test_id FK, price, result_value, flag, result_at | UNIQUE(order_id, test_id), flag ENUM(LOW, NORMAL, HIGH) |
| payment | payment_id PK, order_id FK, amount, mode, paid_at | CHECK amount > 0, mode ENUM(CASH, UPI, CARD) |

**Relationships**

- patient 1 — N lab_order
- doctor 1 — N lab_order (optional, for walk-in patients)
- lab_order 1 — N order_test N — 1 test
- lab_order 1 — N payment
- Deleting an order cascades to its order_test and payment rows. Patient, doctor and test are RESTRICT.

## SQL objects

The database enforces billing, flagging and order status itself. The app only inserts and updates rows.

**Triggers**

| Trigger | Event | What it does |
|---|---|---|
| trg_ot_price_lock | BEFORE INSERT on order_test | Copies the current test price into the row |
| trg_ot_bill_add | AFTER INSERT on order_test | Adds the price to lab_order.total_amount |
| trg_ot_bill_sub | AFTER DELETE on order_test | Subtracts the price when a test is removed |
| trg_ot_flag | BEFORE UPDATE on order_test | Sets LOW / NORMAL / HIGH from the normal range and stamps result_at |
| trg_ot_autocomplete | AFTER UPDATE on order_test | Marks the order COMPLETED when no result is pending |
| trg_pay_no_overpay | BEFORE INSERT on payment | SIGNALs an error if the amount exceeds the amount due |

**Views, routine and function**

- `v_patient_report`: one row per test result with patient, doctor, range and flag, used by the printable report
- `v_order_summary`: each order with net amount, paid, due and a payment state of PAID / PARTIAL / UNPAID
- `fn_order_due(order_id)`: returns the net amount minus payments
- `sp_daily_revenue(from, to)`: returns orders, billed and collected amounts per day

**Analytic queries (shown live in the app)**

1. Revenue collected per day
2. Top 5 tests by number of bookings, with revenue
3. Tests referred per doctor
4. Pending reports (orders with results still missing) and their age in hours
5. Unpaid and partly paid bills with the amount due

## Tech stack and structure

| Layer | Choice | Why |
|---|---|---|
| Database | MySQL 8 | Triggers, views, routines, CHECK constraints, generated columns |
| Backend | Python 3 + Flask, mysql-connector-python | Raw SQL with no ORM, so every query is visible and explainable |
| UI | Jinja2 + Bootstrap 5 (bundled locally) | Clean screens with no build step, and no internet needed at the demo |
| Config | .env file (DB host, user, password, name) | Same code runs on both team laptops |

```
patholab/
├── app.py              # Flask routes
├── db.py               # connection + query helpers
├── queries.py          # the 5 analytic queries (SQL text shown in UI)
├── init_db.py          # runs all sql/ files in order
├── requirements.txt
├── .env.example
├── sql/
│   ├── 01_schema.sql
│   ├── 02_triggers.sql
│   ├── 03_views_routines.sql
│   ├── 04_seed.sql
│   └── patholab_full.sql   # all 4 in one, for Workbench/phpMyAdmin
├── templates/          # Jinja2 pages
└── static/vendor/      # Bootstrap bundled locally, works offline
```

## Demo flow and acceptance

**Live demo (about 3 minutes)**

1. Dashboard: point out the seeded numbers.
2. Add a new patient. Then try the same phone again to show the UNIQUE constraint error.
3. New order with 3 tests and a ₹50 discount. The bill appears without any app-side calculation (price-lock and bill triggers).
4. Enter results with one value out of range. It is flagged HIGH or LOW (flag trigger), and the order turns COMPLETED (auto-complete trigger).
5. Open the printable report, which comes from `v_patient_report`.
6. Pay part of the bill so it shows PARTIAL, then try to overpay to show the trigger error.
7. Analytics: run the 5 queries and the daily-revenue procedure, with their SQL on screen.

**Acceptance criteria**

- [ ] `python init_db.py` builds the database and seed data from scratch with no errors
- [ ] The order total always equals the sum of its order_test prices, minus the discount
- [ ] Changing a test's price does not change bills that already exist
- [ ] A value below normal_min is LOW, one above normal_max is HIGH, and anything in between is NORMAL
- [ ] The order becomes COMPLETED only when every test has a result
- [ ] A payment above the due amount is rejected with a clear message
- [ ] A test or doctor used in an order cannot be deleted

## Phase 2 enhancements

Phase 2 adds 16 features ranked by SQL marks per effort. The P1 set (1, 2, 3, 6, 9, 12) is the target if 1–2 days are available.

| # | Feature | Priority | New SQL objects | What it adds |
|---|---|---|---|---|
| 1 | Role-based login (Admin, Receptionist, Technician) | P1 | `app_user` table, hashed passwords, role ENUM | Each role sees only its own screens |
| 2 | Audit log | P1 | `audit_log` table, AFTER INSERT/UPDATE/DELETE triggers on orders, results, payments | Who changed what and when, with old and new values |
| 3 | Reference ranges by age and gender | P1 | `test_range` table; flag trigger looks up the matching range | Correct flags for men, women and children |
| 4 | Test packages | P2 | `package`, `package_test` tables; trigger applies the package price | Bundles such as Full Body Checkup at a fixed price |
| 5 | Sample tracking | P2 | `sample` table, status ENUM COLLECTED → RECEIVED → PROCESSING → REPORTED, timestamp per step | Turnaround time per test |
| 6 | PDF report with QR verification | P1 | Report verification code column on `lab_order` | Downloadable report a third party can verify |
| 7 | Critical-value alerts | P2 | `critical_min` / `critical_max` on `test`, `notification` table filled by trigger | Red dashboard alert for dangerous values |
| 8 | GST invoice and receipts | P2 | Invoice number generated by trigger (INV-2026-0001), GST columns | Printable tax invoice |
| 9 | Dashboard charts | P1 | Aggregate queries over orders, tests, doctors | Revenue trend, category split, referrals (Chart.js, bundled) |
| 10 | Patient result history graph | P2 | Query of one test across a patient's orders | Trend of a value, such as HbA1c, over visits |
| 11 | Doctor commission | P2 | `commission_pct` on `doctor`, monthly payout procedure | Monthly payout per referring doctor |
| 12 | Transactions with rollback demo | P1 | START TRANSACTION, SAVEPOINT, ROLLBACK in order + payment flow | Shows atomicity live |
| 13 | Index tuning page | P3 | Indexes plus EXPLAIN before and after | Query performance discussion |
| 14 | Monthly report procedure with a cursor | P3 | Stored procedure using a CURSOR | Covers cursors for the viva |
| 15 | Soft delete and archiving | P3 | `is_active` flags, EVENT that archives orders older than one year | Event scheduler and archival |
| 16 | Backup and restore | P3 | mysqldump run from an admin page | Disaster-recovery story |

**Not planned:** SMS or WhatsApp sending, online booking and payment gateways. They need external APIs and add no SQL value.

**Phase 2 acceptance**

- [ ] Each role can open only its permitted pages; wrong passwords are rejected
- [ ] Every insert, update and delete on orders, results and payments writes one audit row
- [ ] A woman's Hb of 12.5 is NORMAL and a man's Hb of 12.5 is LOW
- [ ] The downloaded PDF matches the on-screen report, and its QR code opens the verification page
- [ ] A failure while creating an order with payment leaves no partial rows (rollback)

## Out of scope and future work

**Out of scope:** SMS or WhatsApp delivery of reports, online booking, payment gateways, multi-branch labs.

**Risks**

- MySQL version differences: CHECK constraints need MySQL 8.0.16 or later. On older versions they are ignored silently, and triggers still guard the key rules.
- Demo on a fresh laptop: `init_db.py` rebuilds everything in one command.

**Future work:** barcode labels for samples, a patient self-service portal, and lab instrument integration.
