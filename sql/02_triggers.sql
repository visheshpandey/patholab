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
