-- db-stress-suite: seed data. Every table goes well over 100k rows.
-- Run once after 01-schema.sql:  mysql -u root < sql/02-seed.sql
-- Change the row counts in the commented limits if you need more.

USE stressdb;
SET SESSION cte_max_recursion_depth = 4000000;
SET SESSION sql_mode = 'STRICT_TRANS_TABLES,NO_ENGINE_SUBSTITUTION';

-- 200 agents ---------------------------------------------------------------
INSERT INTO t_agents (id, name, team, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 200)
SELECT n, CONCAT('Agent ', n),
       ELT(1 + FLOOR(RAND() * 3), 'support', 'billing', 'platform'),
       NOW() - INTERVAL FLOOR(RAND() * 730) DAY
FROM seq;

-- 250,000 tickets ---------------------------------------------------------
INSERT INTO t_tickets (subject, body, status, priority, requester_id, assignee_id, tags, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 250000)
SELECT CONCAT(ELT(1 + FLOOR(RAND() * 6), 'Login', 'Billing', 'Export', 'API', 'Refund', 'Setup'),
              ' issue #', n),
       CONCAT('Reported by user ', 1 + FLOOR(RAND() * 100000),
              ': ', ELT(1 + FLOOR(RAND() * 4), 'cannot sign in', 'invoice looks wrong',
                        'export is slow', 'api returns 500')),
       ELT(1 + FLOOR(RAND() * 4), 'new', 'open', 'pending', 'closed'),
       1 + FLOOR(RAND() * 4),
       1 + FLOOR(RAND() * 100000),
       1 + FLOOR(RAND() * 200),
       JSON_OBJECT('source', ELT(1 + FLOOR(RAND() * 3), 'email', 'web', 'phone'),
                   'tags', JSON_ARRAY('eu', ELT(1 + FLOOR(RAND() * 2), 'vip', 'basic'))),
       NOW() - INTERVAL FLOOR(RAND() * 365) DAY
FROM seq;

UPDATE t_tickets SET closed_at = created_at + INTERVAL FLOOR(RAND() * 120) HOUR
WHERE status = 'closed';

-- 400,000 ticket events ---------------------------------------------------
INSERT INTO t_ticket_events (ticket_id, actor_id, kind, body, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 400000)
SELECT 1 + FLOOR(RAND() * 249999),
       1 + FLOOR(RAND() * 200),
       ELT(1 + FLOOR(RAND() * 4), 'comment', 'status', 'assign', 'sla'),
       CONCAT('event ', n, ' ', MD5(n)),
       NOW() - INTERVAL FLOOR(RAND() * 180) DAY
FROM seq;

-- 250,000 payments with JSON payload --------------------------------------
INSERT INTO p_payments (idempotency_key, account_id, amount, currency, status, payload, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 250000)
SELECT UUID(), 1 + FLOOR(RAND() * 100000),
       ROUND(1 + RAND() * 5000, 4),
       ELT(1 + FLOOR(RAND() * 3), 'EUR', 'USD', 'GBP'),
       ELT(1 + FLOOR(RAND() * 5), 'pending', 'authorized', 'captured', 'refunded', 'failed'),
       JSON_OBJECT(
         'method', ELT(1 + FLOOR(RAND() * 3), 'card', 'sepa', 'wallet'),
         'card', JSON_OBJECT('network', ELT(1 + FLOOR(RAND() * 4), 'visa', 'mastercard', 'amex', 'discover'),
                             'last4', LPAD(FLOOR(RAND() * 10000), 4, '0'),
                             'auth', JSON_OBJECT('cvv_checked', TRUE,
                                                 '3ds', ELT(1 + FLOOR(RAND() * 2), 'y', 'n'))),
         'splits', JSON_ARRAY(JSON_OBJECT('currency', 'EUR', 'amount', 10.00),
                              JSON_OBJECT('currency', 'USD', 'amount', 3.50)),
         'tags', JSON_ARRAY('eu', ELT(1 + FLOOR(RAND() * 2), 'retry', 'first')),
         'metadata', JSON_OBJECT('ip', CONCAT('10.0.0.', 1 + FLOOR(RAND() * 250)),
                                 'attempt', 1 + FLOOR(RAND() * 3))),
       NOW() - INTERVAL FLOOR(RAND() * 365) DAY
FROM seq;

-- 500,000 ledger rows (two per payment at most) ---------------------------
INSERT INTO p_ledger (payment_id, entry, amount, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 500000)
SELECT 1 + FLOOR(RAND() * 249999),
       ELT(1 + FLOOR(RAND() * 2), 'debit', 'credit'),
       ROUND(1 + RAND() * 5000, 4),
       NOW() - INTERVAL FLOOR(RAND() * 365) DAY
FROM seq;

INSERT INTO p_refunds (payment_id, amount, reason, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 5000)
SELECT p.id, ROUND(p.amount / 2, 4),
       ELT(1 + FLOOR(RAND() * 3), 'customer request', 'duplicate charge', 'fraud'),
       NOW() - INTERVAL FLOOR(RAND() * 90) DAY
FROM seq
JOIN p_payments p ON p.id = 1 + FLOOR(RAND() * 249999)
WHERE p.status IN ('captured', 'refunded');

-- 500,000 log lines over the last 30 days --------------------------------
INSERT INTO l_events (created_at, level, service, trace_id, message, ctx)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 500000)
SELECT NOW(3) - INTERVAL FLOOR(RAND() * 43200) MINUTE,
       ELT(1 + FLOOR(RAND() * 5), 'DEBUG', 'INFO', 'INFO', 'WARN', 'ERROR'),
       ELT(1 + FLOOR(RAND() * 4), 'api', 'checkout', 'worker', 'auth'),
       MD5(n),
       CONCAT('request ', n, ' finished in ', FLOOR(RAND() * 900), ' ms'),
       JSON_OBJECT('path', ELT(1 + FLOOR(RAND() * 4), '/pay', '/tickets', '/export', '/login'),
                   'status', ELT(1 + FLOOR(RAND() * 4), 200, 200, 404, 500),
                   'ms', FLOOR(RAND() * 900))
FROM seq;

-- DWH: 1,096 days, 100,000 customers, 20,000 products, 8 channels ---------
INSERT INTO d_date (date_key, full_date, year, quarter, month, day, is_weekend)
WITH RECURSIVE seq(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM seq WHERE n < 1095)
SELECT CAST(DATE_FORMAT(DATE_ADD('2024-01-01', INTERVAL n DAY), '%Y%m%d') AS UNSIGNED),
       DATE_ADD('2024-01-01', INTERVAL n DAY),
       YEAR(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       QUARTER(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       MONTH(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       DAY(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       DAYOFWEEK(DATE_ADD('2024-01-01', INTERVAL n DAY)) IN (1, 7)
FROM seq;

INSERT INTO d_customer (customer_key, name, segment, country, signup_date)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 100000)
SELECT n, CONCAT('Customer ', n),
       ELT(1 + FLOOR(RAND() * 3), 'retail', 'smb', 'enterprise'),
       ELT(1 + FLOOR(RAND() * 5), 'DE', 'FR', 'US', 'GB', 'AE'),
       DATE_SUB(CURDATE(), INTERVAL FLOOR(RAND() * 1500) DAY)
FROM seq;

INSERT INTO d_product (product_key, sku, name, category, list_price)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 20000)
SELECT n, CONCAT('SKU-', LPAD(n, 6, '0')), CONCAT('Product ', n),
       ELT(1 + FLOOR(RAND() * 6), 'hardware', 'software', 'service', 'license', 'training', 'support'),
       ROUND(10 + RAND() * 990, 2)
FROM seq;

INSERT IGNORE INTO d_channel (channel_key, name) VALUES
 (1,'web'),(2,'mobile'),(3,'partner'),(4,'store'),
 (5,'phone'),(6,'api'),(7,'marketplace'),(8,'other');

-- 600,000 fact rows ------------------------------------------------------
INSERT INTO f_sales (date_key, customer_key, product_key, channel_key, qty, amount, discount, cost, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 600000)
SELECT CAST(DATE_FORMAT(DATE_ADD('2024-01-01', INTERVAL FLOOR(RAND() * 1095) DAY), '%Y%m%d') AS UNSIGNED),
       1 + FLOOR(RAND() * 99999),
       1 + FLOOR(RAND() * 19999),
       1 + FLOOR(RAND() * 8),
       1 + FLOOR(RAND() * 5),
       ROUND(10 + RAND() * 2000, 2),
       ROUND(RAND() * 20, 2),
       ROUND(5 + RAND() * 1500, 2),
       NOW() - INTERVAL FLOOR(RAND() * 700) DAY
FROM seq;

ANALYZE TABLE t_tickets, t_ticket_events, p_payments, p_ledger, l_events,
              d_customer, d_product, f_sales;

SELECT 't_tickets' AS tbl, COUNT(*) AS rows_ FROM t_tickets
UNION ALL SELECT 't_ticket_events', COUNT(*) FROM t_ticket_events
UNION ALL SELECT 'p_payments', COUNT(*) FROM p_payments
UNION ALL SELECT 'p_ledger', COUNT(*) FROM p_ledger
UNION ALL SELECT 'p_refunds', COUNT(*) FROM p_refunds
UNION ALL SELECT 'l_events', COUNT(*) FROM l_events
UNION ALL SELECT 'd_customer', COUNT(*) FROM d_customer
UNION ALL SELECT 'd_product', COUNT(*) FROM d_product
UNION ALL SELECT 'f_sales', COUNT(*) FROM f_sales;
