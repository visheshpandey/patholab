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
