#!/usr/bin/env bash
# =====================================================================
# PortfolioDesk: rebuild the whole database from scratch, in order.
#
#   bash run_all.sh
#
# Needs: a filled-in .env, the .venv with requirements installed,
# and psql (found on PATH, in $PSQL, or in the default PostgreSQL 16
# install folder on Windows). Safe to re-run: step 1 drops the schema.
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")"

# --- settings from .env (strip Windows line endings if present) --------
if [ ! -f .env ]; then
    echo "Missing .env - copy .env.example to .env and fill it in." >&2
    exit 1
fi
set -a
source <(sed 's/\r$//' .env)
set +a

# --- find psql and the venv's python ----------------------------------
if [ -z "${PSQL:-}" ]; then
    if command -v psql >/dev/null 2>&1; then
        PSQL=psql
    else
        PSQL="/c/Program Files/PostgreSQL/16/bin/psql.exe"
    fi
fi
if [ -x .venv/Scripts/python.exe ]; then
    PYTHON=.venv/Scripts/python.exe   # Windows
else
    PYTHON=.venv/bin/python           # macOS / Linux
fi

run_sql() {
    echo
    echo "=== $1"
    "$PSQL" -q -v ON_ERROR_STOP=1 -f "$1"
}

run_py() {
    echo
    echo "=== $1"
    "$PYTHON" "$1"
}

# --- 0. create the database if it does not exist yet ------------------
if ! "$PSQL" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$PGDATABASE'" | grep -q 1; then
    echo "=== creating database $PGDATABASE"
    "$PSQL" -d postgres -q -c "CREATE DATABASE $PGDATABASE"
fi

# --- 1-11. build everything in order ----------------------------------
run_sql sql/01_schema.sql            # drop + recreate all tables
run_sql sql/02_reference_data.sql    # sectors, 30 stocks, SPY
run_py  python/load_prices.py        # yfinance -> stg_prices -> daily_prices (runs 03_transform_prices.sql)
run_sql sql/04_holdings_trigger.sql  # trigger + its BEGIN/ROLLBACK tests
run_py  python/simulate_trades.py    # employees, clients, portfolios, trades (trigger fills holdings)
run_sql sql/05_validation.sql        # data checks, ends with a PASS/FAIL scoreboard
# Update 3: reports, roles and report checks
run_sql sql/06_daily_views.sql       # valuation, portfolio summary, trade blotter
run_sql sql/07_sector_exposure.sql   # weekly sector exposure function
run_sql sql/08_performance.sql       # monthly performance (materialized view) + yearly summary
run_sql sql/09_roles.sql             # roles, client views, BEGIN/ROLLBACK role tests
run_sql sql/10_report_checks.sql     # report checks, ends with a PASS/FAIL scoreboard

# --- final row counts --------------------------------------------------
echo
echo "=== final row counts"
"$PSQL" -q -c "
SET search_path TO portfoliodesk;
SELECT 'sectors' AS table_name, COUNT(*) AS row_count FROM sectors
UNION ALL SELECT 'securities',   COUNT(*) FROM securities
UNION ALL SELECT 'daily_prices', COUNT(*) FROM daily_prices
UNION ALL SELECT 'stg_prices',   COUNT(*) FROM stg_prices
UNION ALL SELECT 'employees',    COUNT(*) FROM employees
UNION ALL SELECT 'clients',      COUNT(*) FROM clients
UNION ALL SELECT 'portfolios',   COUNT(*) FROM portfolios
UNION ALL SELECT 'trades',       COUNT(*) FROM trades
UNION ALL SELECT 'holdings',     COUNT(*) FROM holdings
UNION ALL SELECT 'mv_monthly_performance', COUNT(*) FROM mv_monthly_performance;"

echo "Done."
