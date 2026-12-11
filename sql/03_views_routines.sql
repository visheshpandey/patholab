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
