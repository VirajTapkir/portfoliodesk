-- =====================================================================
-- PortfolioDesk: data-validation checks
--
-- Each check first lists the details (problem rows should be empty),
-- and the final query prints a PASS/FAIL scoreboard for all five checks.
-- Read-only: safe to run at any time.
-- =====================================================================

SET search_path TO portfoliodesk;

-- ---------------------------------------------------------------------
-- Check 1: price rows per ticker, compared with SPY.
-- SPY trades every market day, so it is our reference calendar.
-- A ticker with less than 95% of SPY's rows is flagged.
-- ---------------------------------------------------------------------
WITH counts AS (
    SELECT s.ticker, COUNT(p.price_date) AS price_rows
    FROM securities s
    LEFT JOIN daily_prices p ON p.security_id = s.security_id
    GROUP BY s.ticker
),
spy AS (
    SELECT price_rows AS spy_rows FROM counts WHERE ticker = 'SPY'
)
SELECT 'Check 1: price rows per ticker' AS check_name,
       c.ticker,
       c.price_rows,
       spy.spy_rows,
       CASE WHEN c.price_rows < 0.95 * spy.spy_rows THEN 'FEW ROWS' ELSE 'OK' END AS status
FROM counts c CROSS JOIN spy
ORDER BY c.price_rows, c.ticker;

-- ---------------------------------------------------------------------
-- Check 2a: duplicate price dates.
-- daily_prices cannot hold duplicates (its primary key prevents it),
-- so we look for duplicates in the raw staging data instead.
-- Expect 0 rows.
-- ---------------------------------------------------------------------
SELECT 'Check 2a: duplicate dates in stg_prices' AS check_name,
       ticker, price_date, COUNT(*) AS copies
FROM stg_prices
GROUP BY ticker, price_date
HAVING COUNT(*) > 1
ORDER BY ticker, price_date;

-- ---------------------------------------------------------------------
-- Check 2b: missing price dates.
-- Every stock should have a price on every day SPY has one.
-- Expect 0 rows.
-- ---------------------------------------------------------------------
SELECT 'Check 2b: missing price dates' AS check_name,
       s.ticker, spy_days.price_date AS missing_date
FROM securities s
CROSS JOIN (
    SELECT p.price_date
    FROM daily_prices p JOIN securities x ON x.security_id = p.security_id
    WHERE x.ticker = 'SPY'
) AS spy_days
LEFT JOIN daily_prices p
       ON p.security_id = s.security_id
      AND p.price_date  = spy_days.price_date
WHERE p.security_id IS NULL
ORDER BY s.ticker, spy_days.price_date;

-- ---------------------------------------------------------------------
-- Check 3: every trade's price equals close_price on its trade date.
-- A LEFT JOIN also catches trades on a day with no price at all.
-- Expect 0 rows.
-- ---------------------------------------------------------------------
SELECT 'Check 3: trade price <> close price' AS check_name,
       t.trade_id, s.ticker, t.trade_date, t.price, p.close_price
FROM trades t
JOIN securities s ON s.security_id = t.security_id
LEFT JOIN daily_prices p
       ON p.security_id = t.security_id
      AND p.price_date  = t.trade_date
WHERE p.close_price IS NULL
   OR t.price <> p.close_price
ORDER BY t.trade_id;

-- ---------------------------------------------------------------------
-- Check 4: holdings rebuilt from trades match the holdings table.
-- Position = SUM(BUY quantity) - SUM(SELL quantity).
-- FULL OUTER JOIN finds positions missing from either side.
-- Expect 0 rows.
-- ---------------------------------------------------------------------
WITH recomputed AS (
    SELECT portfolio_id, security_id,
           SUM(CASE WHEN side = 'BUY' THEN quantity ELSE -quantity END) AS quantity
    FROM trades
    GROUP BY portfolio_id, security_id
)
SELECT 'Check 4: holdings mismatch' AS check_name,
       COALESCE(r.portfolio_id, h.portfolio_id) AS portfolio_id,
       COALESCE(r.security_id,  h.security_id)  AS security_id,
       r.quantity AS qty_from_trades,
       h.quantity AS qty_in_holdings
FROM recomputed r
FULL OUTER JOIN holdings h
       ON h.portfolio_id = r.portfolio_id
      AND h.security_id  = r.security_id
WHERE r.quantity IS DISTINCT FROM h.quantity
ORDER BY 2, 3;

-- ---------------------------------------------------------------------
-- Check 5: no portfolio's cash ever went negative.
-- cash = initial_cash - buys - fees + sells, computed as a running
-- balance trade by trade (in date order), so we catch a negative
-- balance at any point in time, not only at the end.
-- One row per portfolio; status should be OK everywhere.
-- ---------------------------------------------------------------------
WITH cash_flows AS (
    -- BUY: cash goes out; SELL: cash comes in; fees always go out
    SELECT portfolio_id, trade_date, trade_id,
           CASE WHEN side = 'BUY' THEN -quantity * price
                ELSE                    quantity * price END
           - fees AS cash_change
    FROM trades
),
running AS (
    SELECT portfolio_id,
           -- cash change so far, trade by trade
           SUM(cash_change) OVER (PARTITION BY portfolio_id
                                  ORDER BY trade_date, trade_id) AS change_so_far,
           -- cash change over all trades
           SUM(cash_change) OVER (PARTITION BY portfolio_id)     AS total_change
    FROM cash_flows
)
SELECT 'Check 5: cash balance' AS check_name,
       p.portfolio_id,
       p.portfolio_name,
       p.initial_cash,
       ROUND(p.initial_cash + COALESCE(MIN(r.change_so_far), 0), 2) AS lowest_cash,
       ROUND(p.initial_cash + COALESCE(MAX(r.total_change), 0), 2)  AS ending_cash,
       CASE WHEN p.initial_cash + MIN(r.change_so_far) < 0
            THEN 'NEGATIVE' ELSE 'OK' END                 AS status
FROM portfolios p
LEFT JOIN running r ON r.portfolio_id = p.portfolio_id
GROUP BY p.portfolio_id, p.portfolio_name, p.initial_cash
ORDER BY p.portfolio_id;


-- =====================================================================
-- Scoreboard: one PASS/FAIL line per check (counts the problem rows
-- found by the detailed queries above).
-- =====================================================================
WITH spy_days AS (
    SELECT p.price_date
    FROM daily_prices p JOIN securities s ON s.security_id = p.security_id
    WHERE s.ticker = 'SPY'
),
recomputed AS (
    SELECT portfolio_id, security_id,
           SUM(CASE WHEN side = 'BUY' THEN quantity ELSE -quantity END) AS quantity
    FROM trades
    GROUP BY portfolio_id, security_id
),
running_cash AS (
    SELECT t.portfolio_id,
           p.initial_cash
           + SUM(CASE WHEN t.side = 'BUY' THEN -t.quantity * t.price
                      ELSE t.quantity * t.price END - t.fees)
             OVER (PARTITION BY t.portfolio_id ORDER BY t.trade_date, t.trade_id) AS cash
    FROM trades t JOIN portfolios p ON p.portfolio_id = t.portfolio_id
),
problems AS (
    SELECT 1 AS check_no, 'Price rows per ticker (>= 95% of SPY)' AS check_name,
           (SELECT COUNT(*) FROM securities s
            WHERE (SELECT COUNT(*) FROM daily_prices p WHERE p.security_id = s.security_id)
                  < 0.95 * (SELECT COUNT(*) FROM spy_days)) AS problem_rows
    UNION ALL
    SELECT 2, 'No duplicate or missing price dates',
           (SELECT COUNT(*) FROM (SELECT 1 FROM stg_prices
                                  GROUP BY ticker, price_date HAVING COUNT(*) > 1) d)
         + (SELECT COUNT(*) FROM securities s CROSS JOIN spy_days d
            WHERE NOT EXISTS (SELECT 1 FROM daily_prices p
                              WHERE p.security_id = s.security_id
                                AND p.price_date  = d.price_date))
    UNION ALL
    SELECT 3, 'Trade price = close price on trade date',
           (SELECT COUNT(*) FROM trades t
            LEFT JOIN daily_prices p ON p.security_id = t.security_id
                                    AND p.price_date  = t.trade_date
            WHERE p.close_price IS NULL OR t.price <> p.close_price)
    UNION ALL
    SELECT 4, 'Holdings match trades',
           (SELECT COUNT(*) FROM recomputed r
            FULL OUTER JOIN holdings h ON h.portfolio_id = r.portfolio_id
                                      AND h.security_id  = r.security_id
            WHERE r.quantity IS DISTINCT FROM h.quantity)
    UNION ALL
    SELECT 5, 'Cash never negative',
           (SELECT COUNT(DISTINCT portfolio_id) FROM running_cash WHERE cash < 0)
)
SELECT check_no, check_name, problem_rows,
       CASE WHEN problem_rows = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM problems
ORDER BY check_no;
