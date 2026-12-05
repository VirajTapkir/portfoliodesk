-- =====================================================================
-- PortfolioDesk: keep `holdings` in sync with `trades`
--
-- trades is the source of truth; holdings is the current position per
-- (portfolio, security). After every new trade, this trigger updates
-- the matching holdings row so the two never disagree.
--
-- Only INSERT is handled: trades are treated as an append-only ledger.
-- Updating or deleting a trade does NOT change holdings.
-- Safe to re-run: CREATE OR REPLACE + DROP TRIGGER IF EXISTS.
-- =====================================================================

SET search_path TO portfoliodesk;

CREATE OR REPLACE FUNCTION trg_update_holdings()
RETURNS TRIGGER
LANGUAGE plpgsql
-- SECURITY DEFINER (Update 3): the trigger runs with its owner's rights,
-- so an analyst can INSERT trades without being allowed to edit holdings
-- directly. search_path is fixed, as recommended for SECURITY DEFINER.
SECURITY DEFINER
SET search_path = portfoliodesk
AS $$
DECLARE
    v_held_qty  NUMERIC;   -- quantity currently held (used for SELLs)
BEGIN
    IF NEW.side = 'BUY' THEN
        -- -------------------------------------------------------------
        -- BUY: add to the position, or create it if it doesn't exist.
        --
        -- If there is no row yet, the INSERT creates one with
        -- avg_cost = trade price.
        -- If a row exists, ON CONFLICT updates it instead:
        --   new quantity = old quantity + bought quantity
        --   new avg_cost = (old_qty * old_avg + qty * price) / new_qty
        -- Inside DO UPDATE, "holdings.x" is the OLD value of the row and
        -- "EXCLUDED.x" is the value we tried to insert (this trade).
        -- -------------------------------------------------------------
        INSERT INTO holdings (portfolio_id, security_id, quantity, avg_cost, last_updated)
        VALUES (NEW.portfolio_id, NEW.security_id, NEW.quantity, NEW.price, NEW.trade_date)
        ON CONFLICT (portfolio_id, security_id) DO UPDATE
        SET avg_cost     = (holdings.quantity * holdings.avg_cost
                            + EXCLUDED.quantity * EXCLUDED.avg_cost)
                           / (holdings.quantity + EXCLUDED.quantity),
            quantity     = holdings.quantity + EXCLUDED.quantity,
            last_updated = EXCLUDED.last_updated;

    ELSE
        -- -------------------------------------------------------------
        -- SELL: reduce the position.
        --
        -- First read the current quantity. FOR UPDATE locks the row so
        -- two sells entered at the same time cannot both pass the check.
        -- -------------------------------------------------------------
        SELECT quantity
        INTO v_held_qty
        FROM holdings
        WHERE portfolio_id = NEW.portfolio_id
          AND security_id  = NEW.security_id
        FOR UPDATE;

        -- No position, or selling more than we hold: reject the trade.
        -- Raising an exception in an AFTER trigger aborts the statement,
        -- so the INSERT into trades is rolled back as well.
        IF NOT FOUND OR v_held_qty < NEW.quantity THEN
            RAISE EXCEPTION
                'Cannot sell % shares of security_id % in portfolio_id %: only % held',
                NEW.quantity, NEW.security_id, NEW.portfolio_id, COALESCE(v_held_qty, 0);
        END IF;

        -- Selling does not change the cost of the shares that remain,
        -- so avg_cost stays the same. A position sold down to 0 keeps
        -- its row (quantity = 0).
        UPDATE holdings
        SET quantity     = quantity - NEW.quantity,
            last_updated = NEW.trade_date
        WHERE portfolio_id = NEW.portfolio_id
          AND security_id  = NEW.security_id;
    END IF;

    -- The return value of an AFTER trigger is ignored
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trades_update_holdings ON trades;

CREATE TRIGGER trades_update_holdings
AFTER INSERT ON trades
FOR EACH ROW
EXECUTE FUNCTION trg_update_holdings();


-- =====================================================================
-- Tests. Everything runs inside BEGIN ... ROLLBACK, so the database is
-- left unchanged. Prices are round numbers so the math is easy to check.
-- =====================================================================
BEGIN;

-- Test fixtures: one PM, one analyst, one client and one portfolio
INSERT INTO employees (full_name, email, role) VALUES
    ('Test PM',      'test.pm@companyabc.com',      'PORTFOLIO_MANAGER'),
    ('Test Analyst', 'test.analyst@companyabc.com', 'ANALYST');

INSERT INTO clients (client_name, email, risk_profile, onboard_date)
VALUES ('Test Client', 'test.client@example.com', 'MODERATE', '2024-11-01');

INSERT INTO portfolios (client_id, manager_id, benchmark_id, portfolio_name,
                        strategy, inception_date, initial_cash)
SELECT c.client_id, e.employee_id, s.security_id, 'Trigger Test', 'GROWTH', '2024-11-01', 100000
FROM clients c, employees e, securities s
WHERE c.email = 'test.client@example.com'
  AND e.email = 'test.pm@companyabc.com'
  AND s.ticker = 'SPY';

-- Handy IDs for the test trades (temp table disappears on ROLLBACK)
CREATE TEMP TABLE test_ids AS
SELECT p.portfolio_id, s.security_id, e.employee_id AS analyst_id
FROM portfolios p, securities s, employees e
WHERE p.portfolio_name = 'Trigger Test'
  AND s.ticker = 'AAPL'
  AND e.email = 'test.analyst@companyabc.com';

-- Test 1: first BUY creates the position -> expect 100 @ 200.0000
INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
SELECT portfolio_id, security_id, analyst_id, '2024-11-04', 'BUY', 100, 200, 1 FROM test_ids;

SELECT 'Test 1: buy 100 @ 200' AS test, h.quantity, h.avg_cost, h.last_updated
FROM holdings h JOIN test_ids t USING (portfolio_id, security_id);

-- Test 2: second BUY updates avg_cost -> expect 150 @ (100*200 + 50*230)/150 = 210.0000
INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
SELECT portfolio_id, security_id, analyst_id, '2024-12-02', 'BUY', 50, 230, 1 FROM test_ids;

SELECT 'Test 2: buy 50 @ 230' AS test, h.quantity, h.avg_cost, h.last_updated
FROM holdings h JOIN test_ids t USING (portfolio_id, security_id);

-- Test 3: partial SELL -> expect 120 left, avg_cost still 210.0000
INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
SELECT portfolio_id, security_id, analyst_id, '2025-01-06', 'SELL', 30, 250, 1 FROM test_ids;

SELECT 'Test 3: sell 30 @ 250' AS test, h.quantity, h.avg_cost, h.last_updated
FROM holdings h JOIN test_ids t USING (portfolio_id, security_id);

-- Test 4: oversell (500 > 120 held) must be rejected.
-- The DO block catches the trigger's error so this file can keep running;
-- it raises "TEST FAILED" if the oversell was wrongly accepted.
-- To see the raw error for a screenshot, run the commented INSERT below
-- by itself in pgAdmin instead.
DO $$
DECLARE
    v_rejected BOOLEAN := FALSE;
BEGIN
    BEGIN
        INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
        SELECT portfolio_id, security_id, analyst_id, '2025-02-03', 'SELL', 500, 250, 1 FROM test_ids;
    EXCEPTION WHEN raise_exception THEN
        RAISE NOTICE 'Test 4: oversell rejected as expected -> %', SQLERRM;
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'TEST FAILED: oversell was accepted';
    END IF;
END;
$$;
-- INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date, side, quantity, price, fees)
-- SELECT portfolio_id, security_id, analyst_id, '2025-02-03', 'SELL', 500, 250, 1 FROM test_ids;

-- After the rejected oversell: still 120 @ 210, and only 3 trades recorded
SELECT 'Test 4: after rejected oversell' AS test, h.quantity, h.avg_cost, h.last_updated,
       (SELECT COUNT(*) FROM trades t2 WHERE t2.portfolio_id = t.portfolio_id) AS trades_recorded
FROM holdings h JOIN test_ids t USING (portfolio_id, security_id);

ROLLBACK;
