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
