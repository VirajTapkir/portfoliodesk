"""One shared database connection helper for all PortfolioDesk scripts.

Reads PGHOST, PGPORT, PGDATABASE, PGUSER and PGPASSWORD from the .env file
in the project root, and sets search_path so every query uses the
portfoliodesk schema without prefixing table names.
"""
from pathlib import Path
import os

import psycopg2
from dotenv import load_dotenv

# .env lives one folder above python/
load_dotenv(Path(__file__).resolve().parent.parent / ".env")


def get_connection():
    """Return a new psycopg2 connection to the portfoliodesk schema."""
    conn = psycopg2.connect(
        host=os.getenv("PGHOST", "localhost"),
        port=os.getenv("PGPORT", "5432"),
        dbname=os.getenv("PGDATABASE", "portfoliodesk"),
        user=os.getenv("PGUSER"),
        password=os.getenv("PGPASSWORD"),
        options="-c search_path=portfoliodesk",
    )
    return conn
