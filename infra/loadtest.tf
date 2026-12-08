# Load generator: a CodeBuild project that runs ApacheBench (ab) from inside
# us-east-1, about 1 ms from the load balancer. A laptop on home internet tops
# out near 900 requests a second (80 ms per round trip) and its router stalls
# under the connection rate, so it cannot find the stack's real limits.
#
# Start it with loadtest/run.sh. Nothing runs, and nothing is billed, between
# tests. Each run uses PROCESSES parallel ab processes (one ab uses one CPU),
# each with CONCURRENCY connections, for DURATION seconds.

resource "aws_iam_role" "loadtest" {
  name = "${local.name}-loadtest"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "codebuild.amazonaws.com" }
      Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } }
    }]
  })
}

# Only its own build logs: the load test needs no other AWS access.
resource "aws_iam_role_policy" "loadtest" {
  name = "build-logs"
  role = aws_iam_role.loadtest.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "arn:aws:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/codebuild/${local.name}-loadtest*"
    }]
  })
}

resource "aws_codebuild_project" "loadtest" {
  name          = "${local.name}-loadtest"
  description   = "ApacheBench load test against the site, run inside the region"
  service_role  = aws_iam_role.loadtest.arn
  build_timeout = 30

  artifacts {
    type = "NO_ARTIFACTS"
  }

  environment {
    # 8 vCPUs, so several ab processes each get a CPU. Large builds have their
    # own concurrency quota, separate from the pipeline's Small builds.
    compute_type = "BUILD_GENERAL1_LARGE"
    image        = "aws/codebuild/amazonlinux-x86_64-standard:6.0"
    type         = "LINUX_CONTAINER"

    environment_variable {
      name  = "TARGET_URL"
      value = "http://${aws_lb.web.dns_name}/?domain=mask.icloud.com"
    }
    environment_variable {
      name  = "PROCESSES"
      value = "4"
    }
    environment_variable {
      name  = "CONCURRENCY"
      value = "200"
    }
    environment_variable {
      name  = "DURATION"
      value = "900"
    }
  }

  source {
    type      = "NO_SOURCE"
    buildspec = <<-YAML
      version: 0.2
      phases:
        install:
          commands:
            - dnf install -y -q httpd-tools
        build:
          commands:
            - |
              echo "ab: $PROCESSES x $CONCURRENCY concurrent for $${DURATION}s -> $TARGET_URL"
              echo "started $(date -u +%FT%TZ)"
              end=$(( $(date +%s) + DURATION ))
              for p in $(seq 1 "$PROCESSES"); do
                (
                  # ab stops at its first 30 s timeout; start it again until the time is up.
                  while [ $(( end - $(date +%s) )) -gt 5 ]; do
                    ab -k -r -c "$CONCURRENCY" -t $(( end - $(date +%s) )) -n 100000000 -s 30 "$TARGET_URL" \
                      2>&1 | grep -E "^(Complete requests|Failed requests|Non-2xx responses|Requests per second)"
                  done
                ) | sed "s/^/[ab $p] /" &
              done
              wait
              echo "finished $(date -u +%FT%TZ)"
    YAML
  }
}
