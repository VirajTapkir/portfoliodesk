-- =====================================================================
-- PortfolioDesk: smoke test (from the original schema.sql, section 6)
-- Run ONLY right after sql/01_schema.sql on an empty schema.
-- It uses hard-coded IDs, so it is NOT part of run_all.sh.
-- =====================================================================

SET search_path TO portfoliodesk;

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
