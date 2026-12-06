import os

import pymysql


def connect() -> pymysql.connections.Connection:
    """Open a new connection using the DB_* environment variables."""
    return pymysql.connect(
        host=os.environ.get('DB_HOST', '127.0.0.1'),
        port=int(os.environ.get('DB_PORT', '3306')),
        user=os.environ.get('DB_USER', 'domaincheck'),
        password=os.environ.get('DB_PASSWORD', ''),
        database=os.environ.get('DB_NAME', 'domaincheck'),
        connect_timeout=5,
    )


def lookup(domain: str) -> int | None:
    """Return how many times the domain was blocked, or None if it isn't on the list."""
    connection = connect()
    try:
        with connection.cursor() as cursor:
            cursor.execute('SELECT hits FROM domains WHERE domain = %s', (domain,))
            row = cursor.fetchone()
    finally:
        connection.close()
    return row[0] if row else None
