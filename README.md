# Domain Check: AIDev-AIOps Project

SEIS 616 AIOps project. A small website that tells you whether a domain is a known ad or tracker, using domains blocked by my home Pi-hole. It runs on AWS, is built with Terraform, and is looked after by two AI agents running on Amazon Ergo through Amazon Bedrock. I approve every change they suggest.

## Report

### Demo scenario

The demo shows both halves of the loop. At implementation, the AI code review flags the anti-pattern of one server with no scaling, and stage 2 fixes it. In operation, a load test sends a sudden traffic spike at 2 web servers. Errors pass 1% before Auto Scaling can add servers, the composite alarm fires, and the AIOps agent investigates and emails a suggested fix for me to approve or reject.

### What happened

The loop the brief asks for ran for real, four times: commit, AI coding agent review, manual approval, Terraform deploy, monitoring, alarm, AIOps agent suggestion, manual approval of the suggested change. Load came from `ab` (see Load test below).

| Step | What triggered it | What the AI suggested | What I did |
|---|---|---|---|
| Stage 1 | AI code review | "No load balancing or horizontal scaling" (high, Reliability): one server, so "host or AZ failure causes an outage" | Built stage 2 (`1432c98`): ALB, Auto Scaling web tier, separate MySQL server |
| Stage 2 | AI code review | `desired_capacity` would fight Auto Scaling on every apply | Added `ignore_changes` (`abee718`) |
| Load test 1, 369 req/s | `web-asg-at-max` alarm: 2 to 4 web servers, 90% CPU | Allow 8 servers, reuse database connections, t3.small database | Applied all 3 (`b8db5dd`) |
| Load test 2, about 1,450 req/s | `response-time-high`: p90 2 s at only 50% CPU | Scale on requests per server, not CPU; 5 gunicorn workers instead of 3; warm pool | Applied the first 2 (`647aa21`); skipped the warm pool as not worth it for this site |
| Load test 3, up to about 6,900 req/s | `5xx-errors` in the first 4 minutes, then `web-asg-at-max` | Keep more servers running or add a warm pool; the 8-server cap is the limit; the database (52% CPU) is "the next constraint, not yet the cause" | Stopped here: a known, explained trade-off between start-up delay and paying for idle servers |

From the first load test to the third, the site went from 369 to about 6,900 requests a second. Each agent investigation took 1 to 3 minutes. The agent reports are in `aiops/reports/` and the load test logs in `loadtest/results/`.

### Models and versions

| Part | Model or tool | Version |
|---|---|---|
| AI coding agent (pipeline Review stage) | Amazon Ergo on Amazon Bedrock, through the Converse API | `us.amazon.ergo-1.0` (foundation model `amazon.ergo-1.0`) |
| AIOps agent | Amazon Ergo in an Amazon Bedrock AgentCore harness, with its built-in shell and web_fetch tools | `us.amazon.ergo-1.0`; harness: 30 iterations, 600 s timeout, 16,000 max tokens, memory off |
| Infrastructure as code | Terraform, AWS provider, archive provider | Terraform 1.17.3 (pipeline); AWS provider 6.75.0; archive 2.8.1 |
| App | Python 3.13, Flask, gunicorn, PyMySQL; MySQL | MySQL 8.4 |
| Load | ApacheBench (`ab`) | 2.3 |
| Skills, MCP servers, knowledge bases | None | The AIOps agent uses only the harness's built-in shell and web_fetch tools |

Claude Code helped me write the code and this README.

### Prompts

- **AI coding agent:** `review/prompt.md`. It asks for a Well-Architected review of anti-patterns visible in the code, not guesses about traffic, as a one-line verdict plus at most 5 findings, each with the anti-pattern, the pattern to use instead and the Terraform change.
- **AIOps agent:** `aiops/prompt.md` is the system prompt. It tells the agent it is read-only, to base every claim on data it retrieved, to look at the whole system and find the bottleneck, and to suggest at most 3 changes, each with a pillar, pattern, anti-pattern, cost and risk. `aiops/handler.py` builds the user message: the alarm notification, the resource names and links to the Terraform files on GitHub.

### Well-Architected patterns and anti-patterns

| Anti-pattern found | Pattern applied | Pillar | Found by |
|---|---|---|---|
| Everything on one server, no scaling | Separate web and database tiers, load balancer across 2 AZs, Auto Scaling | Reliability, Performance efficiency | AI code review |
| Database password in code or state | Generated at apply time, stored write-only in SSM Parameter Store | Security | Design |
| Many alarms, many investigations | One composite alarm calls the agent | Operational excellence | Design |
| AI agent with broad access | Read-only role without SSM access; it only suggests, a person approves | Security | Design |
| New database connection on every request | Reuse one connection per worker | Performance efficiency | AIOps agent, test 1 |
| Scaling on CPU while requests queue | Scale on requests per server (`ALBRequestCountPerTarget`) | Performance efficiency | AIOps agent, test 2 |
| Too few workers for I/O-bound requests | More gunicorn workers | Performance efficiency | AIOps agent, test 2 |
| Cold start on every scale-out | Warm pool or higher minimum (not applied: cost) | Reliability, Cost optimization | AIOps agent, tests 2 and 3 |
| Single self-managed MySQL | Multi-AZ RDS with backups (deferred) | Reliability | AI code review, every run |

### Limits and what the agents got wrong

- The AIOps agent made two factual mistakes in test 2: it blamed server launch for errors that came from my laptop test, and it worried about CPU credit throttling on instances that use unlimited credits. Neither changed its main finding. This is why a person approves every suggestion.
- The AIOps agent did not recommend RDS, which I had expected. It went where the metrics pointed: the database was never the bottleneck, though it flagged it as the next one.
- A laptop could not generate enough load: an 80 ms round trip capped it near 850 requests a second, and the home router stalled. The load test moved to CodeBuild inside the region.
- Amazon Bedrock Agents, used in the course lab, is in maintenance mode and did not accept new agents in this account, so the AIOps agent uses AgentCore.
- Ergo's reported input token counts were unrealistically low, so I don't report token usage.

### Citations

- AWS Well-Architected Framework: https://docs.aws.amazon.com/wellarchitected/latest/framework/welcome.html
- Amazon Bedrock AgentCore: https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/what-is-bedrock-agentcore.html
- Terraform `aws_bedrockagentcore_harness`: https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/bedrockagentcore_harness
- EC2 Auto Scaling target tracking (including `ALBRequestCountPerTarget`): https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html
- EC2 Auto Scaling warm pools: https://docs.aws.amazon.com/autoscaling/ec2/userguide/ec2-auto-scaling-warm-pools.html
- Application Load Balancer CloudWatch metrics: https://docs.aws.amazon.com/elasticloadbalancing/latest/application/load-balancer-cloudwatch-metrics.html
- CloudWatch composite alarms: https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/Create_Composite_Alarm.html
- CodePipeline manual approvals: https://docs.aws.amazon.com/codepipeline/latest/userguide/approvals.html
- SSM Parameter Store: https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-parameter-store.html
- Terraform ephemeral resources: https://developer.hashicorp.com/terraform/language/resources/ephemeral
- Gunicorn, how many workers: https://gunicorn.org/design/
- ApacheBench: https://httpd.apache.org/docs/2.4/programs/ab.html

## Run the demo

Everything below runs from the repo root. Start at least 15 minutes before you need the site: the build takes about 9 minutes.

**1. Log in and build** (about 2 minutes to the approval, then 7 to a working site)

```bash
aws login --profile <your-profile>
export AWS_PROFILE=<your-profile>
aws codepipeline start-pipeline-execution --name domain-check
```

When the approval email arrives (about 2 minutes), open CodePipeline, `domain-check`, and click **Review**, then **Approve** on the Approval stage. About 7 minutes later the site is up. Get its address:

```bash
aws elbv2 describe-load-balancers --names domain-check \
  --query 'LoadBalancers[0].DNSName' --output text
```

Open `http://<that address>` and look up a domain.

**2. Start the load test** (the alarm fires about 6 minutes in)

```bash
loadtest/run.sh
```

It runs for 15 minutes and prints the results at the end. Leave it running.

**3. Watch it** while the load runs:

- **CloudWatch, Alarms:** `domain-check-site-degraded` turns red about 6 minutes in. Auto Scaling usually fixes the problem within a few minutes, so if it is already green again, open the alarm's **History** tab to show it fired.
- **Email:** the AIOps report arrives about 1 to 3 minutes after the alarm, with the subject "AIOps suggestion: domain-check-site-degraded".
- **EC2, Auto Scaling groups, `domain-check-web`:** the server count grows from 2 toward 8.

**4. Tear down** when finished (about 10 minutes):

```bash
cd infra
terraform init -backend-config="bucket=domain-check-tfstate-$(aws sts get-caller-identity --query Account --output text)"
terraform destroy
```

Type `yes` when asked. The pipeline, its CodeBuild projects and the email topics (from `bootstrap/`) stay; they cost nothing while idle.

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

One t3.micro ran gunicorn, Flask and MySQL 8.4, with no load balancer and no Auto Scaling. If it failed or got busy, the whole site went with it. The AI coding agent's review flagged this, and stage 2 replaces it. Stage 1 is in the git history (`866d5b1`).

### Stage 2: separate web and database tiers (current)

```
Browser ──► ALB (public subnets, 2 AZs)
             └──► Auto Scaling group, 2 to 8 web servers (private subnets, 2 AZs)
                   └──► MySQL 8.4 on its own t3.small EC2 (private subnet)
```

- The load balancer is the only public entry point. Web servers accept port 80 only from the load balancer, and the database accepts port 3306 only from the web servers.
- Auto Scaling keeps at least 2 web servers and adds more, up to 8, when each server handles over 20,000 requests a minute. Each server runs 5 gunicorn workers. A changed launch template rolls the servers one at a time.
- The database password is generated at apply time and stored in SSM Parameter Store as a write-only value, so it is never in Terraform state, the plan or user data. Both tiers read it at boot.
- Private subnets reach the internet for package downloads through one NAT gateway (about $0.045 an hour).
- Each web server clones this repo, installs the app with uv and runs the idempotent seed, retrying until MySQL is up. Progress is in `/var/log/cloud-init-output.log`.
- No SSH. Connect with Session Manager: `aws ssm start-session --target <instance-id>`.
- Round 1 of AIOps suggestions (from the load test in `loadtest/results/`): the web tier can grow to 8 servers, each gunicorn worker reuses one database connection instead of opening one per request, and the database server moved from t3.micro to t3.small.
- Round 2 of AIOps suggestions (from the in-region load test): scale on requests per server instead of CPU, which stayed near 50% while requests queued, and run 5 gunicorn workers per server instead of 3. Not applied: a warm pool of pre-booted servers, which only shortens the slow minutes of a sudden spike.
- Still deferred: the database is one self-managed instance with no standby, replica or automated backups.

### Alarms (`infra/alarms.tf`)

The four metric alarms roll up into one composite alarm, `domain-check-site-degraded`, which goes to ALARM when any of them does and back to OK when all clear. Only the composite alarm notifies the SNS topic `domain-check-alarms` (output `alarm_topic_arn`), so one incident starts one AIOps investigation. Thresholds are sized for stage 2 so a short load test trips them.

| Alarm | Fires when | What it points at |
|---|---|---|
| `domain-check-db-cpu-high` | MySQL server CPU above 70% for 3 minutes | The single database is the bottleneck |
| `domain-check-web-asg-at-max` | All 8 web servers in service for 3 minutes | Auto Scaling has no room left |
| `domain-check-response-time-high` | p90 response time above 1 second for 3 minutes | Users wait |
| `domain-check-5xx-errors` | Over 1% of requests return 5xx in 2 of 3 minutes | Users see errors |

The database server and web servers use 1-minute (detailed) monitoring, and the Auto Scaling group publishes group metrics, so alarms react within minutes.

## AIOps agent (`aiops/`, `infra/aiops.tf`)

```
site-degraded alarm ──► SNS ──► Lambda ──► AgentCore harness (Amazon Ergo)
                                              │ reads metrics, alarms, Auto Scaling,
                                              │ EC2 and ALB; reads infra/ on GitHub
                                              ▼
                                   email to the approver (pipeline approval topic)
```

- The agent is an Amazon Bedrock AgentCore harness running Amazon Ergo (`us.amazon.ergo-1.0`), with the system prompt in `aiops/prompt.md`. Its built-in shell runs the AWS CLI as an IAM role that can only read CloudWatch, Auto Scaling, EC2 and Elastic Load Balancing. It cannot change anything or read the database password.
- `aiops/handler.py` (Lambda) runs when the composite alarm goes to ALARM. It sends the alarm and the resource names to the agent, waits for its report and emails it to the pipeline's approval topic. It ignores OK notifications and never retries, because each investigation costs model tokens.
- The report gives the diagnosis with metric evidence and up to 3 suggested Terraform changes, each tied to a Well-Architected pillar. The agent only suggests: a person makes the change and it goes through the pipeline, with AI code review and manual approval, like any other.
- Amazon Bedrock Agents, which the course lab used, is in maintenance mode and does not accept new agents from accounts that have not used it, so this project uses AgentCore.

## Load test (`loadtest/`, `infra/loadtest.tf`)

`loadtest/run.sh [processes] [concurrency] [seconds]` starts the CodeBuild project `domain-check-loadtest`, which runs ApacheBench (`ab`) from inside us-east-1 and prints its results. The default is 4 `ab` processes of 200 concurrent requests each for 15 minutes, every one a domain lookup that reaches MySQL. A run costs well under a dollar, and nothing is billed between runs.

The load comes from inside the region because a laptop cannot find the stack's limits. After round 1, `ab -c 100` from a laptop on home internet topped out at about 850 requests a second, held back by the 80 ms round trip, with the web servers only 30% busy; then the home router stalled and `ab` gave up. Results are in `loadtest/results/`.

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
