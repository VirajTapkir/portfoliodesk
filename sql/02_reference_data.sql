-- =====================================================================
-- PortfolioDesk: reference data
-- 6 GICS sectors x 5 stocks, plus SPY (benchmark ETF, no sector).
-- Safe to re-run: ON CONFLICT DO NOTHING skips rows that already exist.
-- =====================================================================

SET search_path TO portfoliodesk;

-- ---------------------------------------------------------------------
-- Sectors
-- ---------------------------------------------------------------------
INSERT INTO sectors (sector_name) VALUES
    ('Information Technology'),
    ('Financials'),
    ('Health Care'),
    ('Consumer Discretionary'),
    ('Energy'),
    ('Industrials')
ON CONFLICT (sector_name) DO NOTHING;

-- ---------------------------------------------------------------------
-- Securities
-- We look up sector_id by name instead of hard-coding the numbers,
-- so the script does not depend on the order the sectors were created.
-- ---------------------------------------------------------------------
INSERT INTO securities (ticker, company_name, sector_id, security_type)
SELECT v.ticker, v.company_name, s.sector_id, 'STOCK'
FROM (VALUES
    -- Information Technology
    ('AAPL', 'Apple Inc.',                    'Information Technology'),
    ('MSFT', 'Microsoft Corporation',         'Information Technology'),
    ('NVDA', 'NVIDIA Corporation',            'Information Technology'),
    ('ORCL', 'Oracle Corporation',            'Information Technology'),
    ('CSCO', 'Cisco Systems, Inc.',           'Information Technology'),
    -- Financials
    ('JPM',  'JPMorgan Chase & Co.',          'Financials'),
    ('BAC',  'Bank of America Corporation',   'Financials'),
    ('GS',   'The Goldman Sachs Group, Inc.', 'Financials'),
    ('MS',   'Morgan Stanley',                'Financials'),
    ('WFC',  'Wells Fargo & Company',         'Financials'),
    -- Health Care
    ('JNJ',  'Johnson & Johnson',             'Health Care'),
    ('UNH',  'UnitedHealth Group Inc.',       'Health Care'),
    ('PFE',  'Pfizer Inc.',                   'Health Care'),
    ('MRK',  'Merck & Co., Inc.',             'Health Care'),
    ('ABBV', 'AbbVie Inc.',                   'Health Care'),
    -- Consumer Discretionary
    ('AMZN', 'Amazon.com, Inc.',              'Consumer Discretionary'),
    ('TSLA', 'Tesla, Inc.',                   'Consumer Discretionary'),
    ('HD',   'The Home Depot, Inc.',          'Consumer Discretionary'),
    ('MCD',  'McDonald''s Corporation',       'Consumer Discretionary'),
    ('NKE',  'NIKE, Inc.',                    'Consumer Discretionary'),
    -- Energy
    ('XOM',  'Exxon Mobil Corporation',       'Energy'),
    ('CVX',  'Chevron Corporation',           'Energy'),
    ('COP',  'ConocoPhillips',                'Energy'),
    ('SLB',  'SLB N.V.',                      'Energy'),
    ('EOG',  'EOG Resources, Inc.',           'Energy'),
    -- Industrials
    ('CAT',  'Caterpillar Inc.',              'Industrials'),
    ('BA',   'The Boeing Company',            'Industrials'),
    ('HON',  'Honeywell International Inc.',  'Industrials'),
    ('UPS',  'United Parcel Service, Inc.',   'Industrials'),
    ('GE',   'GE Aerospace',                  'Industrials')
) AS v (ticker, company_name, sector_name)
JOIN sectors s ON s.sector_name = v.sector_name
ON CONFLICT (ticker) DO NOTHING;

-- SPY is the benchmark for every portfolio; ETFs may have no sector
INSERT INTO securities (ticker, company_name, sector_id, security_type)
VALUES ('SPY', 'SPDR S&P 500 ETF Trust', NULL, 'ETF')
ON CONFLICT (ticker) DO NOTHING;

-- Check: 5 stocks per sector, and SPY on its own
SELECT COALESCE(s.sector_name, '(none - ETF)') AS sector,
       COUNT(*)                                AS securities,
       STRING_AGG(sec.ticker, ', ' ORDER BY sec.ticker) AS tickers
FROM securities sec
LEFT JOIN sectors s ON s.sector_id = sec.sector_id
GROUP BY s.sector_name
ORDER BY s.sector_name NULLS LAST;
