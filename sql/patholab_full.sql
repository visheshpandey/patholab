-- =====================================================================
-- PathoLab - Pathology Management System
-- 01_schema.sql : database + 6 tables (3NF)
-- Requires MySQL 8.0.16+ (CHECK constraints, generated columns)
-- =====================================================================

DROP DATABASE IF EXISTS patholab;
CREATE DATABASE patholab CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE patholab;

-- ---------------------------------------------------------------------
-- 1. patient
-- ---------------------------------------------------------------------
CREATE TABLE patient (
    patient_id   INT AUTO_INCREMENT PRIMARY KEY,
    name         VARCHAR(100) NOT NULL,
    gender       ENUM('M','F','O') NOT NULL,
    dob          DATE NOT NULL,
    phone        VARCHAR(15)  NOT NULL,
    email        VARCHAR(100),
    address      VARCHAR(255),
    created_at   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_patient_phone UNIQUE (phone),
    CONSTRAINT chk_patient_phone CHECK (CHAR_LENGTH(phone) >= 10)
);

-- ---------------------------------------------------------------------
-- 2. doctor (referring doctor)
-- ---------------------------------------------------------------------
CREATE TABLE doctor (
    doctor_id      INT AUTO_INCREMENT PRIMARY KEY,
    name           VARCHAR(100) NOT NULL,
    specialization VARCHAR(100) NOT NULL,
    phone          VARCHAR(15)  NOT NULL,
    clinic         VARCHAR(150),
    CONSTRAINT uq_doctor_phone UNIQUE (phone)
);

-- ---------------------------------------------------------------------
-- 3. test (catalog / master)
-- ---------------------------------------------------------------------
CREATE TABLE test (
    test_id      INT AUTO_INCREMENT PRIMARY KEY,
    code         VARCHAR(20)  NOT NULL,
    name         VARCHAR(100) NOT NULL,
    category     VARCHAR(50)  NOT NULL,
    price        DECIMAL(10,2) NOT NULL,
    unit         VARCHAR(30)  NOT NULL,
    normal_min   DECIMAL(10,2) NOT NULL,
    normal_max   DECIMAL(10,2) NOT NULL,
    sample_type  ENUM('Blood','Urine','Stool','Swab','Other') NOT NULL DEFAULT 'Blood',
    CONSTRAINT uq_test_code   UNIQUE (code),
    CONSTRAINT chk_test_price CHECK (price > 0),
    CONSTRAINT chk_test_range CHECK (normal_min <= normal_max)
);

-- ---------------------------------------------------------------------
-- 4. lab_order (one visit / bill)
--    total_amount is maintained by triggers; net_amount is generated.
-- ---------------------------------------------------------------------
CREATE TABLE lab_order (
    order_id     INT AUTO_INCREMENT PRIMARY KEY,
    patient_id   INT NOT NULL,
    doctor_id    INT NULL,
    order_date   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    status       ENUM('PENDING','COMPLETED') NOT NULL DEFAULT 'PENDING',
    total_amount DECIMAL(10,2) NOT NULL DEFAULT 0,
    discount     DECIMAL(10,2) NOT NULL DEFAULT 0,
    net_amount   DECIMAL(10,2) AS (total_amount - discount) STORED,
    CONSTRAINT fk_order_patient FOREIGN KEY (patient_id)
        REFERENCES patient(patient_id) ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_order_doctor FOREIGN KEY (doctor_id)
        REFERENCES doctor(doctor_id) ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_order_discount CHECK (discount >= 0 AND discount <= total_amount)
);

-- ---------------------------------------------------------------------
-- 5. order_test (M:N between lab_order and test, holds the result)
-- ---------------------------------------------------------------------
CREATE TABLE order_test (
    order_test_id INT AUTO_INCREMENT PRIMARY KEY,
    order_id      INT NOT NULL,
    test_id       INT NOT NULL,
    price         DECIMAL(10,2) NOT NULL DEFAULT 0,   -- locked by trigger
    result_value  DECIMAL(10,2) NULL,
    flag          ENUM('LOW','NORMAL','HIGH') NULL,   -- set by trigger
    result_at     DATETIME NULL,
    CONSTRAINT uq_order_test UNIQUE (order_id, test_id),
    CONSTRAINT fk_ot_order FOREIGN KEY (order_id)
        REFERENCES lab_order(order_id) ON DELETE CASCADE,
    CONSTRAINT fk_ot_test FOREIGN KEY (test_id)
        REFERENCES test(test_id) ON DELETE RESTRICT
);

-- ---------------------------------------------------------------------
-- 6. payment
-- ---------------------------------------------------------------------
CREATE TABLE payment (
    payment_id INT AUTO_INCREMENT PRIMARY KEY,
    order_id   INT NOT NULL,
    amount     DECIMAL(10,2) NOT NULL,
    mode       ENUM('CASH','UPI','CARD') NOT NULL,
    paid_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_pay_order FOREIGN KEY (order_id)
        REFERENCES lab_order(order_id) ON DELETE CASCADE,
    CONSTRAINT chk_pay_amount CHECK (amount > 0)
);

-- Helpful indexes for search and reports
CREATE INDEX idx_patient_name ON patient(name);
CREATE INDEX idx_order_date   ON lab_order(order_date);
CREATE INDEX idx_pay_date     ON payment(paid_at);
-- =====================================================================
-- PathoLab - 02_triggers.sql : 6 triggers holding the business rules
-- =====================================================================
USE patholab;

DROP TRIGGER IF EXISTS trg_ot_price_lock;
DROP TRIGGER IF EXISTS trg_ot_bill_add;
DROP TRIGGER IF EXISTS trg_ot_bill_sub;
DROP TRIGGER IF EXISTS trg_ot_flag;
DROP TRIGGER IF EXISTS trg_ot_autocomplete;
DROP TRIGGER IF EXISTS trg_pay_no_overpay;

DELIMITER $$

-- 1) Price lock: copy the CURRENT catalog price into order_test.
--    Later price changes in `test` will not change old bills.
CREATE TRIGGER trg_ot_price_lock
BEFORE INSERT ON order_test
FOR EACH ROW
BEGIN
    DECLARE v_price DECIMAL(10,2);
    SELECT price INTO v_price FROM test WHERE test_id = NEW.test_id;
    SET NEW.price = v_price;
    SET NEW.result_value = NULL, NEW.flag = NULL, NEW.result_at = NULL;
END$$

-- 2) Bill add: a test added to an order increases its total.
--    A new test also means the order is pending again.
CREATE TRIGGER trg_ot_bill_add
AFTER INSERT ON order_test
FOR EACH ROW
BEGIN
    UPDATE lab_order
       SET total_amount = total_amount + NEW.price,
           status = 'PENDING'
     WHERE order_id = NEW.order_id;
END$$

-- 3) Bill subtract: a test removed from an order decreases its total.
CREATE TRIGGER trg_ot_bill_sub
AFTER DELETE ON order_test
FOR EACH ROW
BEGIN
    UPDATE lab_order
       SET total_amount = total_amount - OLD.price
     WHERE order_id = OLD.order_id;
END$$

-- 4) Abnormal flag: when a result is entered, compare it with the
--    test's normal range and set LOW / NORMAL / HIGH.
CREATE TRIGGER trg_ot_flag
BEFORE UPDATE ON order_test
FOR EACH ROW
BEGIN
    DECLARE v_min DECIMAL(10,2);
    DECLARE v_max DECIMAL(10,2);

    -- price is locked: never allow it to change after booking
    SET NEW.price = OLD.price;

    IF NEW.result_value IS NULL THEN
        SET NEW.flag = NULL, NEW.result_at = NULL;
    ELSE
        SELECT normal_min, normal_max INTO v_min, v_max
          FROM test WHERE test_id = NEW.test_id;

        SET NEW.flag = CASE
            WHEN NEW.result_value < v_min THEN 'LOW'
            WHEN NEW.result_value > v_max THEN 'HIGH'
            ELSE 'NORMAL'
        END;

        IF OLD.result_value IS NULL OR OLD.result_value <> NEW.result_value THEN
            SET NEW.result_at = NOW();
        END IF;
    END IF;
END$$

-- 5) Auto-complete: when no test in the order is missing a result,
--    the order becomes COMPLETED (and back to PENDING if one is cleared).
CREATE TRIGGER trg_ot_autocomplete
AFTER UPDATE ON order_test
FOR EACH ROW
BEGIN
    DECLARE v_pending INT;

    SELECT COUNT(*) INTO v_pending
      FROM order_test
     WHERE order_id = NEW.order_id AND result_value IS NULL;

    UPDATE lab_order
       SET status = IF(v_pending = 0, 'COMPLETED', 'PENDING')
     WHERE order_id = NEW.order_id;
END$$

-- 6) No overpayment: total paid can never exceed the net bill.
CREATE TRIGGER trg_pay_no_overpay
BEFORE INSERT ON payment
FOR EACH ROW
BEGIN
    DECLARE v_net  DECIMAL(10,2);
    DECLARE v_paid DECIMAL(10,2);
    DECLARE v_msg  VARCHAR(200);

    SELECT net_amount INTO v_net FROM lab_order WHERE order_id = NEW.order_id;
    SELECT COALESCE(SUM(amount), 0) INTO v_paid FROM payment WHERE order_id = NEW.order_id;

    IF v_paid + NEW.amount > v_net THEN
        SET v_msg = CONCAT('Overpayment blocked: amount due is Rs ', v_net - v_paid);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
END$$

DELIMITER ;
-- =====================================================================
-- PathoLab - 03_views_routines.sql : 2 views, 1 function, 1 procedure
-- =====================================================================
USE patholab;

-- ---------------------------------------------------------------------
-- View 1: v_patient_report  (one row per test result; feeds the report)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_patient_report AS
SELECT  o.order_id,
        o.order_date,
        o.status                                    AS order_status,
        p.patient_id,
        p.name                                      AS patient_name,
        p.gender,
        TIMESTAMPDIFF(YEAR, p.dob, CURDATE())       AS age,
        p.phone,
        COALESCE(d.name, 'Self')                    AS doctor_name,
        t.code                                      AS test_code,
        t.name                                      AS test_name,
        t.category,
        t.sample_type,
        ot.result_value,
        t.unit,
        CONCAT(t.normal_min, ' - ', t.normal_max)   AS normal_range,
        ot.flag,
        ot.result_at
FROM lab_order o
JOIN patient    p  ON p.patient_id = o.patient_id
LEFT JOIN doctor d ON d.doctor_id  = o.doctor_id
JOIN order_test ot ON ot.order_id  = o.order_id
JOIN test       t  ON t.test_id    = ot.test_id;

-- ---------------------------------------------------------------------
-- View 2: v_order_summary  (bill + paid + due + payment state)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_order_summary AS
SELECT  o.order_id,
        o.order_date,
        o.status,
        p.patient_id,
        p.name                                  AS patient_name,
        p.phone,
        COALESCE(d.name, 'Self')                AS doctor_name,
        (SELECT COUNT(*) FROM order_test ot WHERE ot.order_id = o.order_id) AS test_count,
        o.total_amount,
        o.discount,
        o.net_amount,
        COALESCE(pay.paid, 0)                   AS paid,
        o.net_amount - COALESCE(pay.paid, 0)    AS due,
        CASE
            WHEN o.net_amount - COALESCE(pay.paid, 0) <= 0 THEN 'PAID'
            WHEN COALESCE(pay.paid, 0) > 0                 THEN 'PARTIAL'
            ELSE 'UNPAID'
        END                                     AS payment_state
FROM lab_order o
JOIN patient p   ON p.patient_id = o.patient_id
LEFT JOIN doctor d ON d.doctor_id = o.doctor_id
LEFT JOIN (SELECT order_id, SUM(amount) AS paid
             FROM payment GROUP BY order_id) pay
       ON pay.order_id = o.order_id;

DROP FUNCTION  IF EXISTS fn_order_due;
DROP PROCEDURE IF EXISTS sp_daily_revenue;

DELIMITER $$

-- ---------------------------------------------------------------------
-- Function: fn_order_due(order_id) -> amount still to be paid
-- ---------------------------------------------------------------------
CREATE FUNCTION fn_order_due(p_order_id INT)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v_net  DECIMAL(10,2);
    DECLARE v_paid DECIMAL(10,2);

    SELECT net_amount INTO v_net FROM lab_order WHERE order_id = p_order_id;
    SELECT COALESCE(SUM(amount), 0) INTO v_paid FROM payment WHERE order_id = p_order_id;

    RETURN COALESCE(v_net, 0) - v_paid;
END$$

-- ---------------------------------------------------------------------
-- Procedure: sp_daily_revenue(from, to)
--   orders, amount billed and amount collected for each day in range
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_daily_revenue(IN p_from DATE, IN p_to DATE)
BEGIN
    SELECT  d.day,
            COALESCE(b.orders, 0)    AS orders,
            COALESCE(b.billed, 0)    AS billed,
            COALESCE(c.collected, 0) AS collected
    FROM (
        SELECT DATE(order_date) AS day FROM lab_order
         WHERE DATE(order_date) BETWEEN p_from AND p_to
        UNION
        SELECT DATE(paid_at) FROM payment
         WHERE DATE(paid_at) BETWEEN p_from AND p_to
    ) d
    LEFT JOIN (SELECT DATE(order_date) AS day, COUNT(*) AS orders,
                      SUM(net_amount) AS billed
                 FROM lab_order GROUP BY DATE(order_date)) b ON b.day = d.day
    LEFT JOIN (SELECT DATE(paid_at) AS day, SUM(amount) AS collected
                 FROM payment GROUP BY DATE(paid_at)) c ON c.day = d.day
    ORDER BY d.day;
END$$

DELIMITER ;
-- =====================================================================
-- PathoLab - 04_seed.sql : demo data
-- Orders are inserted the normal way so the TRIGGERS compute bills,
-- flags and status. Dates are relative to today, so the dashboard
-- always shows recent activity.
-- =====================================================================
USE patholab;

-- ---------------- Doctors ----------------
INSERT INTO doctor (name, specialization, phone, clinic) VALUES
('Dr. Anil Sharma',   'General Physician', '9826011001', 'Sharma Clinic, Vijay Nagar'),
('Dr. Meera Joshi',   'Endocrinologist',   '9826011002', 'CHL Hospital'),
('Dr. Rakesh Verma',  'Cardiologist',      '9826011003', 'Bombay Hospital'),
('Dr. Sunita Patel',  'Gynecologist',      '9826011004', 'Patel Maternity Home'),
('Dr. Imran Khan',    'Nephrologist',      '9826011005', 'Apollo Rajshree');

-- ---------------- Test catalog ----------------
INSERT INTO test (code, name, category, price, unit, normal_min, normal_max, sample_type) VALUES
('HB',    'Hemoglobin',              'Hematology',   150.00, 'g/dL',       12.00,   17.00, 'Blood'),
('WBC',   'Total WBC Count',         'Hematology',   200.00, 'cells/uL',  4000.00, 11000.00, 'Blood'),
('PLT',   'Platelet Count',          'Hematology',   250.00, 'lakh/uL',     1.50,    4.50, 'Blood'),
('FBS',   'Fasting Blood Sugar',     'Biochemistry',  80.00, 'mg/dL',      70.00,  100.00, 'Blood'),
('PPBS',  'Post-Prandial Sugar',     'Biochemistry',  80.00, 'mg/dL',      70.00,  140.00, 'Blood'),
('HBA1C', 'HbA1c',                   'Biochemistry', 450.00, '%',           4.00,    5.70, 'Blood'),
('CHOL',  'Total Cholesterol',       'Lipid Profile',200.00, 'mg/dL',     125.00,  200.00, 'Blood'),
('TG',    'Triglycerides',           'Lipid Profile',250.00, 'mg/dL',      50.00,  150.00, 'Blood'),
('CREAT', 'Serum Creatinine',        'Kidney',       180.00, 'mg/dL',       0.60,    1.20, 'Blood'),
('UREA',  'Blood Urea',              'Kidney',       150.00, 'mg/dL',      15.00,   40.00, 'Blood'),
('TSH',   'TSH',                     'Thyroid',      350.00, 'uIU/mL',      0.40,    4.00, 'Blood'),
('VITD',  'Vitamin D (25-OH)',       'Vitamins',     900.00, 'ng/mL',      30.00,  100.00, 'Blood'),
('UPH',   'Urine pH',                'Urine',        100.00, 'pH',          4.50,    8.00, 'Urine');

-- ---------------- Patients ----------------
INSERT INTO patient (name, gender, dob, phone, email, address) VALUES
('Rahul Mehta',     'M', '1988-04-12', '9893000001', 'rahul.m@example.com',  'Palasia, Indore'),
('Priya Singh',     'F', '1995-09-23', '9893000002', 'priya.s@example.com',  'Vijay Nagar, Indore'),
('Suresh Yadav',    'M', '1962-01-05', '9893000003', NULL,                   'Rau, Indore'),
('Kavita Sharma',   'F', '1979-07-30', '9893000004', 'kavita@example.com',   'Rajendra Nagar, Indore'),
('Arjun Malviya',   'M', '2001-11-17', '9893000005', NULL,                   'Bhawarkua, Indore'),
('Neha Agrawal',    'F', '1990-02-14', '9893000006', 'neha.a@example.com',   'Sapna Sangeeta, Indore'),
('Mohd. Faizan',    'M', '1985-06-09', '9893000007', NULL,                   'Khajrana, Indore'),
('Ritu Choudhary',  'F', '1970-12-01', '9893000008', 'ritu.c@example.com',   'Annapurna, Indore'),
('Deepak Tiwari',   'M', '1955-03-21', '9893000009', NULL,                   'Mhow, Indore'),
('Sneha Jain',      'F', '1998-08-08', '9893000010', 'sneha.j@example.com',  'Sudama Nagar, Indore');

-- ---------------- Orders (bill totals come from triggers) ----------------
INSERT INTO lab_order (order_id, patient_id, doctor_id, order_date) VALUES
( 1, 1, 1, NOW() - INTERVAL 6 DAY - INTERVAL 3 HOUR),
( 2, 3, 2, NOW() - INTERVAL 6 DAY - INTERVAL 1 HOUR),
( 3, 2, 4, NOW() - INTERVAL 5 DAY - INTERVAL 4 HOUR),
( 4, 9, 5, NOW() - INTERVAL 5 DAY - INTERVAL 2 HOUR),
( 5, 4, 3, NOW() - INTERVAL 4 DAY - INTERVAL 5 HOUR),
( 6, 5, NULL, NOW() - INTERVAL 4 DAY - INTERVAL 1 HOUR),
( 7, 6, 2, NOW() - INTERVAL 3 DAY - INTERVAL 6 HOUR),
( 8, 7, 1, NOW() - INTERVAL 3 DAY - INTERVAL 2 HOUR),
( 9, 8, 3, NOW() - INTERVAL 2 DAY - INTERVAL 5 HOUR),
(10, 1, 2, NOW() - INTERVAL 2 DAY - INTERVAL 1 HOUR),
(11, 10, 4, NOW() - INTERVAL 1 DAY - INTERVAL 4 HOUR),
(12, 3, 5, NOW() - INTERVAL 1 DAY - INTERVAL 2 HOUR),
(13, 2, NULL, NOW() - INTERVAL 3 HOUR),
(14, 9, 1, NOW() - INTERVAL 1 HOUR);

-- tests per order (test_id refers to the catalog order above)
INSERT INTO order_test (order_id, test_id) VALUES
(1,1),(1,2),(1,4),
(2,4),(2,5),(2,6),
(3,1),(3,3),(3,11),
(4,9),(4,10),(4,13),
(5,7),(5,8),(5,4),
(6,1),(6,12),
(7,6),(7,4),(7,11),
(8,1),(8,2),(8,3),
(9,7),(9,8),(9,9),
(10,6),(10,5),
(11,11),(11,12),(11,1),
(12,9),(12,10),(12,6),
(13,4),(13,7),
(14,1),(14,9),(14,10);

-- ---------------- Results (flag + auto-complete triggers fire) ----------------
-- order 1
UPDATE order_test SET result_value = 14.20   WHERE order_id = 1 AND test_id = 1;
UPDATE order_test SET result_value = 7800.00 WHERE order_id = 1 AND test_id = 2;
UPDATE order_test SET result_value = 112.00  WHERE order_id = 1 AND test_id = 4;
-- order 2 (diabetic)
UPDATE order_test SET result_value = 168.00  WHERE order_id = 2 AND test_id = 4;
UPDATE order_test SET result_value = 245.00  WHERE order_id = 2 AND test_id = 5;
UPDATE order_test SET result_value = 8.10    WHERE order_id = 2 AND test_id = 6;
-- order 3
UPDATE order_test SET result_value = 10.40   WHERE order_id = 3 AND test_id = 1;
UPDATE order_test SET result_value = 2.60    WHERE order_id = 3 AND test_id = 3;
UPDATE order_test SET result_value = 5.80    WHERE order_id = 3 AND test_id = 11;
-- order 4 (kidney)
UPDATE order_test SET result_value = 2.10    WHERE order_id = 4 AND test_id = 9;
UPDATE order_test SET result_value = 62.00   WHERE order_id = 4 AND test_id = 10;
UPDATE order_test SET result_value = 6.00    WHERE order_id = 4 AND test_id = 13;
-- order 5 (lipid)
UPDATE order_test SET result_value = 236.00  WHERE order_id = 5 AND test_id = 7;
UPDATE order_test SET result_value = 190.00  WHERE order_id = 5 AND test_id = 8;
UPDATE order_test SET result_value = 94.00   WHERE order_id = 5 AND test_id = 4;
-- order 6
UPDATE order_test SET result_value = 15.10   WHERE order_id = 6 AND test_id = 1;
UPDATE order_test SET result_value = 18.50   WHERE order_id = 6 AND test_id = 12;
-- order 7
UPDATE order_test SET result_value = 5.40    WHERE order_id = 7 AND test_id = 6;
UPDATE order_test SET result_value = 88.00   WHERE order_id = 7 AND test_id = 4;
UPDATE order_test SET result_value = 2.20    WHERE order_id = 7 AND test_id = 11;
-- order 8
UPDATE order_test SET result_value = 13.60   WHERE order_id = 8 AND test_id = 1;
UPDATE order_test SET result_value = 12400.00 WHERE order_id = 8 AND test_id = 2;
UPDATE order_test SET result_value = 1.20    WHERE order_id = 8 AND test_id = 3;
-- order 9
UPDATE order_test SET result_value = 182.00  WHERE order_id = 9 AND test_id = 7;
UPDATE order_test SET result_value = 140.00  WHERE order_id = 9 AND test_id = 8;
UPDATE order_test SET result_value = 0.90    WHERE order_id = 9 AND test_id = 9;
-- order 10
UPDATE order_test SET result_value = 6.20    WHERE order_id = 10 AND test_id = 6;
UPDATE order_test SET result_value = 156.00  WHERE order_id = 10 AND test_id = 5;
-- order 11: partly entered (stays PENDING)
UPDATE order_test SET result_value = 3.10    WHERE order_id = 11 AND test_id = 11;
-- order 12: partly entered (stays PENDING)
UPDATE order_test SET result_value = 1.60    WHERE order_id = 12 AND test_id = 9;
-- orders 13, 14: no results yet (PENDING)

-- ---------------- Discounts (after tests, so CHECK discount <= total holds) ----------------
UPDATE lab_order SET discount = 50  WHERE order_id IN (2, 9);
UPDATE lab_order SET discount = 100 WHERE order_id = 11;

-- ---------------- Payments (overpay trigger checks each one) ----------------
INSERT INTO payment (order_id, amount, mode, paid_at)
SELECT order_id, net_amount, 'UPI', order_date + INTERVAL 10 MINUTE
  FROM lab_order WHERE order_id IN (1,2,3,4,5,7,8,9);

INSERT INTO payment (order_id, amount, mode, paid_at) VALUES
(6,  500.00, 'CASH', NOW() - INTERVAL 4 DAY),     -- partial
(10, 300.00, 'CARD', NOW() - INTERVAL 2 DAY),     -- partial
(11, 1300.00,'UPI',  NOW() - INTERVAL 1 DAY),     -- full (1400 - 100)
(12, 200.00, 'CASH', NOW() - INTERVAL 1 DAY);     -- partial
-- orders 13, 14: unpaid

-- =====================================================================
-- PathoLab - 05_phase2.sql : Phase 2 (P1) objects
-- Adds login, audit log, age/gender reference ranges and report
-- verification. It only ADDS to the database: no existing row is lost.
-- =====================================================================
USE patholab;

DROP TRIGGER IF EXISTS trg_audit_order_ins;
DROP TRIGGER IF EXISTS trg_audit_order_upd;
DROP TRIGGER IF EXISTS trg_audit_order_del;
DROP TRIGGER IF EXISTS trg_audit_result_ins;
DROP TRIGGER IF EXISTS trg_audit_result_upd;
DROP TRIGGER IF EXISTS trg_audit_result_del;
DROP TRIGGER IF EXISTS trg_audit_payment_ins;
DROP TRIGGER IF EXISTS trg_audit_payment_upd;
DROP TRIGGER IF EXISTS trg_audit_payment_del;
DROP TRIGGER IF EXISTS trg_order_verify_code;
DROP TRIGGER IF EXISTS trg_ot_flag;

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS app_user (
    user_id       INT AUTO_INCREMENT PRIMARY KEY,
    username      VARCHAR(50)  NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    full_name     VARCHAR(100) NOT NULL,
    role          ENUM('ADMIN','RECEPTIONIST','TECHNICIAN') NOT NULL,
    created_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_app_user UNIQUE (username)
);

CREATE TABLE IF NOT EXISTS audit_log (
    audit_id   BIGINT AUTO_INCREMENT PRIMARY KEY,
    table_name VARCHAR(30) NOT NULL,
    action     ENUM('INSERT','UPDATE','DELETE') NOT NULL,
    row_id     INT NOT NULL,
    old_values JSON NULL,
    new_values JSON NULL,
    changed_by VARCHAR(100) NOT NULL,
    changed_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS test_range (
    range_id   INT AUTO_INCREMENT PRIMARY KEY,
    test_id    INT NOT NULL,
    gender     ENUM('M','F','A') NOT NULL DEFAULT 'A',
    age_min    INT NOT NULL DEFAULT 0,
    age_max    INT NOT NULL DEFAULT 150,
    normal_min DECIMAL(10,2) NOT NULL,
    normal_max DECIMAL(10,2) NOT NULL,
    CONSTRAINT uq_test_range UNIQUE (test_id, gender, age_min),
    CONSTRAINT fk_range_test FOREIGN KEY (test_id)
        REFERENCES test(test_id) ON DELETE CASCADE,
    CONSTRAINT chk_range_age CHECK (age_min >= 0 AND age_min <= age_max),
    CONSTRAINT chk_range_val CHECK (normal_min <= normal_max)
);

-- ---------------------------------------------------------------------
-- New columns (added only if they are missing)
--   order_test.ref_min / ref_max : the range actually used for the flag
--   lab_order.verify_code        : random code printed on the report
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_add_phase2_columns;

DELIMITER $$

CREATE PROCEDURE sp_add_phase2_columns()
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE()
                   AND TABLE_NAME = 'order_test' AND COLUMN_NAME = 'ref_min') THEN
        ALTER TABLE order_test ADD COLUMN ref_min DECIMAL(10,2) NULL,
                               ADD COLUMN ref_max DECIMAL(10,2) NULL;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE()
                   AND TABLE_NAME = 'lab_order' AND COLUMN_NAME = 'verify_code') THEN
        ALTER TABLE lab_order ADD COLUMN verify_code CHAR(32) NULL,
                              ADD CONSTRAINT uq_order_verify UNIQUE (verify_code);
    END IF;
END$$

DELIMITER ;

CALL sp_add_phase2_columns();
DROP PROCEDURE sp_add_phase2_columns;

-- Old results were flagged with the test's default range, so record that
UPDATE order_test ot JOIN test t ON t.test_id = ot.test_id
   SET ot.ref_min = t.normal_min, ot.ref_max = t.normal_max
 WHERE ot.result_value IS NOT NULL AND ot.ref_min IS NULL;

UPDATE lab_order SET verify_code = LOWER(HEX(RANDOM_BYTES(16))) WHERE verify_code IS NULL;

-- ---------------------------------------------------------------------
-- Reference range lookup: gender-specific beats 'A' (any), then the
-- narrowest age band; with no match the test's default range is used.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS fn_ref_min;
DROP FUNCTION IF EXISTS fn_ref_max;

DELIMITER $$

CREATE FUNCTION fn_ref_min(p_test INT, p_patient INT, p_on DATE)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v DECIMAL(10,2);
    SET v = (SELECT r.normal_min FROM test_range r JOIN patient p ON p.patient_id = p_patient
              WHERE r.test_id = p_test AND (r.gender = 'A' OR r.gender = CONCAT(p.gender))
                AND TIMESTAMPDIFF(YEAR, p.dob, p_on) BETWEEN r.age_min AND r.age_max
              ORDER BY (r.gender = 'A'), (r.age_max - r.age_min) LIMIT 1);
    RETURN COALESCE(v, (SELECT normal_min FROM test WHERE test_id = p_test));
END$$

CREATE FUNCTION fn_ref_max(p_test INT, p_patient INT, p_on DATE)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v DECIMAL(10,2);
    SET v = (SELECT r.normal_max FROM test_range r JOIN patient p ON p.patient_id = p_patient
              WHERE r.test_id = p_test AND (r.gender = 'A' OR r.gender = CONCAT(p.gender))
                AND TIMESTAMPDIFF(YEAR, p.dob, p_on) BETWEEN r.age_min AND r.age_max
              ORDER BY (r.gender = 'A'), (r.age_max - r.age_min) LIMIT 1);
    RETURN COALESCE(v, (SELECT normal_max FROM test WHERE test_id = p_test));
END$$

-- ---------------------------------------------------------------------
-- Flag trigger (replaces the Phase 1 version): uses the patient's range.
-- A result that has not changed keeps its original flag and range.
-- ---------------------------------------------------------------------
CREATE TRIGGER trg_ot_flag
BEFORE UPDATE ON order_test
FOR EACH ROW
BEGIN
    DECLARE v_patient INT;
    DECLARE v_date DATE;

    SET NEW.price = OLD.price;

    IF NEW.result_value IS NULL THEN
        SET NEW.flag = NULL, NEW.result_at = NULL, NEW.ref_min = NULL, NEW.ref_max = NULL;
    ELSEIF OLD.result_value <=> NEW.result_value THEN
        SET NEW.flag = OLD.flag, NEW.result_at = OLD.result_at;
        SET NEW.ref_min = COALESCE(OLD.ref_min, NEW.ref_min), NEW.ref_max = COALESCE(OLD.ref_max, NEW.ref_max);
    ELSE
        SELECT patient_id, DATE(order_date) INTO v_patient, v_date
          FROM lab_order WHERE order_id = NEW.order_id;

        SET NEW.ref_min = fn_ref_min(NEW.test_id, v_patient, v_date);
        SET NEW.ref_max = fn_ref_max(NEW.test_id, v_patient, v_date);
        SET NEW.flag = CASE
            WHEN NEW.result_value < NEW.ref_min THEN 'LOW'
            WHEN NEW.result_value > NEW.ref_max THEN 'HIGH'
            ELSE 'NORMAL'
        END;
        SET NEW.result_at = NOW();
    END IF;
END$$

CREATE TRIGGER trg_order_verify_code
BEFORE INSERT ON lab_order
FOR EACH ROW
BEGIN
    SET NEW.verify_code = LOWER(HEX(RANDOM_BYTES(16)));
END$$

DELIMITER ;

-- ---------------------------------------------------------------------
-- Report view now shows the range that applies to this patient
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_patient_report AS
SELECT  o.order_id,
        o.order_date,
        o.status                                    AS order_status,
        p.patient_id,
        p.name                                      AS patient_name,
        p.gender,
        TIMESTAMPDIFF(YEAR, p.dob, CURDATE())       AS age,
        p.phone,
        COALESCE(d.name, 'Self')                    AS doctor_name,
        t.code                                      AS test_code,
        t.name                                      AS test_name,
        t.category,
        t.sample_type,
        ot.result_value,
        t.unit,
        CONCAT(COALESCE(ot.ref_min, fn_ref_min(t.test_id, p.patient_id, DATE(o.order_date))), ' - ',
               COALESCE(ot.ref_max, fn_ref_max(t.test_id, p.patient_id, DATE(o.order_date)))) AS normal_range,
        ot.flag,
        ot.result_at
FROM lab_order o
JOIN patient    p  ON p.patient_id = o.patient_id
LEFT JOIN doctor d ON d.doctor_id  = o.doctor_id
JOIN order_test ot ON ot.order_id  = o.order_id
JOIN test       t  ON t.test_id    = ot.test_id;

-- ---------------------------------------------------------------------
-- Starting reference ranges (adjust them on the test's edit page)
-- ---------------------------------------------------------------------
INSERT IGNORE INTO test_range (test_id, gender, age_min, age_max, normal_min, normal_max)
SELECT t.test_id, r.gender, r.age_min, r.age_max, r.lo, r.hi
  FROM test t
  JOIN (SELECT 'HB' AS code, 'M' AS gender, 13 AS age_min, 150 AS age_max, 13.00 AS lo, 17.00 AS hi
        UNION ALL SELECT 'HB',    'F', 13, 150, 12.00, 15.50
        UNION ALL SELECT 'HB',    'A',  0,  12, 11.00, 15.50
        UNION ALL SELECT 'CREAT', 'M', 13, 150,  0.70,  1.30
        UNION ALL SELECT 'CREAT', 'F', 13, 150,  0.60,  1.10
        UNION ALL SELECT 'CREAT', 'A',  0,  12,  0.30,  0.70) r
    ON r.code = t.code;

-- ---------------------------------------------------------------------
-- Starting logins (change these passwords after the first sign-in)
--   admin / admin123, reception / reception123, tech / tech123
-- ---------------------------------------------------------------------
INSERT IGNORE INTO app_user (username, password_hash, full_name, role) VALUES
('admin',     'scrypt:32768:8:1$syiLKReivdT9MQzy$98daf23b38f2de317206a9ea1345bcc9da5e3c053106cf213e1dbbc5cc92a660c67e5308ab41e80e9b5d829ec52b79ae954e1e3c43a9c609b82fe42c31e1a2bd',     'Lab Owner',      'ADMIN'),
('reception', 'scrypt:32768:8:1$vYm5c1Cy12brG4ih$f1092678bfa5324224b9ed63a62197705592db2b1a9d525b11ce85db27b14e7b0d3d51ca1bf873b07c532a05d944e1e9e39a593665ef48bfd4475724dee25baf', 'Front Desk',     'RECEPTIONIST'),
('tech',      'scrypt:32768:8:1$NJ0RLeY4LDmIup1T$1b6c531b721b46c50d1b96b21ab703506db1e1c2739065a837905c071483a2ea1973a2c516a33a08f8c71e8d7736e05796221a0b192277edbc06a60411c1ef48',      'Lab Technician', 'TECHNICIAN');

-- ---------------------------------------------------------------------
-- Audit triggers. @app_user is set by the app for each connection; a
-- change made directly in Workbench is recorded with the MySQL user.
-- ON DELETE CASCADE does not fire triggers, so deleting an order logs
-- its tests and payments from the order's BEFORE DELETE trigger.
-- ---------------------------------------------------------------------
DELIMITER $$

CREATE TRIGGER trg_audit_order_ins
AFTER INSERT ON lab_order
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, new_values, changed_by)
    VALUES ('lab_order', 'INSERT', NEW.order_id,
            JSON_OBJECT('patient_id', NEW.patient_id, 'doctor_id', NEW.doctor_id, 'status', NEW.status,
                        'total', NEW.total_amount, 'discount', NEW.discount),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_audit_order_upd
AFTER UPDATE ON lab_order
FOR EACH ROW
BEGIN
    IF NOT (OLD.patient_id <=> NEW.patient_id AND OLD.doctor_id <=> NEW.doctor_id AND OLD.status <=> NEW.status
            AND OLD.total_amount <=> NEW.total_amount AND OLD.discount <=> NEW.discount) THEN
        INSERT INTO audit_log (table_name, action, row_id, old_values, new_values, changed_by)
        VALUES ('lab_order', 'UPDATE', NEW.order_id,
                JSON_OBJECT('patient_id', OLD.patient_id, 'doctor_id', OLD.doctor_id, 'status', OLD.status,
                            'total', OLD.total_amount, 'discount', OLD.discount),
                JSON_OBJECT('patient_id', NEW.patient_id, 'doctor_id', NEW.doctor_id, 'status', NEW.status,
                            'total', NEW.total_amount, 'discount', NEW.discount),
                COALESCE(@app_user, USER()));
    END IF;
END$$

CREATE TRIGGER trg_audit_order_del
BEFORE DELETE ON lab_order
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, old_values, changed_by)
    SELECT 'order_test', 'DELETE', order_test_id,
           JSON_OBJECT('order_id', order_id, 'test_id', test_id, 'price', price, 'result', result_value, 'flag', flag),
           COALESCE(@app_user, USER())
      FROM order_test WHERE order_id = OLD.order_id;

    INSERT INTO audit_log (table_name, action, row_id, old_values, changed_by)
    SELECT 'payment', 'DELETE', payment_id,
           JSON_OBJECT('order_id', order_id, 'amount', amount, 'mode', mode),
           COALESCE(@app_user, USER())
      FROM payment WHERE order_id = OLD.order_id;

    INSERT INTO audit_log (table_name, action, row_id, old_values, changed_by)
    VALUES ('lab_order', 'DELETE', OLD.order_id,
            JSON_OBJECT('patient_id', OLD.patient_id, 'doctor_id', OLD.doctor_id, 'status', OLD.status,
                        'total', OLD.total_amount, 'discount', OLD.discount),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_audit_result_ins
AFTER INSERT ON order_test
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, new_values, changed_by)
    VALUES ('order_test', 'INSERT', NEW.order_test_id,
            JSON_OBJECT('order_id', NEW.order_id, 'test_id', NEW.test_id, 'price', NEW.price),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_audit_result_upd
AFTER UPDATE ON order_test
FOR EACH ROW
BEGIN
    IF NOT (OLD.result_value <=> NEW.result_value AND OLD.test_id <=> NEW.test_id) THEN
        INSERT INTO audit_log (table_name, action, row_id, old_values, new_values, changed_by)
        VALUES ('order_test', 'UPDATE', NEW.order_test_id,
                JSON_OBJECT('order_id', OLD.order_id, 'test_id', OLD.test_id, 'result', OLD.result_value, 'flag', OLD.flag),
                JSON_OBJECT('order_id', NEW.order_id, 'test_id', NEW.test_id, 'result', NEW.result_value, 'flag', NEW.flag),
                COALESCE(@app_user, USER()));
    END IF;
END$$

CREATE TRIGGER trg_audit_result_del
AFTER DELETE ON order_test
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, old_values, changed_by)
    VALUES ('order_test', 'DELETE', OLD.order_test_id,
            JSON_OBJECT('order_id', OLD.order_id, 'test_id', OLD.test_id, 'price', OLD.price,
                        'result', OLD.result_value, 'flag', OLD.flag),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_audit_payment_ins
AFTER INSERT ON payment
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, new_values, changed_by)
    VALUES ('payment', 'INSERT', NEW.payment_id,
            JSON_OBJECT('order_id', NEW.order_id, 'amount', NEW.amount, 'mode', NEW.mode),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_audit_payment_upd
AFTER UPDATE ON payment
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, old_values, new_values, changed_by)
    VALUES ('payment', 'UPDATE', NEW.payment_id,
            JSON_OBJECT('order_id', OLD.order_id, 'amount', OLD.amount, 'mode', OLD.mode),
            JSON_OBJECT('order_id', NEW.order_id, 'amount', NEW.amount, 'mode', NEW.mode),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_audit_payment_del
AFTER DELETE ON payment
FOR EACH ROW
BEGIN
    INSERT INTO audit_log (table_name, action, row_id, old_values, changed_by)
    VALUES ('payment', 'DELETE', OLD.payment_id,
            JSON_OBJECT('order_id', OLD.order_id, 'amount', OLD.amount, 'mode', OLD.mode),
            COALESCE(@app_user, USER()));
END$$

DELIMITER ;

-- =====================================================================
-- PathoLab - 06_indexes.sql : indexes that keep lists and reports fast
-- as the data grows. Safe on an existing database (adds indexes only).
-- =====================================================================
USE patholab;

-- Orders list filtered by status, and the pending-reports query
CREATE INDEX idx_order_status_date  ON lab_order(status, order_date);
-- One patient's order history, newest first
CREATE INDEX idx_order_patient_date ON lab_order(patient_id, order_date);
-- Total paid per order, read from the index alone
CREATE INDEX idx_pay_order_amount   ON payment(order_id, amount);
-- Counting abnormal (LOW / HIGH) results
CREATE INDEX idx_ot_flag            ON order_test(flag);
-- Audit log filtered by table, newest first
CREATE INDEX idx_audit_table        ON audit_log(table_name, audit_id);
