-- =====================================================================
-- PortfolioDesk: MONTHLY and YEARLY reports (Project Update 3)
--
--   fn_portfolio_value(portfolio_id, date)   total value on a date
--   mv_monthly_performance                   materialized view: one row
--                                            per portfolio per month,
--                                            portfolio return vs SPY
--   fn_monthly_performance(portfolio_id)     the same rows for one
--                                            portfolio
--   v_client_yearly_summary                  one row per client per year
--
-- Returns are PRICE returns based on close_price, for the portfolios
-- AND for SPY. Our trades use close_price and dividends are not
-- credited to cash, so using adj_close for SPY alone would be unfair.
--
-- Monthly return = end value / start value - 1.
-- The start value of a month is the previous month's end value; in a
-- portfolio's first month it is initial_cash (the money it started with).
-- No money is added or withdrawn after inception, so this simple return
-- is the true investment return.
--
-- Safe to re-run: the materialized view and the yearly view are dropped
-- and rebuilt. NOTE: dropping removes their GRANTs, so re-run
-- 09_roles.sql afterwards (run_all.sh does this automatically).
-- =====================================================================

SET search_path TO portfoliodesk;

-- ---------------------------------------------------------------------
-- Total value of a portfolio at the close of a given day:
--   cash  = initial_cash - buys - fees + sells   (trades up to that day)
--   stock = shares held x close price on that day
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_portfolio_value(p_portfolio_id INT, p_date DATE)
RETURNS NUMERIC
LANGUAGE sql
STABLE
AS $$
    WITH positions AS (
        SELECT security_id,
               SUM(CASE WHEN side = 'BUY' THEN quantity ELSE -quantity END) AS qty
        FROM trades
        WHERE portfolio_id = p_portfolio_id
          AND trade_date  <= p_date
        GROUP BY security_id
    ),
    cash AS (
        SELECT COALESCE(SUM(CASE WHEN side = 'BUY' THEN -quantity * price
                                 ELSE                     quantity * price END
                            - fees), 0) AS change
        FROM trades
        WHERE portfolio_id = p_portfolio_id
          AND trade_date  <= p_date
    ),
    stock AS (
        SELECT COALESCE(SUM(pos.qty * dp.close_price), 0) AS value
        FROM positions pos
        JOIN daily_prices dp
          ON dp.security_id = pos.security_id
         -- price on that day (or the last price before it)
         AND dp.price_date  = (SELECT MAX(price_date) FROM daily_prices x
                               WHERE x.security_id = pos.security_id
                                 AND x.price_date <= p_date)
    )
    SELECT p.initial_cash + cash.change + stock.value
    FROM portfolios p, cash, stock
    WHERE p.portfolio_id = p_portfolio_id;
$$;

-- ---------------------------------------------------------------------
-- Monthly performance (materialized: valuing every portfolio at every
-- month end is the slowest query in the project, so we store the result
-- and refresh it after new prices or trades are loaded).
-- ---------------------------------------------------------------------
DROP MATERIALIZED VIEW IF EXISTS mv_monthly_performance CASCADE;

CREATE MATERIALIZED VIEW mv_monthly_performance AS
WITH spy AS (
    SELECT dp.price_date, dp.close_price
    FROM daily_prices dp
    JOIN securities s ON s.security_id = dp.security_id
    WHERE s.ticker = 'SPY'
),
month_ends AS (
    -- last trading day of every month
    SELECT MAX(price_date) AS month_end
    FROM spy
    GROUP BY date_trunc('month', price_date)
),
month_values AS (
    -- each portfolio's value (and SPY's price) at each month end since inception
    SELECT p.portfolio_id,
           m.month_end,
           fn_portfolio_value(p.portfolio_id, m.month_end) AS end_value,
           spy.close_price                                 AS spy_end
    FROM portfolios p
    JOIN month_ends m ON m.month_end >= p.inception_date
    JOIN spy          ON spy.price_date = m.month_end
),
with_start AS (
    -- start of the month = end of the previous month;
    -- first month: initial_cash, and SPY's close on the inception date
    SELECT mv.*,
           COALESCE(LAG(mv.end_value) OVER w, p.initial_cash) AS start_value,
           COALESCE(LAG(mv.spy_end)   OVER w,
                    (SELECT spy.close_price FROM spy
                     WHERE spy.price_date <= p.inception_date
                     ORDER BY spy.price_date DESC LIMIT 1))   AS spy_start
    FROM month_values mv
    JOIN portfolios p ON p.portfolio_id = mv.portfolio_id
    WINDOW w AS (PARTITION BY mv.portfolio_id ORDER BY mv.month_end)
)
SELECT portfolio_id,
       date_trunc('month', month_end)::date                    AS month,
       month_end,
       ROUND(start_value, 2)                                   AS start_value,
       ROUND(end_value, 2)                                     AS end_value,
       ROUND(100 * (end_value / start_value - 1), 4)           AS portfolio_return_pct,
       ROUND(100 * (spy_end / spy_start - 1), 4)               AS spy_return_pct,
       ROUND(100 * (end_value / start_value - spy_end / spy_start), 4)
                                                               AS excess_return_pct
FROM with_start;

CREATE UNIQUE INDEX mv_monthly_performance_pk
    ON mv_monthly_performance (portfolio_id, month);

-- ---------------------------------------------------------------------
-- One portfolio's monthly performance, with names
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_monthly_performance(p_portfolio_id INT)
RETURNS TABLE (portfolio_name        VARCHAR,
               month                 DATE,
               start_value           NUMERIC,
               end_value             NUMERIC,
               portfolio_return_pct  NUMERIC,
               spy_return_pct        NUMERIC,
               excess_return_pct     NUMERIC)
LANGUAGE sql
STABLE
AS $$
    SELECT p.portfolio_name, m.month, m.start_value, m.end_value,
           m.portfolio_return_pct, m.spy_return_pct, m.excess_return_pct
    FROM mv_monthly_performance m
    JOIN portfolios p ON p.portfolio_id = m.portfolio_id
    WHERE m.portfolio_id = p_portfolio_id
    ORDER BY m.month;
$$;

-- ---------------------------------------------------------------------
-- Yearly client summary, built on the monthly view.
--
-- A client's monthly return combines all of its portfolios:
--   SUM(end values) / SUM(start values) - 1
-- The SPY comparison asks: "what if each portfolio had held SPY
-- instead?"  -> SUM(start_value x (1 + SPY return)) / SUM(start values) - 1
-- Monthly returns are compounded into a yearly return:
--   (1 + r1) x (1 + r2) x ... - 1 = EXP(SUM(LN(1 + r))) - 1
-- 2024 (Nov-Dec) and 2026 (Jan-Oct) are partial years; see `months`.
-- ---------------------------------------------------------------------
CREATE VIEW v_client_yearly_summary AS
WITH client_month AS (
    SELECT p.client_id,
           m.month,
           SUM(m.start_value)                                AS start_value,
           SUM(m.end_value)                                  AS end_value,
           SUM(m.start_value * (1 + m.spy_return_pct / 100)) AS spy_end_value
    FROM mv_monthly_performance m
    JOIN portfolios p ON p.portfolio_id = m.portfolio_id
    GROUP BY p.client_id, m.month
),
client_year AS (
    SELECT client_id,
           EXTRACT(YEAR FROM month)::INT                     AS year,
           COUNT(*)                                          AS months,
           EXP(SUM(LN(end_value     / start_value))) - 1     AS portfolio_return,
           EXP(SUM(LN(spy_end_value / start_value))) - 1     AS spy_return,
           (ARRAY_AGG(end_value ORDER BY month DESC))[1]     AS year_end_value
    FROM client_month
    GROUP BY client_id, EXTRACT(YEAR FROM month)
),
activity AS (
    SELECT p.client_id,
           EXTRACT(YEAR FROM t.trade_date)::INT AS year,
           COUNT(*)                             AS trades,
           SUM(t.fees)                          AS fees
    FROM trades t
    JOIN portfolios p ON p.portfolio_id = t.portfolio_id
    GROUP BY p.client_id, EXTRACT(YEAR FROM t.trade_date)
)
SELECT c.client_id,
       c.client_name,
       c.risk_profile,
       cy.year,
       cy.months,
       cy.year_end_value,
       ROUND(100 * cy.portfolio_return, 2)                 AS portfolio_return_pct,
       ROUND(100 * cy.spy_return, 2)                       AS spy_return_pct,
       ROUND(100 * (cy.portfolio_return - cy.spy_return), 2) AS excess_return_pct,
       COALESCE(a.trades, 0)                               AS trades,
       COALESCE(a.fees, 0)                                 AS fees
FROM client_year cy
JOIN clients c       ON c.client_id = cy.client_id
LEFT JOIN activity a ON a.client_id = cy.client_id AND a.year = cy.year;


-- ---------------------------------------------------------------------
-- To refresh after loading new prices or trades:
--   REFRESH MATERIALIZED VIEW mv_monthly_performance;
-- (v_client_yearly_summary is a normal view and updates automatically.)
-- ---------------------------------------------------------------------

-- ---------------------------------------------------------------------
-- Example report queries
-- ---------------------------------------------------------------------
-- Monthly report for Tech Growth (portfolio 5)
SELECT * FROM fn_monthly_performance(5);

-- Latest month, all portfolios
SELECT p.portfolio_name, m.month, m.portfolio_return_pct, m.spy_return_pct, m.excess_return_pct
FROM mv_monthly_performance m
JOIN portfolios p ON p.portfolio_id = m.portfolio_id
WHERE m.month = (SELECT MAX(month) FROM mv_monthly_performance)
ORDER BY m.excess_return_pct DESC;

-- Yearly client summary
SELECT * FROM v_client_yearly_summary ORDER BY client_id, year;
