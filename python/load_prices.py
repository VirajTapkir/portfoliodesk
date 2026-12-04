"""Download 2 years of daily prices and load them into daily_prices.

Steps:
  1. Download Close, Adj Close and Volume for all tickers in `securities`
     from yfinance (auto_adjust=False so we get both Close and Adj Close).
  2. Empty stg_prices and bulk-insert the raw values as text.
  3. Run sql/03_transform_prices.sql, which cleans and casts the data
     into daily_prices (all cleaning is done in SQL, not pandas).
  4. Print the number of price rows per ticker.

The date window is fixed (not "today minus 2 years") so every teammate
downloads the same trading days and gets the same simulated trades.
Safe to re-run.
"""
from pathlib import Path
import time
import warnings

import pandas as pd
import yfinance as yf
from psycopg2.extras import execute_values

from db import get_connection

START_DATE = "2024-11-01"
END_DATE = "2026-10-31"  # inclusive; yfinance's `end` is exclusive, see below
TRANSFORM_SQL = Path(__file__).resolve().parent.parent / "sql" / "03_transform_prices.sql"
MAX_ATTEMPTS = 3

# yfinance triggers harmless pandas deprecation warnings; hide them
warnings.filterwarnings("ignore", message=".*inplace keyword.*")


def to_text(value):
    """Turn a raw value into text for stg_prices; missing values become NULL."""
    if pd.isna(value):
        return None
    return str(value)


def download(tickers):
    """Download prices, retrying tickers that come back empty.

    Yahoo often times out when many tickers are requested in parallel, and
    yfinance then reports them as 'possibly delisted'. So we download one at
    a time (threads=False) and retry any ticker with no data.
    Returns a long DataFrame: Date, Ticker, Close, Adj Close, Volume.
    """
    end_exclusive = (pd.Timestamp(END_DATE) + pd.Timedelta(days=1)).strftime("%Y-%m-%d")
    frames = []
    pending = list(tickers)

    for attempt in range(1, MAX_ATTEMPTS + 1):
        data = yf.download(
            pending,
            start=START_DATE,
            end=end_exclusive,
            auto_adjust=False,
            threads=False,
            progress=False,
        )
        # yfinance returns wide columns (field, ticker); reshape to one row per ticker per day
        long = data[["Close", "Adj Close", "Volume"]].stack(level="Ticker").reset_index()
        got = set(long.loc[long["Close"].notna(), "Ticker"])
        frames.append(long[long["Ticker"].isin(got)])

        pending = [t for t in pending if t not in got]
        if not pending:
            break
        print(f"Attempt {attempt}: no data for {pending}, retrying ...")
        time.sleep(5)

    if pending:
        raise RuntimeError(f"Could not download prices for {pending} after {MAX_ATTEMPTS} attempts")
    return pd.concat(frames, ignore_index=True)


def main():
    conn = get_connection()
    cur = conn.cursor()

    # 1. Download every ticker we have in the securities table
    cur.execute("SELECT ticker FROM securities ORDER BY ticker")
    tickers = [row[0] for row in cur.fetchall()]
    print(f"Downloading {len(tickers)} tickers from {START_DATE} to {END_DATE} ...")

    long = download(tickers)

    rows = [
        (
            r["Ticker"],
            r["Date"].strftime("%Y-%m-%d"),
            to_text(r["Close"]),
            to_text(r["Adj Close"]),
            to_text(r["Volume"]),
        )
        for _, r in long.iterrows()
    ]
    print(f"Downloaded {len(rows)} raw rows.")

    # 2. Reload the staging table in one bulk insert
    cur.execute("TRUNCATE stg_prices")
    execute_values(
        cur,
        "INSERT INTO stg_prices (ticker, price_date, close, adj_close, volume) VALUES %s",
        rows,
        page_size=1000,
    )

    # 3. Clean and cast into daily_prices in SQL
    cur.execute(TRANSFORM_SQL.read_text())
    print(f"Inserted {cur.rowcount} new rows into daily_prices.")
    conn.commit()

    # 4. Row count per ticker
    cur.execute("""
        SELECT s.ticker, COUNT(p.price_date), MIN(p.price_date), MAX(p.price_date)
        FROM securities s
        LEFT JOIN daily_prices p ON p.security_id = s.security_id
        GROUP BY s.ticker
        ORDER BY s.ticker
    """)
    print(f"\n{'ticker':<7}{'rows':>6}  first_date  last_date")
    for ticker, n, first, last in cur.fetchall():
        print(f"{ticker:<7}{n:>6}  {first}  {last}")

    cur.close()
    conn.close()


if __name__ == "__main__":
    main()
