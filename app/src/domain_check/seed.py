"""Create the domains table and load the Pi-hole export into it.

Usage: uv run seed [path/to/blocked-domains.csv]
Safe to run more than once: existing rows are replaced.
"""

import csv
import sys
from pathlib import Path

from domain_check.db import connect
from domain_check.domains import normalize

DEFAULT_CSV = Path(__file__).resolve().parents[2] / 'data' / 'blocked-domains.csv'

CREATE_TABLE = """
CREATE TABLE IF NOT EXISTS domains (
    domain VARCHAR(253) NOT NULL PRIMARY KEY,
    hits INT UNSIGNED NOT NULL
)
"""


def read_rows(path: Path) -> tuple[list[tuple[str, int]], list[str]]:
    rows, skipped = [], []
    with path.open(newline='') as f:
        for record in csv.DictReader(f):
            domain = normalize(record['domain'])
            if domain is None:
                skipped.append(record['domain'])
            else:
                rows.append((domain, int(record['hits'])))
    return rows, skipped


def main() -> None:
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_CSV
    rows, skipped = read_rows(path)

    connection = connect()
    try:
        with connection.cursor() as cursor:
            cursor.execute(CREATE_TABLE)
            cursor.executemany('REPLACE INTO domains (domain, hits) VALUES (%s, %s)', rows)
            cursor.execute('SELECT COUNT(*) FROM domains')
            total = cursor.fetchone()[0]
        connection.commit()
    finally:
        connection.close()

    print(f'Loaded {len(rows)} domains from {path.name} ({total} in table).')
    for domain in skipped:
        print(f'Skipped, not a valid domain: {domain!r}')


if __name__ == '__main__':
    main()
