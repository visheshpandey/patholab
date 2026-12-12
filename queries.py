"""The 5 analytic queries. The SQL text is shown on the Analytics page."""

ANALYTIC_QUERIES = [
    {
        "key": "revenue_per_day",
        "title": "1. Revenue collected per day",
        "sql": """SELECT DATE(paid_at)         AS day,
       COUNT(*)              AS payments,
       SUM(amount)           AS collected,
       SUM(mode = 'CASH')    AS cash_count,
       SUM(mode = 'UPI')     AS upi_count,
       SUM(mode = 'CARD')    AS card_count
FROM payment
GROUP BY DATE(paid_at)
ORDER BY day DESC;""",
    },
    {
        "key": "top_tests",
        "title": "2. Top 5 tests by bookings",
        "sql": """SELECT t.code, t.name, t.category,
       COUNT(ot.order_test_id) AS times_booked,
       SUM(ot.price)           AS revenue
FROM test t
JOIN order_test ot ON ot.test_id = t.test_id
GROUP BY t.test_id, t.code, t.name, t.category
ORDER BY times_booked DESC, revenue DESC
LIMIT 5;""",
    },
    {
        "key": "tests_per_doctor",
        "title": "3. Tests referred per doctor",
        "sql": """SELECT d.name AS doctor, d.specialization,
       COUNT(DISTINCT o.order_id) AS orders,
       COUNT(ot.order_test_id)    AS tests_referred,
       COALESCE(SUM(ot.price), 0) AS business
FROM doctor d
LEFT JOIN lab_order  o  ON o.doctor_id = d.doctor_id
LEFT JOIN order_test ot ON ot.order_id = o.order_id
GROUP BY d.doctor_id, d.name, d.specialization
ORDER BY tests_referred DESC, d.doctor_id;""",
    },
    {
        "key": "pending_reports",
        "title": "4. Pending reports (results still missing)",
        "sql": """SELECT o.order_id, p.name AS patient, p.phone,
       SUM(ot.result_value IS NULL)                 AS tests_pending,
       COUNT(*)                                     AS tests_total,
       TIMESTAMPDIFF(HOUR, o.order_date, NOW())     AS age_hours
FROM lab_order o
JOIN patient    p  ON p.patient_id = o.patient_id
JOIN order_test ot ON ot.order_id  = o.order_id
WHERE o.status = 'PENDING'
GROUP BY o.order_id, p.name, p.phone, o.order_date
ORDER BY age_hours DESC, o.order_id;""",
    },
    {
        "key": "unpaid_bills",
        "title": "5. Unpaid and partly paid bills",
        "sql": """SELECT order_id, patient_name, phone, net_amount, paid, due,
       payment_state, DATE(order_date) AS order_day
FROM v_order_summary
WHERE due > 0
ORDER BY due DESC, order_id;""",
    },
]

# SQL used to list the database objects on the Analytics page
DB_OBJECTS_SQL = """SELECT TRIGGER_NAME AS name, 'TRIGGER' AS type,
       CONCAT(ACTION_TIMING, ' ', EVENT_MANIPULATION, ' ON ', EVENT_OBJECT_TABLE) AS detail
FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE()
UNION ALL
SELECT TABLE_NAME, 'VIEW', 'view'
FROM information_schema.VIEWS WHERE TABLE_SCHEMA = DATABASE()
UNION ALL
SELECT ROUTINE_NAME, ROUTINE_TYPE, DTD_IDENTIFIER
FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE()
ORDER BY type, name;"""
