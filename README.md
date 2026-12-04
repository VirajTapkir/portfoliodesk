# PortfolioDesk

FE 513 (Financial Lab: Database Design) final project, Team Savepoint.

PortfolioDesk is a PostgreSQL database for the Financial Analysis department of the fictional
Company ABC. It stores securities, daily prices, clients, portfolios, trades and holdings for
portfolio monitoring. All tables live in the `portfoliodesk` schema.

This README covers **Project Update 2**: real prices, simulated clients and trades, the holdings
trigger, and the data-validation checks.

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
  python/
    db.py                   one connection helper that reads .env
    load_prices.py          downloads prices with yfinance and loads them
    simulate_trades.py      creates employees, clients, portfolios and trades
  report/
    update2.tex             Project Update 2 report (LaTeX source)
    FE513_Update_2_Report.pdf  compiled report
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

This takes about a minute (most of it is the price download) and runs, in order:

| Step | File | What it does |
|---|---|---|
| 1 | `sql/01_schema.sql` | Drops the `portfoliodesk` schema and recreates every table |
| 2 | `sql/02_reference_data.sql` | Inserts the sectors, 30 stocks and SPY |
| 3 | `python/load_prices.py` + `sql/03_transform_prices.sql` | Loads 2 years of daily prices |
| 4 | `sql/04_holdings_trigger.sql` | Creates the holdings trigger and runs its tests (rolled back) |
| 5 | `python/simulate_trades.py` | Creates the simulated people, portfolios and trades |
| 6 | `sql/05_validation.sql` | Runs the data checks; every line of the scoreboard should say PASS |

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

### Smoke test (`00_smoke_test.sql`)

These are the Update 1 sample rows. They use hard-coded IDs, so only run them right after
`01_schema.sql` on an empty schema. They are not part of `run_all.sh`.
