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
