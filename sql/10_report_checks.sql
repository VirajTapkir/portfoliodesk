-- =====================================================================
-- PortfolioDesk: checks for the Update 3 reports
--
-- Each check recomputes a report number another way and counts the
-- rows where the two disagree. The result is a PASS/FAIL scoreboard,
-- like the one in 05_validation.sql.
-- Read-only: safe to run at any time (after 06-09).
-- =====================================================================

SET search_path TO portfoliodesk;

WITH last_day AS (
    SELECT MAX(price_date) AS d FROM daily_prices
),
problems AS (
    -- 1. every open holding appears in the valuation view, valued at
    --    quantity x close price on the last day
    SELECT 1 AS check_no,
           'Valuation = holdings x latest close' AS check_name,
           (SELECT COUNT(*)
            FROM holdings h
            JOIN last_day ON TRUE
            JOIN daily_prices dp ON dp.security_id = h.security_id
                                AND dp.price_date  = last_day.d
            LEFT JOIN v_portfolio_valuation v
                   ON v.portfolio_id = h.portfolio_id
                  AND v.ticker = (SELECT ticker FROM securities s WHERE s.security_id = h.security_id)
            WHERE h.quantity > 0
              AND v.market_value IS DISTINCT FROM ROUND(h.quantity * dp.close_price, 2)) AS problem_rows

    UNION ALL
    -- 2. sector weights add up to 100% and sector values add up to the
    --    portfolio's invested value (rounding tolerance: 0.05% / $0.05)
    SELECT 2, 'Sector exposure adds up (100%, = invested value)',
           (SELECT COUNT(*)
            FROM v_portfolio_summary s
            CROSS JOIN last_day
            CROSS JOIN LATERAL (SELECT SUM(weight_pct) AS w, SUM(market_value) AS mv
                                FROM fn_sector_exposure(s.portfolio_id, last_day.d)) x
            WHERE ABS(x.w - 100) > 0.05
               OR ABS(x.mv - s.invested_value) > 0.05)

    UNION ALL
    -- 3. summary total value = fn_portfolio_value on the last day
    SELECT 3, 'Summary total value = fn_portfolio_value',
           (SELECT COUNT(*)
            FROM v_portfolio_summary s CROSS JOIN last_day
            WHERE ABS(s.total_value - fn_portfolio_value(s.portfolio_id, last_day.d)) > 0.01)

    UNION ALL
    -- 4. monthly rows chain together: each month starts where the last
    --    one ended, and the last month ends at today's total value
    SELECT 4, 'Monthly values chain to total value',
           (SELECT COUNT(*) FROM (
                SELECT start_value,
                       LAG(end_value) OVER (PARTITION BY portfolio_id ORDER BY month) AS prev_end
                FROM mv_monthly_performance) m
            WHERE m.prev_end IS NOT NULL AND m.start_value <> m.prev_end)
         + (SELECT COUNT(*)
            FROM v_portfolio_summary s
            JOIN mv_monthly_performance m
              ON m.portfolio_id = s.portfolio_id
             AND m.month = (SELECT MAX(month) FROM mv_monthly_performance)
            WHERE ABS(m.end_value - s.total_value) > 0.01)

    UNION ALL
    -- 5. compounding the monthly returns gives the total return since
    --    inception (tolerance 0.01 percentage points, for rounding)
    SELECT 5, 'Compounded monthly returns = total return',
           (SELECT COUNT(*) FROM (
                SELECT portfolio_id,
                       100 * (EXP(SUM(LN(1 + portfolio_return_pct / 100))) - 1) AS compounded
                FROM mv_monthly_performance
                GROUP BY portfolio_id) c
            JOIN v_portfolio_summary s ON s.portfolio_id = c.portfolio_id
            WHERE ABS(c.compounded - s.total_return_pct) > 0.01)

    UNION ALL
    -- 6. the yearly summary covers every client-month exactly once
    SELECT 6, 'Yearly summary covers every client-month',
           ABS((SELECT SUM(months) FROM v_client_yearly_summary)
             - (SELECT COUNT(DISTINCT (p.client_id, m.month))
                FROM mv_monthly_performance m
                JOIN portfolios p ON p.portfolio_id = m.portfolio_id))

    UNION ALL
    -- 7. privileges are as designed (count every one that is wrong)
    SELECT 7, 'Role privileges as designed',
           (SELECT COUNT(*) FROM (VALUES
                ('pd_analyst', 'trades',          'SELECT', TRUE),
                ('pd_analyst', 'trades',          'INSERT', TRUE),
                ('pd_analyst', 'trades',          'DELETE', FALSE),
                ('pd_analyst', 'holdings',        'UPDATE', FALSE),
                ('pd_analyst', 'clients',         'UPDATE', FALSE),
                ('pd_manager', 'clients',         'UPDATE', TRUE),
                ('pd_manager', 'trades',          'INSERT', FALSE),
                ('pd_client',  'trades',          'SELECT', FALSE),
                ('pd_client',  'clients',         'SELECT', FALSE),
                ('pd_client',  'v_portfolio_summary', 'SELECT', FALSE),
                ('pd_client',  'v_my_portfolios', 'SELECT', TRUE)
            ) AS v(role_name, object_name, privilege, should_have)
            WHERE has_table_privilege(v.role_name, 'portfoliodesk.' || v.object_name, v.privilege)
                  <> v.should_have)
)
SELECT check_no, check_name, problem_rows,
       CASE WHEN problem_rows = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM problems
ORDER BY check_no;
