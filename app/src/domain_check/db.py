import os
import threading

import pymysql

# Each gunicorn worker thread keeps one open connection and reuses it, instead
# of paying a TCP and MySQL login handshake on every request.
_local = threading.local()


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


def _connection() -> pymysql.connections.Connection:
    """Return this thread's connection, reconnecting if it was dropped."""
    connection = getattr(_local, 'connection', None)
    if connection is None:
        connection = _local.connection = connect()
        # Autocommit so each read sees current data, not a stale snapshot.
        connection.autocommit(True)
    else:
        connection.ping(reconnect=True)
    return connection


def lookup(domain: str) -> int | None:
    """Return how many times the domain was blocked, or None if it isn't on the list."""
    try:
        with _connection().cursor() as cursor:
            cursor.execute('SELECT hits FROM domains WHERE domain = %s', (domain,))
            row = cursor.fetchone()
    except pymysql.err.OperationalError:
        # Drop a broken connection so the next request opens a fresh one.
        _local.connection = None
        raise
    return row[0] if row else None
