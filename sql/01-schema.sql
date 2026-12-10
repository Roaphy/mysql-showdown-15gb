-- db-stress-suite: tables for MySQL 8.0/8.4 and Percona Server 8.4.
--
-- Tables only. Secondary keys, foreign keys, CHECKs and FULLTEXT are created by
-- 01-indexes.sql after the bulk load: building an index over a 10 GB load once
-- is much faster than maintaining it row by row. For MariaDB use
-- 01-schema-mariadb.sql (MariaDB has no JSON type).

CREATE DATABASE IF NOT EXISTS stressdb
  DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE stressdb;

CREATE TABLE IF NOT EXISTS t_agents (
  id          INT UNSIGNED NOT NULL PRIMARY KEY,
  name        VARCHAR(64)  NOT NULL,
  team        ENUM('support','billing','platform') NOT NULL,
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS t_tickets (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  subject       VARCHAR(200) NOT NULL,
  body          TEXT,
  status        ENUM('new','open','pending','closed') NOT NULL DEFAULT 'new',
  priority      TINYINT UNSIGNED NOT NULL DEFAULT 3,
  requester_id  INT UNSIGNED NOT NULL,
  assignee_id   INT UNSIGNED NULL,
  tags          JSON NULL,
  created_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  closed_at     DATETIME NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS t_ticket_events (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  ticket_id   BIGINT UNSIGNED NOT NULL,
  actor_id    INT UNSIGNED NOT NULL,
  kind        ENUM('comment','status','assign','sla') NOT NULL,
  body        VARCHAR(1000),
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS p_payments (
  id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  idempotency_key  CHAR(36) NOT NULL,
  account_id       INT UNSIGNED NOT NULL,
  amount           DECIMAL(18,4) NOT NULL,
  currency         CHAR(3) NOT NULL,
  status           ENUM('pending','authorized','captured','refunded','failed') NOT NULL DEFAULT 'pending',
  version          INT UNSIGNED NOT NULL DEFAULT 1,
  payload          JSON NOT NULL,
  card_network     VARCHAR(16)
                   GENERATED ALWAYS AS (payload->>'$.card.network') STORED,
  created_at       DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at       DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS p_ledger (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  payment_id  BIGINT UNSIGNED NOT NULL,
  entry       ENUM('debit','credit') NOT NULL,
  amount      DECIMAL(18,4) NOT NULL,
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS p_refunds (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  payment_id  BIGINT UNSIGNED NOT NULL,
  amount      DECIMAL(18,4) NOT NULL,
  reason      VARCHAR(120) NOT NULL,
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS l_events (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  created_at  DATETIME(3) NOT NULL,
  level       ENUM('DEBUG','INFO','WARN','ERROR','FATAL') NOT NULL,
  service     VARCHAR(32) NOT NULL,
  trace_id    CHAR(32) NOT NULL,
  message     VARCHAR(512) NOT NULL,
  ctx         JSON NULL,
  PRIMARY KEY (id, created_at)
) ENGINE=InnoDB
PARTITION BY RANGE COLUMNS (created_at) (
  PARTITION p_2025      VALUES LESS THAN ('2026-01-01'),
  PARTITION p_2026_h1   VALUES LESS THAN ('2026-07-01'),
  PARTITION p_2026_h2   VALUES LESS THAN ('2027-01-01'),
  PARTITION p_future    VALUES LESS THAN (MAXVALUE)
);

CREATE TABLE IF NOT EXISTS d_date (
  date_key   INT UNSIGNED NOT NULL PRIMARY KEY,
  full_date  DATE NOT NULL,
  year       SMALLINT UNSIGNED NOT NULL,
  quarter    TINYINT UNSIGNED NOT NULL,
  month      TINYINT UNSIGNED NOT NULL,
  day        TINYINT UNSIGNED NOT NULL,
  is_weekend TINYINT(1) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS d_customer (
  customer_key INT UNSIGNED NOT NULL PRIMARY KEY,
  name         VARCHAR(80) NOT NULL,
  segment      ENUM('retail','smb','enterprise') NOT NULL,
  country      CHAR(2) NOT NULL,
  signup_date  DATE NOT NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS d_product (
  product_key INT UNSIGNED NOT NULL PRIMARY KEY,
  sku         VARCHAR(24) NOT NULL,
  name        VARCHAR(80) NOT NULL,
  category    VARCHAR(32) NOT NULL,
  list_price  DECIMAL(12,2) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS d_channel (
  channel_key TINYINT UNSIGNED NOT NULL PRIMARY KEY,
  name        VARCHAR(24) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS f_sales (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  date_key      INT UNSIGNED NOT NULL,
  customer_key  INT UNSIGNED NOT NULL,
  product_key   INT UNSIGNED NOT NULL,
  channel_key   TINYINT UNSIGNED NOT NULL,
  qty           SMALLINT UNSIGNED NOT NULL,
  amount        DECIMAL(14,2) NOT NULL,
  discount      DECIMAL(14,2) NOT NULL DEFAULT 0,
  cost          DECIMAL(14,2) NOT NULL DEFAULT 0,
  created_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS f_sales_daily (
  date_key      INT UNSIGNED NOT NULL,
  customer_key  INT UNSIGNED NOT NULL,
  orders        INT UNSIGNED NOT NULL DEFAULT 0,
  revenue       DECIMAL(16,2) NOT NULL DEFAULT 0,
  updated_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (date_key, customer_key)
) ENGINE=InnoDB;
