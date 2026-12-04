"""Generate simulated employees, clients, portfolios and trades.

- A fixed random seed means every teammate gets exactly the same data.
- Every trade is on a real trading day, at that day's close_price.
- Early trades are mostly BUYs; SELLs become more likely over time.
- Cash and positions are tracked in Python, so we never spend more
  cash than the portfolio has and never sell more than it holds.
- Trades are inserted in date order. We never write to `holdings`:
  the trigger from sql/04_holdings_trigger.sql maintains it.

Safe to re-run: the simulated tables are emptied first.
Run after load_prices.py (it needs daily_prices).
"""
from decimal import Decimal
import random

from db import get_connection

SEED = 513

EMPLOYEES = [
    # (full_name, email, role)
    ("Sarah Whitfield", "s.whitfield@companyabc.com", "PORTFOLIO_MANAGER"),
    ("Marcus Lee",      "m.lee@companyabc.com",       "PORTFOLIO_MANAGER"),
    ("Priya Nair",      "p.nair@companyabc.com",      "ANALYST"),
    ("Tom Alvarez",     "t.alvarez@companyabc.com",   "ANALYST"),
    ("Grace Kim",       "g.kim@companyabc.com",       "ANALYST"),
]

CLIENTS = [
    # (client_name, email, risk_profile, onboard_date)
    ("Harbor Point Family Trust",   "office@harborpoint.example.com", "CONSERVATIVE", "2024-11-01"),
    ("Elena Marsh",                 "elena.marsh@example.com",        "MODERATE",     "2024-11-04"),
    ("Redwood Ventures LLC",        "invest@redwood.example.com",     "AGGRESSIVE",   "2024-11-11"),
    ("Daniel Okafor",               "d.okafor@example.com",           "MODERATE",     "2024-12-02"),
    ("St. Brendan Endowment Fund",  "finance@stbrendan.example.org",  "CONSERVATIVE", "2025-01-06"),
]

PORTFOLIOS = [
    # (client_email, manager_email, portfolio_name, strategy, inception_date, initial_cash, n_trades)
    ("office@harborpoint.example.com", "s.whitfield@companyabc.com", "Income Core",          "INCOME",   "2024-11-04", 1500000, 42),
    ("office@harborpoint.example.com", "m.lee@companyabc.com",       "Balanced Reserve",     "BALANCED", "2024-11-18",  750000, 38),
    ("elena.marsh@example.com",        "s.whitfield@companyabc.com", "Balanced Growth",      "BALANCED", "2024-11-11",  400000, 35),
    ("elena.marsh@example.com",        "m.lee@companyabc.com",       "Value Select",         "VALUE",    "2025-01-13",  250000, 40),
    ("invest@redwood.example.com",     "s.whitfield@companyabc.com", "Tech Growth",          "GROWTH",   "2024-11-18", 1000000, 36),
    ("invest@redwood.example.com",     "m.lee@companyabc.com",       "Opportunistic Growth", "GROWTH",   "2025-02-03",  600000, 37),
    ("d.okafor@example.com",           "m.lee@companyabc.com",       "Core Value",           "VALUE",    "2024-12-09",  350000, 34),
    ("finance@stbrendan.example.org",  "s.whitfield@companyabc.com", "Endowment Income",     "INCOME",   "2025-01-13", 2000000, 38),
]

# Which stocks each strategy trades (SPY is the benchmark, not traded)
UNIVERSE = {
    "GROWTH":   ["AAPL", "MSFT", "NVDA", "ORCL", "AMZN", "TSLA", "HD", "NKE", "GE", "CAT", "GS"],
    "VALUE":    ["JPM", "BAC", "WFC", "MS", "GS", "CVX", "XOM", "COP", "EOG", "SLB",
                 "CAT", "HON", "UPS", "PFE", "MRK"],
    "INCOME":   ["JNJ", "PFE", "MRK", "ABBV", "XOM", "CVX", "JPM", "MCD", "HD", "UPS", "CSCO", "HON"],
    "BALANCED": None,  # None = every stock
}

BUY_SIZE = (0.02, 0.06)   # each BUY targets 2-6% of the portfolio's initial cash
SELL_FRACTIONS = [Decimal("0.25"), Decimal("0.5"), Decimal("1")]  # sell part or all of a position


def sell_probability(progress):
    """Chance that a trade is a SELL, given how far through the timeline we are (0..1).

    No sells in the first 30% of trades, then rising from 10% to 50%.
    """
    if progress < 0.3:
        return 0.0
    return 0.1 + 0.4 * (progress - 0.3) / 0.7


def simulate_portfolio(rng, p, prices, trading_days, stocks):
    """Return a list of trade dicts for one portfolio, in date order."""
    cash = Decimal(p["initial_cash"])
    held = {}  # ticker -> shares currently held
    universe = UNIVERSE[p["strategy"]] or stocks

    days = [d for d in trading_days if d >= p["inception_date"]]
    trade_days = sorted(rng.sample(days, p["n_trades"]))

    trades = []
    for i, day in enumerate(trade_days):
        fee = Decimal(rng.randint(100, 500)) / 100  # $1.00 - $5.00
        want_sell = rng.random() < sell_probability(i / len(trade_days))

        # Try the side we want first; fall back to the other if it is not possible
        for side in (["SELL", "BUY"] if want_sell else ["BUY", "SELL"]):
            if side == "BUY":
                ticker = rng.choice(universe)
                price = prices[(ticker, day)]
                target = Decimal(str(round(rng.uniform(*BUY_SIZE), 4))) * Decimal(p["initial_cash"])
                budget = min(target, cash - fee)
                qty = int(budget // price) if budget > 0 else 0
                if qty < 1:
                    continue  # cannot afford even one share
                cash -= qty * price + fee
            else:
                positions = sorted(t for t, q in held.items() if q > 0)
                if not positions:
                    continue  # nothing to sell
                ticker = rng.choice(positions)
                price = prices[(ticker, day)]
                qty = max(1, int(held[ticker] * rng.choice(SELL_FRACTIONS)))
                if qty * price < fee:
                    continue  # proceeds would not cover the fee
                cash += qty * price - fee

            held[ticker] = held.get(ticker, 0) + (qty if side == "BUY" else -qty)
            trades.append({"date": day, "ticker": ticker, "side": side,
                           "qty": qty, "price": price, "fee": fee})
            break
        else:
            print(f"  warning: no possible trade for {p['name']} on {day}")

    return trades, cash


def main():
    rng = random.Random(SEED)
    conn = get_connection()
    cur = conn.cursor()

    # Start clean so the script can be re-run (RESTART IDENTITY resets the IDs to 1)
    cur.execute("TRUNCATE trades, holdings, portfolios, clients, employees RESTART IDENTITY")

    # --- employees and clients ---------------------------------------
    cur.executemany("INSERT INTO employees (full_name, email, role) VALUES (%s, %s, %s)", EMPLOYEES)
    cur.executemany(
        "INSERT INTO clients (client_name, email, risk_profile, onboard_date) VALUES (%s, %s, %s, %s)",
        CLIENTS,
    )

    cur.execute("SELECT email, employee_id FROM employees")
    employee_id = dict(cur.fetchall())
    cur.execute("SELECT employee_id FROM employees WHERE role = 'ANALYST' ORDER BY employee_id")
    analysts = [row[0] for row in cur.fetchall()]
    cur.execute("SELECT email, client_id FROM clients")
    client_id = dict(cur.fetchall())
    cur.execute("SELECT ticker, security_id, security_type FROM securities ORDER BY ticker")
    securities = cur.fetchall()
    security_id = {t: sid for t, sid, _ in securities}
    stocks = [t for t, _, kind in securities if kind == "STOCK"]

    # --- prices: (ticker, date) -> close_price, and the list of trading days
    cur.execute("""
        SELECT s.ticker, p.price_date, p.close_price
        FROM daily_prices p JOIN securities s USING (security_id)
    """)
    prices = {(t, d): c for t, d, c in cur.fetchall()}
    cur.execute("""
        SELECT p.price_date FROM daily_prices p JOIN securities s USING (security_id)
        WHERE s.ticker = 'SPY' ORDER BY p.price_date
    """)
    trading_days = [row[0] for row in cur.fetchall()]
    # Only use days on which every stock has a price
    trading_days = [d for d in trading_days if all((t, d) in prices for t in stocks)]

    # --- portfolios and their trades -----------------------------------
    all_trades = []
    print(f"{'portfolio':<22}{'trades':>7}{'buys':>6}{'sells':>6}{'initial_cash':>15}{'end_cash':>15}")
    for (c_email, m_email, name, strategy, inception, initial_cash, n_trades) in PORTFOLIOS:
        cur.execute("""
            INSERT INTO portfolios (client_id, manager_id, benchmark_id, portfolio_name,
                                    strategy, inception_date, initial_cash)
            VALUES (%s, %s, %s, %s, %s, %s, %s)
            RETURNING portfolio_id, inception_date
        """, (client_id[c_email], employee_id[m_email], security_id["SPY"], name,
              strategy, inception, initial_cash))
        pid, inception_date = cur.fetchone()

        p = {"name": name, "strategy": strategy, "inception_date": inception_date,
             "initial_cash": initial_cash, "n_trades": n_trades}
        trades, end_cash = simulate_portfolio(rng, p, prices, trading_days, stocks)
        for t in trades:
            t["portfolio_id"] = pid
            t["entered_by"] = rng.choice(analysts)
        all_trades.extend(trades)

        buys = sum(t["side"] == "BUY" for t in trades)
        print(f"{name:<22}{len(trades):>7}{buys:>6}{len(trades) - buys:>6}"
              f"{initial_cash:>15,.2f}{end_cash:>15,.2f}")

    # --- insert trades in date order; the trigger updates holdings -----
    all_trades.sort(key=lambda t: (t["date"], t["portfolio_id"]))
    for t in all_trades:
        cur.execute("""
            INSERT INTO trades (portfolio_id, security_id, entered_by, trade_date,
                                side, quantity, price, fees)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
        """, (t["portfolio_id"], security_id[t["ticker"]], t["entered_by"], t["date"],
              t["side"], t["qty"], t["price"], t["fee"]))

    conn.commit()

    cur.execute("SELECT COUNT(*) FROM trades")
    n_trades = cur.fetchone()[0]
    cur.execute("SELECT COUNT(*), COUNT(*) FILTER (WHERE quantity > 0) FROM holdings")
    n_holdings, n_open = cur.fetchone()
    print(f"\nInserted {n_trades} trades -> {n_holdings} holdings rows ({n_open} open positions)")

    cur.close()
    conn.close()


if __name__ == "__main__":
    main()
