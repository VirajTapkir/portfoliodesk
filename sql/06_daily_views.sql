-- =====================================================================
-- PortfolioDesk: DAILY reports (Project Update 3)
--
--   v_portfolio_valuation  one row per open position, valued at the
--                          latest close price
--   v_portfolio_summary    one row per portfolio: cash + positions
--   v_trade_blotter        every trade with readable names
--
-- Safe to re-run: CREATE OR REPLACE VIEW (grants are kept).
-- =====================================================================

SET search_path TO portfoliodesk;

-- ---------------------------------------------------------------------
-- Valuation: holdings x latest close price.
-- DISTINCT ON keeps only the newest price row for each security.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_portfolio_valuation AS
WITH latest_price AS (
    SELECT DISTINCT ON (security_id)
           security_id, price_date, close_price
    FROM daily_prices
    ORDER BY security_id, price_date DESC
)
SELECT p.portfolio_id,
       p.portfolio_name,
       s.ticker,
       sec.sector_name,
       h.quantity,
       h.avg_cost,
       lp.price_date                                       AS price_date,
       lp.close_price                                      AS last_price,
       ROUND(h.quantity * h.avg_cost, 2)                   AS cost_basis,
       ROUND(h.quantity * lp.close_price, 2)               AS market_value,
       ROUND(h.quantity * (lp.close_price - h.avg_cost), 2) AS unrealized_pnl,
       ROUND(100 * (lp.close_price / h.avg_cost - 1), 2)   AS unrealized_pct,
       -- share of this position in the portfolio's invested value
       ROUND(100 * h.quantity * lp.close_price
             / SUM(h.quantity * lp.close_price) OVER (PARTITION BY p.portfolio_id), 2)
                                                           AS weight_pct
FROM holdings h
JOIN portfolios   p   ON p.portfolio_id = h.portfolio_id
JOIN securities   s   ON s.security_id  = h.security_id
LEFT JOIN sectors sec ON sec.sector_id  = s.sector_id
JOIN latest_price lp  ON lp.security_id = h.security_id
WHERE h.quantity > 0;          -- fully sold positions are not shown

-- ---------------------------------------------------------------------
-- Portfolio summary: cash + invested value = total value.
-- cash = initial_cash - buys - fees + sells (same rule as validation
-- check 5 in 05_validation.sql).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_portfolio_summary AS
WITH cash AS (
    SELECT p.portfolio_id,
           p.initial_cash
           + COALESCE(SUM(CASE WHEN t.side = 'BUY' THEN -t.quantity * t.price
                               ELSE                     t.quantity * t.price END
                          - t.fees), 0) AS cash
    FROM portfolios p
    LEFT JOIN trades t ON t.portfolio_id = p.portfolio_id
    GROUP BY p.portfolio_id, p.initial_cash
),
invested AS (
    SELECT portfolio_id,
           COUNT(*)            AS open_positions,
           SUM(market_value)   AS market_value,
           SUM(unrealized_pnl) AS unrealized_pnl,
           MAX(price_date)     AS price_date
    FROM v_portfolio_valuation
    GROUP BY portfolio_id
)
SELECT p.portfolio_id,
       p.portfolio_name,
       c.client_name,
       e.full_name                                     AS manager,
       p.strategy,
       i.price_date                                    AS valuation_date,
       p.initial_cash,
       ROUND(ca.cash, 2)                               AS cash,
       COALESCE(i.market_value, 0)                     AS invested_value,
       ROUND(ca.cash + COALESCE(i.market_value, 0), 2) AS total_value,
       ROUND(100 * ((ca.cash + COALESCE(i.market_value, 0)) / p.initial_cash - 1), 2)
                                                       AS total_return_pct,
       COALESCE(i.unrealized_pnl, 0)                   AS unrealized_pnl,
       COALESCE(i.open_positions, 0)                   AS open_positions
FROM portfolios p
JOIN clients   c  ON c.client_id    = p.client_id
JOIN employees e  ON e.employee_id  = p.manager_id
JOIN cash      ca ON ca.portfolio_id = p.portfolio_id
LEFT JOIN invested i ON i.portfolio_id = p.portfolio_id;

-- ---------------------------------------------------------------------
-- Trade blotter: the trades table with names instead of IDs.
-- net_cash_impact is negative for BUYs (cash out) and positive for SELLs.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_trade_blotter AS
SELECT t.trade_id,
       t.trade_date,
       p.portfolio_name,
       c.client_name,
       s.ticker,
       sec.sector_name,
       t.side,
       t.quantity,
       t.price,
       ROUND(t.quantity * t.price, 2)      AS gross_amount,
       t.fees,
       ROUND(CASE WHEN t.side = 'BUY' THEN -t.quantity * t.price
                  ELSE                     t.quantity * t.price END
             - t.fees, 2)                  AS net_cash_impact,
       e.full_name                         AS entered_by
FROM trades t
JOIN portfolios   p   ON p.portfolio_id = t.portfolio_id
JOIN clients      c   ON c.client_id    = p.client_id
JOIN securities   s   ON s.security_id  = t.security_id
LEFT JOIN sectors sec ON sec.sector_id  = s.sector_id
JOIN employees    e   ON e.employee_id  = t.entered_by;


-- ---------------------------------------------------------------------
-- Example report queries
-- ---------------------------------------------------------------------
SELECT * FROM v_portfolio_summary ORDER BY portfolio_id;

SELECT portfolio_name, ticker, quantity, avg_cost, last_price,
       market_value, unrealized_pnl, unrealized_pct, weight_pct
FROM v_portfolio_valuation
WHERE portfolio_id = 5
ORDER BY market_value DESC;

-- last 10 trades on the blotter
SELECT * FROM v_trade_blotter ORDER BY trade_date DESC, trade_id DESC LIMIT 10;
