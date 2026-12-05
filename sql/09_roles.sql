-- =====================================================================
-- PortfolioDesk: access control (Project Update 3)
--
-- Group roles (NOLOGIN; people get access by being members):
--
--   pd_analyst   reads every table and report; enters trades.
--                Cannot change holdings, prices, clients or portfolios.
--   pd_manager   reads everything; maintains clients and portfolios.
--                Does not enter trades (analysts do).
--   pd_client    sees ONLY its own portfolios, through three "v_my_..."
--                views. No access to any table.
--
-- Client logins are named pd_client_<client_id> (e.g. pd_client_2 is
-- Elena Marsh). The v_my_... views keep only the rows whose client_id
-- matches the name of the logged-in role (current_user), so each client
-- sees only its own data. This needs no change to the tables.
--
-- The demo client roles are NOLOGIN; we test them with SET ROLE. In real
-- use: ALTER ROLE pd_client_2 LOGIN PASSWORD '...';
--
-- Roles belong to the whole PostgreSQL server (not to one database),
-- so they are only created if they do not exist yet. GRANTs can be
-- repeated safely. Safe to re-run.
-- =====================================================================

SET search_path TO portfoliodesk;

-- ---------------------------------------------------------------------
-- 1. Create the roles (if missing)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['pd_analyst', 'pd_manager', 'pd_client'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
    END LOOP;

    -- one demo role per client: pd_client_1, pd_client_2, ...
    FOR r IN SELECT 'pd_client_' || client_id FROM clients ORDER BY client_id LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
        IF NOT pg_has_role(r, 'pd_client', 'MEMBER') THEN
            EXECUTE format('GRANT pd_client TO %I', r);
        END IF;
    END LOOP;
END;
$$;

-- ---------------------------------------------------------------------
-- 2. Client-only views: each client sees only its own rows.
-- security_barrier stops a client from using a trick function in its
-- WHERE clause to peek at rows the view filters out.
-- ---------------------------------------------------------------------

-- client_id of the logged-in client role, e.g. 'pd_client_2' -> 2
-- (NULL for any other role, so non-client roles see no rows)
CREATE OR REPLACE FUNCTION fn_current_client_id()
RETURNS INT
LANGUAGE sql
STABLE
AS $$
    SELECT substring(current_user FROM '^pd_client_([0-9]+)$')::INT;
$$;

CREATE OR REPLACE VIEW v_my_portfolios WITH (security_barrier) AS
SELECT s.*
FROM v_portfolio_summary s
JOIN portfolios p ON p.portfolio_id = s.portfolio_id
WHERE p.client_id = fn_current_client_id();

CREATE OR REPLACE VIEW v_my_monthly_performance WITH (security_barrier) AS
SELECT p.portfolio_name, m.month, m.start_value, m.end_value,
       m.portfolio_return_pct, m.spy_return_pct, m.excess_return_pct
FROM mv_monthly_performance m
JOIN portfolios p ON p.portfolio_id = m.portfolio_id
WHERE p.client_id = fn_current_client_id();

CREATE OR REPLACE VIEW v_my_yearly_summary WITH (security_barrier) AS
SELECT *
FROM v_client_yearly_summary
WHERE client_id = fn_current_client_id();

-- ---------------------------------------------------------------------
-- 3. Privileges
-- ---------------------------------------------------------------------
-- Start from nothing: functions are executable by everyone by default
REVOKE ALL ON ALL TABLES    IN SCHEMA portfoliodesk FROM pd_analyst, pd_manager, pd_client;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA portfoliodesk FROM PUBLIC;

GRANT USAGE ON SCHEMA portfoliodesk TO pd_analyst, pd_manager, pd_client;

-- Analysts: read everything, enter trades
GRANT SELECT  ON ALL TABLES IN SCHEMA portfoliodesk TO pd_analyst;
GRANT INSERT  ON trades TO pd_analyst;
GRANT USAGE   ON SEQUENCE trades_trade_id_seq TO pd_analyst;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA portfoliodesk TO pd_analyst;

-- Managers: read everything, maintain clients and portfolios
GRANT SELECT  ON ALL TABLES IN SCHEMA portfoliodesk TO pd_manager;
GRANT INSERT, UPDATE ON clients, portfolios TO pd_manager;
GRANT USAGE   ON SEQUENCE clients_client_id_seq, portfolios_portfolio_id_seq TO pd_manager;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA portfoliodesk TO pd_manager;

-- Clients: only their own three views
-- (a view reads the tables with its owner's rights, so clients need no
--  table privileges; they only need to call fn_current_client_id)
GRANT SELECT  ON v_my_portfolios, v_my_monthly_performance, v_my_yearly_summary TO pd_client;
GRANT EXECUTE ON FUNCTION fn_current_client_id() TO pd_client;


-- =====================================================================
-- 4. Tests: try each action as each role and record what happened.
-- Everything runs inside BEGIN ... ROLLBACK, so nothing is changed.
-- =====================================================================
BEGIN;

-- Row filtering: what does each client role see in v_my_portfolios?
-- (expected: only that client's own portfolios)
SET LOCAL ROLE pd_client_2;
SELECT 'pd_client_2' AS logged_in_as, portfolio_name, client_name, total_value, total_return_pct
FROM v_my_portfolios;
RESET ROLE;

SET LOCAL ROLE pd_client_3;
SELECT 'pd_client_3' AS logged_in_as, portfolio_name, client_name, total_value, total_return_pct
FROM v_my_portfolios;
RESET ROLE;

CREATE TEMP TABLE role_tests (
    test_no   SERIAL,
    run_as    TEXT,
    action    TEXT,
    expected  TEXT,
    actual    TEXT,
    result    TEXT
) ON COMMIT DROP;

DO $$
DECLARE
    t       RECORD;
    outcome TEXT;
BEGIN
    FOR t IN
        SELECT * FROM (VALUES
            -- (role, description, SQL, expected outcome)
            ('pd_analyst',  'read trades',
             'SELECT COUNT(*) FROM trades', 'ALLOWED'),
            ('pd_analyst',  'enter a BUY trade (trigger updates holdings)',
             'INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
              SELECT 5, security_id, 3, ''2026-10-30'', ''BUY'', 1, close_price, 1
              FROM daily_prices WHERE security_id = 1 AND price_date = ''2026-10-30''', 'ALLOWED'),
            ('pd_analyst',  'edit holdings directly',
             'UPDATE holdings SET quantity = quantity + 1', 'DENIED'),
            ('pd_analyst',  'delete a trade',
             'DELETE FROM trades WHERE trade_id = 1', 'DENIED'),
            ('pd_analyst',  'change a client',
             'UPDATE clients SET risk_profile = ''AGGRESSIVE'' WHERE client_id = 1', 'DENIED'),
            ('pd_manager',  'read the yearly client summary',
             'SELECT COUNT(*) FROM v_client_yearly_summary', 'ALLOWED'),
            ('pd_manager',  'change a client',
             'UPDATE clients SET risk_profile = ''AGGRESSIVE'' WHERE client_id = 1', 'ALLOWED'),
            ('pd_manager',  'enter a trade',
             'INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
              VALUES (5, 1, 1, ''2026-10-30'', ''BUY'', 1, 100, 1)', 'DENIED'),
            ('pd_client_2', 'read own portfolios (v_my_portfolios)',
             'SELECT COUNT(*) FROM v_my_portfolios', 'ALLOWED'),
            ('pd_client_2', 'read the trades table',
             'SELECT COUNT(*) FROM trades', 'DENIED'),
            ('pd_client_2', 'read all clients'' summary (v_portfolio_summary)',
             'SELECT COUNT(*) FROM v_portfolio_summary', 'DENIED')
        ) AS v(run_as, action, sql, expected)
    LOOP
        BEGIN
            EXECUTE format('SET LOCAL ROLE %I', t.run_as);
            EXECUTE t.sql;
            outcome := 'ALLOWED';
            RESET ROLE;
        EXCEPTION WHEN insufficient_privilege THEN
            outcome := 'DENIED';   -- the failed step is undone, role included
        END;
        RESET ROLE;
        INSERT INTO role_tests (run_as, action, expected, actual, result)
        VALUES (t.run_as, t.action, t.expected, outcome,
                CASE WHEN outcome = t.expected THEN 'PASS' ELSE 'FAIL' END);
    END LOOP;
END;
$$;

SELECT test_no, run_as, action, expected, actual, result
FROM role_tests ORDER BY test_no;

ROLLBACK;
