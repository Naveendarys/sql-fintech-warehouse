"""Builds the warehouse and prints every analytical query result."""
import re

from build_db import HERE, build

PROBE = ("EXPLAIN ANALYZE SELECT COUNT(*) FROM transactions WHERE user_id = 5 "
         "AND created_at BETWEEN '2025-03-01' AND '2025-04-01'")


def split_queries(text):
    parts = re.split(r"^-- (Q\d+\.)", text, flags=re.M)
    return [(parts[i] + parts[i + 1].split("\n", 1)[0], parts[i + 1].split("\n", 1)[1])
            for i in range(1, len(parts), 2)]


def plan(conn):
    return "\n".join(row[0] for row in conn.execute(PROBE).fetchall())


def main():
    conn = build()
    for title, sql in split_queries((HERE / "queries.sql").read_text()):
        print(f"\n{title}")
        cur = conn.execute(sql)
        print(" | ".join(d.name for d in cur.description))
        for row in cur.fetchall():
            print(" | ".join(str(v) for v in row))

    conn.execute("DROP INDEX idx_txn_user_time")
    print("\nQuery plan without the composite index\n" + plan(conn))
    conn.execute("CREATE INDEX idx_txn_user_time ON transactions(user_id, created_at)")
    print("\nQuery plan with the composite index\n" + plan(conn))
    conn.close()


if __name__ == "__main__":
    main()
