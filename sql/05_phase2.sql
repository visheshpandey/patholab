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
