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

## Infrastructure (`infra/`)

### Stage 1: everything on one server (anti-pattern)

```
Browser ──► EC2 t3.micro (public subnet)
            ├── gunicorn + Flask on port 80
            └── MySQL 8.4 on localhost
```

One instance runs the app and its database, with no load balancer and no Auto Scaling. If it fails or gets busy, the whole site goes with it. This is the design the AI coding agent reviews.

- The network is already two Availability Zones, each with a public and a private subnet. Stage 1 uses one public subnet.
- At boot, `infra/user_data/single_server.sh.tftpl` installs MySQL 8.4, sets random passwords on the instance, clones this repo, installs the app with uv and loads the domains. Progress is in `/var/log/cloud-init-output.log`.
- No SSH. Connect with Session Manager: `aws ssm start-session --target <web_instance_id>`.

## Pipeline (`bootstrap/`, `pipeline/`)

```
git push ──► Source ──► Review ──► Plan ──► Approval (email) ──► Apply
                        AI agent   read-only role                applies the approved plan
                        (Ergo)
```

- **Review** is the AI coding agent: `review/review.py` sends every file in `infra/` to Amazon Ergo (`us.amazon.ergo-1.0`) on Amazon Bedrock with the prompt in `review/prompt.md`, and asks for a Well-Architected review of anti-patterns visible in the code. The full review is in the `AICodeReview` build log; its one-line verdict goes into the approval email. Findings never fail the build: the person approving decides.
- **Plan** runs `terraform plan` on `infra/` with a read-only role, so nothing in AWS changes until someone approves.
- **Approval** emails the commit ID, the AI review's verdict and the plan summary (for example `Plan: 3 to add, 0 to change, 0 to destroy.`).
- **Apply** runs `terraform apply` on the exact plan that was approved. If anything changed in between, Terraform rejects the stale plan.
- Terraform state for `infra/` lives in S3 (`domain-check-tfstate-<account-id>`) with S3 native locking.

`bootstrap/` creates the pipeline, the three CodeBuild projects and their roles, the state and artifact buckets, and the approval email topic. It is applied once by hand and keeps its own state locally. It reuses an existing GitHub connection, looked up by name.

### Run the AI review locally

```bash
export AWS_REGION=us-east-1
# If your profile uses `aws login`, export its credentials first:
eval "$(aws configure export-credentials --profile <your-profile> --format env)"
uv run --script review/review.py          # BEDROCK_MODEL_ID picks another model
```

### Set it up

```bash
export AWS_PROFILE=<your-profile>
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # set approval_email
terraform init
terraform apply
```

AWS emails a subscription confirmation to `approval_email`; click the link or approval requests won't arrive. Creating the pipeline starts its first run on the latest commit.
