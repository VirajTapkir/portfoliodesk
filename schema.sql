-- =====================================================================
-- PortfolioDesk: Portfolio Monitoring Database
-- FE 513 Final Project, Team Savepoint
-- Project Update 1: core schema (tables, keys, constraints)
--
-- Run in pgAdmin Query Tool (or psql) on an empty database, e.g.
--   CREATE DATABASE portfoliodesk;
-- then connect to portfoliodesk and run this file.
-- Triggers, functions, views and roles are added in later updates.
-- =====================================================================

DROP SCHEMA IF EXISTS portfoliodesk CASCADE;
CREATE SCHEMA portfoliodesk;
SET search_path TO portfoliodesk;

-- ---------------------------------------------------------------------
-- 1. Reference data
-- ---------------------------------------------------------------------

-- GICS sectors used to classify securities (e.g., Information Technology)
CREATE TABLE sectors (
    sector_id    SERIAL       PRIMARY KEY,
    sector_name  VARCHAR(50)  NOT NULL UNIQUE
);

-- Every tradable instrument: the 30 stocks plus the SPY benchmark ETF
CREATE TABLE securities (
    security_id    SERIAL        PRIMARY KEY,
    ticker         VARCHAR(10)   NOT NULL UNIQUE,
    company_name   VARCHAR(100)  NOT NULL,
    sector_id      INT           REFERENCES sectors(sector_id),
    security_type  VARCHAR(10)   NOT NULL DEFAULT 'STOCK'
                   CHECK (security_type IN ('STOCK', 'ETF')),
    -- stocks must have a sector; a broad-market ETF like SPY may not
    CHECK (security_type = 'ETF' OR sector_id IS NOT NULL)
);

-- ---------------------------------------------------------------------
-- 2. Market data
-- ---------------------------------------------------------------------

-- One row per security per trading day (loaded from yfinance)
CREATE TABLE daily_prices (
    security_id  INT            NOT NULL REFERENCES securities(security_id),
    price_date   DATE           NOT NULL,
    close_price  NUMERIC(12,4)  NOT NULL CHECK (close_price > 0),
    adj_close    NUMERIC(12,4)  NOT NULL CHECK (adj_close > 0),
    volume       BIGINT         CHECK (volume >= 0),
    PRIMARY KEY (security_id, price_date)
);

-- Most report queries filter by date across all securities
CREATE INDEX idx_daily_prices_date ON daily_prices (price_date);

-- ---------------------------------------------------------------------
-- 3. People
-- ---------------------------------------------------------------------

-- Department staff; role drives database access in a later update
CREATE TABLE employees (
    employee_id  SERIAL        PRIMARY KEY,
    full_name    VARCHAR(100)  NOT NULL,
    email        VARCHAR(100)  NOT NULL UNIQUE,
    role         VARCHAR(20)   NOT NULL
                 CHECK (role IN ('ANALYST', 'PORTFOLIO_MANAGER'))
);

-- Clients whose money the department manages
CREATE TABLE clients (
    client_id     SERIAL        PRIMARY KEY,
    client_name   VARCHAR(100)  NOT NULL,
    email         VARCHAR(100)  UNIQUE,
    risk_profile  VARCHAR(15)   NOT NULL
                  CHECK (risk_profile IN ('CONSERVATIVE', 'MODERATE', 'AGGRESSIVE')),
    onboard_date  DATE          NOT NULL DEFAULT CURRENT_DATE
);

-- ---------------------------------------------------------------------
-- 4. Portfolios and activity
-- ---------------------------------------------------------------------

-- A client can own several portfolios; each has one manager and one benchmark
CREATE TABLE portfolios (
    portfolio_id    SERIAL        PRIMARY KEY,
    client_id       INT           NOT NULL REFERENCES clients(client_id),
    manager_id      INT           NOT NULL REFERENCES employees(employee_id),
    benchmark_id    INT           NOT NULL REFERENCES securities(security_id),
    portfolio_name  VARCHAR(100)  NOT NULL,
    strategy        VARCHAR(20)   NOT NULL
                    CHECK (strategy IN ('GROWTH', 'VALUE', 'INCOME', 'BALANCED')),
    inception_date  DATE          NOT NULL,
    initial_cash    NUMERIC(14,2) NOT NULL CHECK (initial_cash >= 0),
    UNIQUE (client_id, portfolio_name)
);

-- Every buy or sell; the source of truth for positions
CREATE TABLE trades (
    trade_id      SERIAL         PRIMARY KEY,
    portfolio_id  INT            NOT NULL REFERENCES portfolios(portfolio_id),
    security_id   INT            NOT NULL REFERENCES securities(security_id),
    entered_by    INT            NOT NULL REFERENCES employees(employee_id),
    trade_date    DATE           NOT NULL,
    side          CHAR(4)        NOT NULL CHECK (side IN ('BUY', 'SELL')),
    quantity      NUMERIC(14,4)  NOT NULL CHECK (quantity > 0),
    price         NUMERIC(12,4)  NOT NULL CHECK (price > 0),
    fees          NUMERIC(10,2)  NOT NULL DEFAULT 0 CHECK (fees >= 0)
);

CREATE INDEX idx_trades_portfolio_date ON trades (portfolio_id, trade_date);

-- Current position per portfolio and security.
-- Derived from trades; kept in sync by a trigger (Project Update 2).
CREATE TABLE holdings (
    portfolio_id  INT            NOT NULL REFERENCES portfolios(portfolio_id),
    security_id   INT            NOT NULL REFERENCES securities(security_id),
    quantity      NUMERIC(14,4)  NOT NULL CHECK (quantity >= 0),
    avg_cost      NUMERIC(12,4)  NOT NULL CHECK (avg_cost >= 0),
    last_updated  DATE           NOT NULL,
    PRIMARY KEY (portfolio_id, security_id)
);

-- ---------------------------------------------------------------------
-- 5. Staging (raw yfinance download, cleaned into daily_prices via SQL)
-- ---------------------------------------------------------------------

CREATE TABLE stg_prices (
    ticker      TEXT,
    price_date  TEXT,
    close       TEXT,
    adj_close   TEXT,
    volume      TEXT
);

-- ---------------------------------------------------------------------
-- 6. Smoke-test rows (delete once the real data is loaded)
-- ---------------------------------------------------------------------

INSERT INTO sectors (sector_name) VALUES ('Information Technology'), ('Financials');

INSERT INTO securities (ticker, company_name, sector_id, security_type) VALUES
    ('AAPL', 'Apple Inc.',            1,    'STOCK'),
    ('JPM',  'JPMorgan Chase & Co.',  2,    'STOCK'),
    ('SPY',  'SPDR S&P 500 ETF Trust', NULL, 'ETF');

INSERT INTO employees (full_name, email, role) VALUES
    ('Test Manager', 'pm@companyabc.com',      'PORTFOLIO_MANAGER'),
    ('Test Analyst', 'analyst@companyabc.com', 'ANALYST');

INSERT INTO clients (client_name, email, risk_profile, onboard_date) VALUES
    ('Test Client', 'client@example.com', 'MODERATE', '2024-11-01');

INSERT INTO portfolios (client_id, manager_id, benchmark_id, portfolio_name,
                        strategy, inception_date, initial_cash)
VALUES (1, 1, 3, 'Core Growth', 'GROWTH', '2024-11-01', 100000);

INSERT INTO daily_prices VALUES
    (1, '2024-11-01', 222.91, 222.17, 65276700),
    (3, '2024-11-01', 571.04, 563.80, 45667500);

INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price)
VALUES (1, 1, 2, '2024-11-01', 'BUY', 100, 222.91);

-- Quick check: every table should return a row count
SELECT 'sectors' AS tbl, COUNT(*) FROM sectors
UNION ALL SELECT 'securities',   COUNT(*) FROM securities
UNION ALL SELECT 'daily_prices', COUNT(*) FROM daily_prices
UNION ALL SELECT 'employees',    COUNT(*) FROM employees
UNION ALL SELECT 'clients',      COUNT(*) FROM clients
UNION ALL SELECT 'portfolios',   COUNT(*) FROM portfolios
UNION ALL SELECT 'trades',       COUNT(*) FROM trades
UNION ALL SELECT 'holdings',     COUNT(*) FROM holdings;
