-- =====================================================================
-- PortfolioDesk: WEEKLY report - sector exposure (Project Update 3)
--
--   fn_sector_exposure(portfolio_id, as_of_date)
--     -> one row per sector: market value and weight (%) of the
--        portfolio's stock positions on that date.
--
-- Positions are rebuilt from `trades` up to the date (not read from
-- `holdings`, which only knows today's positions), so the function
-- works for any past week. If the date is not a trading day, the last
-- trading day before it is used. Cash is not included in the weights.
--
-- Safe to re-run: CREATE OR REPLACE FUNCTION.
-- =====================================================================

SET search_path TO portfoliodesk;

CREATE OR REPLACE FUNCTION fn_sector_exposure(p_portfolio_id INT,
                                              p_as_of        DATE DEFAULT CURRENT_DATE)
RETURNS TABLE (sector        VARCHAR,
               market_value  NUMERIC,
               weight_pct    NUMERIC)
LANGUAGE sql
STABLE
AS $$
    WITH price_day AS (
        -- last trading day on or before the requested date
        SELECT MAX(price_date) AS d
        FROM daily_prices
        WHERE price_date <= p_as_of
    ),
    positions AS (
        -- shares held on that day = bought - sold
        SELECT t.security_id,
               SUM(CASE WHEN t.side = 'BUY' THEN t.quantity ELSE -t.quantity END) AS qty
        FROM trades t, price_day
        WHERE t.portfolio_id = p_portfolio_id
          AND t.trade_date  <= price_day.d
        GROUP BY t.security_id
        HAVING SUM(CASE WHEN t.side = 'BUY' THEN t.quantity ELSE -t.quantity END) > 0
    ),
    position_values AS (
        SELECT sec.sector_name,
               pos.qty * dp.close_price AS mv
        FROM positions pos
        JOIN securities   s   ON s.security_id   = pos.security_id
        JOIN sectors      sec ON sec.sector_id   = s.sector_id
        JOIN price_day        ON TRUE
        JOIN daily_prices dp  ON dp.security_id  = pos.security_id
                             AND dp.price_date   = price_day.d
    )
    SELECT sector_name,
           ROUND(SUM(mv), 2),
           ROUND(100 * SUM(mv) / SUM(SUM(mv)) OVER (), 2)   -- share of the total
    FROM position_values
    GROUP BY sector_name
    ORDER BY SUM(mv) DESC;
$$;


-- ---------------------------------------------------------------------
-- Example 1: Tech Growth (portfolio 5) on the last trading day
-- ---------------------------------------------------------------------
SELECT * FROM fn_sector_exposure(5, '2026-10-30');

-- ---------------------------------------------------------------------
-- Example 2: the weekly report - every portfolio's sector weights as of
-- the last trading day of the most recent week (here: Friday 2026-10-30)
-- ---------------------------------------------------------------------
SELECT p.portfolio_id, p.portfolio_name, x.sector, x.market_value, x.weight_pct
FROM portfolios p
CROSS JOIN LATERAL fn_sector_exposure(p.portfolio_id, '2026-10-30') AS x
ORDER BY p.portfolio_id, x.weight_pct DESC;

-- ---------------------------------------------------------------------
-- Example 3: how one portfolio's tech weight moved week by week
-- (last 8 Fridays)
-- ---------------------------------------------------------------------
SELECT w.week_end::date, x.market_value, x.weight_pct
FROM generate_series('2026-09-11'::date, '2026-10-30'::date, interval '7 days') AS w(week_end)
CROSS JOIN LATERAL fn_sector_exposure(5, w.week_end::date) AS x
WHERE x.sector = 'Information Technology'
ORDER BY w.week_end;
