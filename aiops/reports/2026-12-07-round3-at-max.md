<!-- AIOps agent report for round 3 (web ASG at max), 2026-12-07 ~19:56 CST. us.amazon.ergo-1.0. Copied from the trigger Lambda's log. -->

## AIOps report

**Alarm:** `domain-check-site-degraded` entered ALARM at 2026-12-08 01:54:03 UTC, triggered by `domain-check-web-asg-at-max`; the web ASG has `min=2`, `desired=8`, `max=8`.

**Diagnosis:** Traffic rose from effectively zero at 01:38 to 412,300 requests/min at 01:52. Target tracking correctly scaled the web tier 2→6 at 01:44 and 6→8 at 01:50, but `max_size=8` then blocked further scaling, leaving about 51,500 requests/min per target—above the roughly 41,500/min saturation point documented in the Terraform. The ALB consequently logged target-connection failures/504s, while web CPU averaged 62.2% and DB CPU reached 52.5%, so the web fleet's capacity ceiling is the immediate bottleneck; the single database is the next constraint, not yet the cause.

### Evidence

- ALB `RequestCount` (Sum, 1-minute): 85,236 at 01:07, 105,663 at 01:44, 312,613 at 01:51, and 412,300 at 01:52; 0 at 01:53, so the burst had ended by alarm time.

- ASG activities: desired 2→6 at 01:44:43 and 6→8 at 01:50:43. `HealthyHostCount` was 2 through 01:45, 6 from 01:46–01:50, and 8 at 01:52; `GroupInServiceInstances` was 8 for the alarm's three evaluation minutes, 01:51–01:53.

- ALB `HTTPCode_ELB_504_Count` and `TargetConnectionErrorCount` were identical: 1,600/min at 01:40, 2,722 at 01:44, 1,135 at 01:50, and 1,233 at 01:52. Target 5xx returned no data. The total 5xx rate was 2.58% at 01:44 but 0.30% at 01:52; the 5xx alarm is currently OK.

- ALB `TargetResponseTime` averaged 0.55–0.58 s during 01:05–01:18, with a 3.418 s maximum at 01:05; p99 during 01:39–01:53 peaked at 0.673 s (01:50). The response-time alarm is currently OK.

- Web ASG average CPU was 62.2% at 01:52. DB `CPUUtilization` rose from about 0.7% at idle to 15.5% at 01:40, 43.4% at 01:47, and 52.5% at 01:53; the DB alarm remains OK below its 70% threshold.

### Suggested changes

1. **Raise the web scaling ceiling** (pillar: Reliability)

- Pattern: scale horizontally with headroom for observed peak demand. Anti-pattern removed: a scaling limit below demand, which turns a traffic burst into a hard outage ceiling.

- Change: in `infra/variables.tf`, change `web_max_size` from `8` to `24`; keep `aws_autoscaling_policy.web_requests` target at `20000`. At 412,300 requests/min, target tracking can then run about 21 instances instead of stopping at 8.

- Expected effect: removes the cap causing `domain-check-web-asg-at-max`; per-target load should return toward 20,000 requests/min, reducing connection failures and 504s.

- Cost and risk: up to 16 additional t3.small instances only while needed, about $0.33/hour at full scale. At 24 instances the five persistent DB connections per server become 120, so verify MySQL `max_connections` and DB headroom before applying.

2. **Keep warm capacity for burst onset** (pillar: Reliability)

- Pattern: maintain headroom while slower instances boot and pass warm-up. Anti-pattern removed: running at minimum capacity and relying entirely on reactive scaling after saturation begins.

- Change: in `infra/variables.tf`, raise `web_min_size` from `2` to `4`; `aws_autoscaling_group.web` uses this for `min_size` and its starting `desired_capacity`.

- Expected effect: the 85,236-request/min first wave would start near 21,300 requests/min per target instead of 42,600, avoiding saturation during the several minutes needed to add and warm instances.

- Cost and risk: two extra t3.small instances continuously, roughly $30/month; this does not replace change 1 for sustained peaks above about 160,000 requests/min.

3. **Give the database headroom before it becomes the next ceiling** (pillar: Performance Efficiency)

- Pattern: right-size the constrained tier before upstream scaling shifts the bottleneck. Anti-pattern removed: sending every application read to one minimally sized database while scaling the web tier far beyond it.

- Change: change `var.db_instance_type` from `t3.small` to `t3.xlarge` (4 vCPU), keeping the existing `aws_instance.db` resource.

- Expected effect: substantially more DB CPU headroom, helping keep `domain-check-db-cpu-high` below 70% if traffic grows after web capacity is released.

- Cost and risk: approximately $105/month additional; resizing normally requires a stop/start and a brief DB outage, so take a snapshot and schedule it. Do not casually alter the DB user data because `user_data_replace_on_change = true` would replace the instance.

### Considered and not recommended

- Lowering the `ALBRequestCountPerTarget` target below 20,000 by itself: it requests capacity sooner but still stops at the same eight-instance ceiling.

- Only increasing the web instance size: web CPU was about 62%, and the fleet exhausted its allowed instance count rather than demonstrably exhausting per-instance CPU.

### For the approver

Approve the `web_max_size` increase first, together with a DB connection-limit check, then schedule the warm-capacity and DB resize changes through the delivery pipeline.
