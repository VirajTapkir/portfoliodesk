-- =====================================================================
-- PortfolioDesk: clean stg_prices (raw text) into daily_prices (typed)
--
-- stg_prices is filled by python/load_prices.py with the raw yfinance
-- values, all stored as TEXT. Every cleaning step happens here:
--   1. trim and match each ticker to securities to get security_id
--   2. cast the text columns to DATE / NUMERIC / BIGINT
--   3. skip rows with a missing, NaN, zero or negative price
--   4. insert, skipping (security_id, price_date) pairs we already have
-- Safe to re-run: ON CONFLICT DO NOTHING never creates duplicates.
-- =====================================================================

SET search_path TO portfoliodesk;

INSERT INTO daily_prices (security_id, price_date, close_price, adj_close, volume)
SELECT
    sec.security_id,
    c.price_date,
    c.close_price,
    c.adj_close,
    c.volume
FROM (
    -- Step 2: cast the raw text to proper types.
    -- NULLIF(..., '') turns empty strings into NULL before casting.
    -- Volume goes through NUMERIC first because yfinance may send it
    -- as '65276700.0', which cannot be cast straight to BIGINT.
    SELECT
        UPPER(TRIM(ticker))                              AS ticker,
        CAST(TRIM(price_date) AS DATE)                   AS price_date,
        ROUND(CAST(NULLIF(TRIM(close), '')     AS NUMERIC), 4) AS close_price,
        ROUND(CAST(NULLIF(TRIM(adj_close), '') AS NUMERIC), 4) AS adj_close,
        CAST(CAST(NULLIF(TRIM(volume), '') AS NUMERIC) AS BIGINT) AS volume
    FROM stg_prices
) AS c
-- Step 1: only keep tickers we know about, and look up their security_id
JOIN securities sec ON sec.ticker = c.ticker
-- Step 3: drop bad prices. In PostgreSQL 'NaN' counts as greater than
-- every number, so "> 0" alone would not catch it; we exclude it explicitly.
WHERE c.close_price IS NOT NULL
  AND c.adj_close   IS NOT NULL
  AND c.close_price <> 'NaN'
  AND c.adj_close   <> 'NaN'
  AND c.close_price > 0
  AND c.adj_close   > 0
-- Step 4: never insert the same security and day twice
ON CONFLICT (security_id, price_date) DO NOTHING;
