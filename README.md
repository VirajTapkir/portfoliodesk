# PortfolioDesk

FE 513 (Financial Lab: Database Design) final project, Team Savepoint.

PortfolioDesk is a PostgreSQL database for the Financial Analysis department of the fictional
Company ABC. It stores securities, daily prices, clients, portfolios, trades and holdings for
portfolio monitoring. All tables live in the `portfoliodesk` schema.

- **Project Update 2:** real prices, simulated clients and trades, the holdings trigger, and the
  data-validation checks.
- **Project Update 3:** the daily, weekly, monthly and yearly reports (views, functions and a
  materialized view), database roles, and checks for the reports.

## What's in the repo

```
portfoliodesk/
  README.md
  requirements.txt          Python packages (pinned versions)
  .env.example              template for your database login (copy to .env)
  run_all.sh                rebuilds everything from scratch, in order
  schema.sql                original Update 1 schema (kept for reference)
  er_diagram.png            ER diagram
  sql/
    00_smoke_test.sql       Update 1 sample rows; NOT part of run_all.sh
    01_schema.sql           drops and recreates the schema and all tables
    02_reference_data.sql   6 sectors, 30 stocks (5 per sector), SPY
    03_transform_prices.sql cleans stg_prices (raw text) into daily_prices
    04_holdings_trigger.sql trigger that keeps holdings in sync with trades, plus tests
    05_validation.sql       5 data checks, ending with a PASS/FAIL scoreboard
    06_daily_views.sql      DAILY: valuation, portfolio summary, trade blotter views
    07_sector_exposure.sql  WEEKLY: fn_sector_exposure (sector weights on any date)
    08_performance.sql      MONTHLY/YEARLY: performance vs SPY (materialized view), client summary
    09_roles.sql            roles (analyst, manager, client), client-only views, role tests
    10_report_checks.sql    7 checks on the reports, ending with a PASS/FAIL scoreboard
  python/
    db.py                   one connection helper that reads .env
    load_prices.py          downloads prices with yfinance and loads them
    simulate_trades.py      creates employees, clients, portfolios and trades
  report/
    update2.tex             Project Update 2 report (LaTeX source)
    FE513_Update_2_Report.pdf  compiled report
    update3.tex             Project Update 3 report (LaTeX source)
    FE513_Update_3_Report.pdf  compiled report
    figures/                screenshots used in the report
  screenshots/              original pgAdmin screenshots for Update 2
```

## Setup (once per teammate)

You need **PostgreSQL 16**, **Python 3.10+** and **Git Bash** (comes with Git for Windows).
All commands below are for Git Bash, run from the `portfoliodesk/` folder.

0. **Get the code**

   ```bash
   git clone https://github.com/VirajTapkir/portfoliodesk.git
   cd portfoliodesk
   ```

1. **Create the Python virtual environment and install the packages**

   ```bash
   python -m venv .venv
   .venv/Scripts/python -m pip install -r requirements.txt   # macOS/Linux: .venv/bin/python
   ```

   In VS Code, pick `portfoliodesk/.venv` with *Python: Select Interpreter*.

2. **Create your `.env`**

   ```bash
   cp .env.example .env
   ```

   Then put your own Postgres username and password in `.env`.
   `.env` is in `.gitignore`. **Never commit it.**

3. **Create the database** (optional: `run_all.sh` creates it if it is missing).
   In pgAdmin, or with psql:

   ```sql
   CREATE DATABASE portfoliodesk;
   ```

## Running everything

```bash
bash run_all.sh
```

This takes under a minute (most of it is the price download) and runs, in order:

| Step | File | What it does |
|---|---|---|
| 1 | `sql/01_schema.sql` | Drops the `portfoliodesk` schema and recreates every table |
| 2 | `sql/02_reference_data.sql` | Inserts the sectors, 30 stocks and SPY |
| 3 | `python/load_prices.py` + `sql/03_transform_prices.sql` | Loads 2 years of daily prices |
| 4 | `sql/04_holdings_trigger.sql` | Creates the holdings trigger and runs its tests (rolled back) |
| 5 | `python/simulate_trades.py` | Creates the simulated people, portfolios and trades |
| 6 | `sql/05_validation.sql` | Runs the data checks; every line of the scoreboard should say PASS |
| 7 | `sql/06_daily_views.sql` | Daily report views |
| 8 | `sql/07_sector_exposure.sql` | Weekly sector exposure function |
| 9 | `sql/08_performance.sql` | Monthly performance (materialized view) and yearly client summary |
| 10 | `sql/09_roles.sql` | Roles and grants, then role tests (rolled back) |
| 11 | `sql/10_report_checks.sql` | Report checks; every line of the scoreboard should say PASS |

It ends by printing the row count of every table. Every script is also safe to re-run on its own.

`run_all.sh` looks for `psql` on your PATH and otherwise uses
`C:\Program Files\PostgreSQL\16\bin\psql.exe`. If yours is somewhere else, run e.g.
`PSQL="/path/to/psql" bash run_all.sh`.

You can also open any `.sql` file in the pgAdmin Query Tool and run it there.

## How each part works

### Prices (`load_prices.py`, `03_transform_prices.sql`)

- Downloads Close, Adj Close and Volume for all 31 tickers with `yfinance` (`auto_adjust=False`).
- The window is **fixed at 2024-11-01 to 2026-10-31** (500 trading days) instead of
  "the last 2 years from today". That way every teammate gets the same trading days.
- The raw values go into `stg_prices` as text (truncated first, then one bulk
  `execute_values` insert).
- All cleaning happens in SQL (`03_transform_prices.sql`): match the ticker to `securities`,
  cast the types, skip null/NaN/non-positive prices, and
  `INSERT ... ON CONFLICT (security_id, price_date) DO NOTHING`.
- Yahoo sometimes times out and yfinance then reports a ticker as "possibly delisted".
  The script downloads one ticker at a time, retries empty tickers up to 3 times, and stops
  with an error if any ticker still has no data.
- Note: Yahoo recalculates `adj_close` after every dividend, so `adj_close` can differ
  slightly depending on the day you download. `close_price` does not change.

### Simulated data (`simulate_trades.py`)

- Fixed random seed (`SEED = 513`): everyone gets identical clients, portfolios and trades.
- 2 portfolio managers and 3 analysts; 5 clients (conservative, moderate, aggressive);
  8 portfolios (GROWTH / VALUE / INCOME / BALANCED), all benchmarked against SPY.
- 300 trades. Each strategy trades its own list of stocks (e.g. GROWTH trades tech names).
- Realism rules:
  - every trade is on a real trading day at that day's `close_price`
  - no SELLs in the first 30% of a portfolio's trades, then sells become more likely
  - cash is tracked in Python from `initial_cash`, so a portfolio never overspends
  - a portfolio never sells more shares than it holds
  - fees are $1.00 to $5.00 per trade, and `entered_by` is always an analyst
- Trades are inserted in date order. The script never writes to `holdings`; the trigger does.

### Holdings trigger (`04_holdings_trigger.sql`)

`trg_update_holdings()` runs **after every INSERT on `trades`**:

- **BUY:** upsert into `holdings`. Quantity is increased, and `avg_cost` becomes the weighted
  average `(old_qty * old_avg + qty * price) / new_qty`.
- **SELL:** if there is no position, or it is smaller than the quantity sold, it raises an
  exception and the trade is rolled back. Otherwise the quantity is reduced and `avg_cost`
  stays the same. A fully sold position keeps its row with quantity 0.
- `last_updated` is set to the trade date.
- Only INSERTs are handled: trades are treated as an append-only ledger.

The bottom of the file has tests inside `BEGIN ... ROLLBACK` (buy, second buy, partial sell,
rejected oversell), so running the file never changes your data.

### Validation (`05_validation.sql`)

1. Price rows per ticker, flagging any ticker with less than 95% of SPY's rows
2. Duplicate dates (in `stg_prices`) and missing dates (compared with SPY's calendar)
3. Every trade's price equals `close_price` on its trade date
4. Holdings recomputed from trades (BUY qty minus SELL qty) match `holdings` exactly
5. No portfolio's cash ever went negative (running balance:
   initial_cash - buys - fees + sells, checked trade by trade)

Each check lists its problem rows (they should be empty), and a final scoreboard shows PASS/FAIL.

### Daily reports (`06_daily_views.sql`)

- `v_portfolio_valuation`: each open position at the latest close price: market value, cost
  basis, unrealized gain/loss ($ and %) and weight in the portfolio.
- `v_portfolio_summary`: one row per portfolio: cash (initial_cash - buys - fees + sells),
  invested value, total value and total return since inception.
- `v_trade_blotter`: every trade with portfolio, client, ticker, sector and analyst names, gross
  amount and net cash impact.

### Weekly report (`07_sector_exposure.sql`)

`fn_sector_exposure(portfolio_id, as_of_date)` returns each sector's market value and weight.
Positions are rebuilt from `trades` up to that date, so it works for any past week (non-trading
days use the last trading day before). Example:

```sql
SELECT * FROM fn_sector_exposure(5, '2026-10-30');
```

### Monthly and yearly reports (`08_performance.sql`)

- `fn_portfolio_value(portfolio_id, date)`: cash + shares x close price on that date.
- `mv_monthly_performance` (**materialized view**): one row per portfolio per month: start and end
  value, portfolio return, SPY return and excess return. The first month starts from
  `initial_cash` on the inception date.
- `fn_monthly_performance(portfolio_id)`: the same rows for one portfolio.
- `v_client_yearly_summary`: one row per client per year: monthly returns compounded into a
  yearly return, compared with "every portfolio holds SPY instead", plus trades and fees.
  2024 and 2026 are partial years (see the `months` column).
- All returns are **price returns on `close_price`**, for the portfolios and for SPY. Trades use
  `close_price` and dividends are not credited to cash, so this keeps the comparison fair.
- After loading new prices or trades: `REFRESH MATERIALIZED VIEW mv_monthly_performance;`
- Re-running this file drops and rebuilds the materialized view, which removes its grants, so
  re-run `09_roles.sql` after it (`run_all.sh` does).

### Roles (`09_roles.sql`)

| Role | Can do | Cannot do |
|---|---|---|
| `pd_analyst` | read every table and report; INSERT trades | edit holdings, delete trades, change clients |
| `pd_manager` | read everything; INSERT/UPDATE clients and portfolios | enter trades |
| `pd_client` | read `v_my_portfolios`, `v_my_monthly_performance`, `v_my_yearly_summary` | read any table or other view |

- Each client has a role `pd_client_<client_id>` (a member of `pd_client`). The `v_my_...` views
  only return rows whose client matches the logged-in role, so a client sees only its own
  portfolios.
- The holdings trigger is `SECURITY DEFINER`, so an analyst's trade still updates `holdings`
  although analysts cannot write to `holdings` themselves.
- Roles belong to the whole PostgreSQL server; the file creates them only if they are missing.
  The demo roles are `NOLOGIN` and are tested with `SET ROLE` inside `BEGIN ... ROLLBACK`.

### Report checks (`10_report_checks.sql`)

1. Valuation = holdings x latest close price
2. Sector weights add up to 100% and to the invested value
3. Summary total value = `fn_portfolio_value` on the last day
4. Monthly values chain together and end at today's total value
5. Compounded monthly returns = total return since inception
6. The yearly summary covers every client-month exactly once
7. Every role has exactly the privileges in the table above

### Smoke test (`00_smoke_test.sql`)

These are the Update 1 sample rows. They use hard-coded IDs, so only run them right after
`01_schema.sql` on an empty schema. They are not part of `run_all.sh`.
