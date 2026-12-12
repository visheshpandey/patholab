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
