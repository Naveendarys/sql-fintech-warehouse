"""Builds a deterministic synthetic fintech warehouse in PostgreSQL.

Usage: python3 build_db.py   (connection string from DATABASE_URL)
Data contains planted patterns so every analytical query has something to find:
referral chains, signup funnels, activity streaks and bursts of suspicious payments.
"""
import os
import random
from datetime import datetime, timedelta
from pathlib import Path

import psycopg

HERE = Path(__file__).parent
FMT = "%Y-%m-%d %H:%M:%S"
START = datetime(2025, 1, 1)
DSN = os.environ.get("DATABASE_URL", "postgresql://postgres:postgres@localhost:5432/postgres")
COUNTRIES = ["IN", "IN", "IN", "US", "UK", "SG"]
CHANNELS = ["organic", "ads", "referral", "partner"]
CATEGORIES = ["food", "travel", "shopping", "utilities", "entertainment"]


def fmt(dt):
    return dt.strftime(FMT)


def load(cur, table, columns, rows):
    with cur.copy(f"COPY {table} ({columns}) FROM STDIN") as copy:
        for row in rows:
            copy.write_row(row)


def build(dsn=DSN, visitors=3000, seed=42):
    rnd = random.Random(seed)
    conn = psycopg.connect(dsn, autocommit=True)
    conn.execute((HERE / "schema.sql").read_text())

    merchants = [(i, f"Merchant {i:02d}", CATEGORIES[i % len(CATEGORIES)]) for i in range(1, 41)]

    users, events, funnel_users = [], [], []
    event_id = 1
    for uid in range(1, visitors + 1):
        first_visit = START + timedelta(days=rnd.randint(0, 330), seconds=rnd.randint(0, 86399))
        # page view clusters, used for sessionization
        t = first_visit
        for _ in range(rnd.randint(1, 3)):
            for _ in range(rnd.randint(1, 5)):
                events.append((event_id, uid, "page_view", fmt(t)))
                event_id += 1
                t += timedelta(minutes=rnd.randint(1, 9))
            t += timedelta(minutes=rnd.randint(40, 600))
        stage_time = first_visit + timedelta(minutes=rnd.randint(2, 30))
        reached = ["page_view"]
        for step, p in (("signup", 0.62), ("kyc", 0.70), ("add_money", 0.75), ("first_txn", 0.80)):
            if rnd.random() > p:
                break
            stage_time += timedelta(hours=rnd.randint(1, 48))
            events.append((event_id, uid, step, fmt(stage_time)))
            event_id += 1
            reached.append(step)
            if step == "signup":
                signup_at = stage_time
        if "signup" in reached:
            funnel_users.append((uid, signup_at, "first_txn" in reached))

    user_rows = []
    for i, (uid, signup_at, _) in enumerate(funnel_users):
        referred_by = None
        if i > 20 and rnd.random() < 0.35:
            referred_by = rnd.choice(funnel_users[max(0, i - 200):i])[0]
        user_rows.append((uid, signup_at.strftime("%Y-%m-%d"), rnd.choice(COUNTRIES),
                          "referral" if referred_by else rnd.choice(CHANNELS[:2] + CHANNELS[3:]), referred_by))

    txns, tid = [], 1
    spent = {}
    for idx, (uid, signup_at, activated) in enumerate(funnel_users):
        if not activated:
            continue
        favourite = rnd.sample(range(1, 41), 4)
        times = []
        if idx % 17 == 0:  # streak users transact on consecutive days
            day = signup_at + timedelta(days=rnd.randint(1, 20))
            for _ in range(rnd.randint(5, 14)):
                times.append(day + timedelta(minutes=rnd.randint(0, 1000)))
                day += timedelta(days=1)
        for _ in range(rnd.randint(1, 12)):
            times.append(signup_at + timedelta(days=rnd.randint(1, 200), minutes=rnd.randint(0, 1400)))
        if idx % 53 == 0:  # burst of rapid payments, suspicious velocity
            base = signup_at + timedelta(days=rnd.randint(5, 100))
            for k in range(rnd.randint(5, 8)):
                times.append(base + timedelta(seconds=k * rnd.randint(20, 90)))
        for ts in times:
            amount = round(max(20.0, rnd.lognormvariate(5.6, 0.7)), 2)
            if idx % 71 == 0 and rnd.random() < 0.08:
                amount = round(amount * rnd.randint(15, 30), 2)  # outlier amounts
            status = rnd.choices(["SUCCESS", "FAILED", "REFUNDED"], [0.88, 0.08, 0.04])[0]
            txns.append((tid, uid, rnd.choice(favourite), amount, status, fmt(ts)))
            tid += 1
            if status == "SUCCESS":
                spent[uid] = spent.get(uid, 0) + amount
    txns.sort(key=lambda r: r[5])
    txns = [(i + 1,) + r[1:] for i, r in enumerate(txns)]
    with conn.transaction(), conn.cursor() as cur:
        load(cur, "merchants", "merchant_id, name, category", merchants)
        load(cur, "users", "user_id, signup_date, country, channel, referred_by", user_rows)
        load(cur, "transactions", "txn_id, user_id, merchant_id, amount, status, created_at", txns)
        load(cur, "events", "event_id, user_id, event_type, ts", events)
        load(cur, "accounts", "user_id, balance",
             [(u[0], round(5000 + spent.get(u[0], 0), 2)) for u in user_rows])
        cur.execute("SELECT setval(pg_get_serial_sequence('transactions', 'txn_id'), %s)", (len(txns),))
        cur.execute((HERE / "indexes.sql").read_text())
        cur.execute((HERE / "triggers.sql").read_text())  # after bulk load, so history is not re-debited
    conn.execute("ANALYZE")
    return conn


if __name__ == "__main__":
    c = build()
    for table in ("users", "merchants", "accounts", "transactions", "events"):
        print(table, c.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0])
