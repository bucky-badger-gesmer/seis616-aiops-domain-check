# Domain Check: AIDev-AIOps Project

SEIS 616 AIOps project. A small website that tells you whether a domain is a known ad or tracker, using domains blocked by my home Pi-hole. It runs on AWS, is built with Terraform, and is looked after by two AI agents running on Amazon Ergo through Amazon Bedrock. I approve every change they suggest.

Work in progress.

## The website (`app/`)

A Flask app backed by MySQL. Each lookup is one query against the `domains` table, which holds the 1,561 domains my Pi-hole blocked (from `app/data/blocked-domains.csv`).

| Path | What it does |
| --- | --- |
| `/` | Lookup form. `/?domain=doubleclick.net` checks a domain; full links also work. |
| `/health` | Load balancer health check. Returns `ok` without touching the database. |

The database connection comes from environment variables: `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`.

### Run it locally

Needs [uv](https://docs.astral.sh/uv/) and a container runtime (Podman or Docker) for MySQL.

```bash
cd app
podman run -d --name dc-mysql -p 13306:3306 \
  -e MYSQL_ROOT_PASSWORD=rootpw -e MYSQL_DATABASE=domaincheck \
  -e MYSQL_USER=domaincheck -e MYSQL_PASSWORD=localpw \
  docker.io/library/mysql:8.4

export DB_HOST=127.0.0.1 DB_PORT=13306 DB_PASSWORD=localpw
uv run seed                                         # create the table and load the domains
uv run gunicorn --bind 127.0.0.1:8080 domain_check.app:app
```

Open http://127.0.0.1:8080. Run the tests with `uv run pytest`.
