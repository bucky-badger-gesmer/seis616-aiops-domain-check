# AIOps agent: when the site-degraded alarm fires, an AgentCore harness running
# Amazon Ergo investigates with read-only AWS access and emails its suggested
# changes to the approver. It never changes anything itself.
#
#   composite alarm ──► SNS (alarms) ──► Lambda ──► AgentCore harness (Ergo)
#                                          │            reads metrics, alarms, ASG,
#                                          │            EC2, ALB; reads infra/ on GitHub
#                                          ▼
#                                SNS (approval email) ──► human ──► pipeline

data "aws_caller_identity" "current" {}

data "aws_bedrock_inference_profile" "aiops" {
  inference_profile_id = var.aiops_model_id
}

# The pipeline's approval topic (bootstrap/): its subscriber is the person who
# approves changes, so the agent's suggestions go to the same inbox.
data "aws_sns_topic" "approval" {
  name = "${local.name}-approval"
}

locals {
  repo_raw_url = replace(
    trimsuffix(var.app_repository, ".git"),
    "https://github.com/", "https://raw.githubusercontent.com/"
  )
}

# ---------------------------------------------------------------------------
# The agent: an AgentCore harness. Its built-in shell runs the AWS CLI as the
# execution role below, which can read but not change.
# ---------------------------------------------------------------------------

resource "aws_iam_role" "aiops_agent" {
  name = "${local.name}-aiops-agent"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "bedrock-agentcore.amazonaws.com" }
      Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } }
    }]
  })
}

resource "aws_iam_role_policy" "aiops_agent" {
  name = "investigate-read-only"
  role = aws_iam_role.aiops_agent.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Model"
        Effect = "Allow"
        Action = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
        Resource = concat(
          [data.aws_bedrock_inference_profile.aiops.inference_profile_arn],
          data.aws_bedrock_inference_profile.aiops.models[*].model_arn,
        )
      },
      {
        # Only what an investigation needs. Deliberately not ReadOnlyAccess,
        # which would include the database password in Parameter Store.
        Sid    = "Investigate"
        Effect = "Allow"
        Action = [
          "cloudwatch:GetMetricData",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:ListMetrics",
          "cloudwatch:DescribeAlarms",
          "cloudwatch:DescribeAlarmHistory",
          "autoscaling:Describe*",
          "ec2:DescribeInstances",
          "ec2:DescribeInstanceTypes",
          "ec2:DescribeVolumes",
          "elasticloadbalancing:Describe*",
        ]
        Resource = "*"
      },
      {
        Sid      = "RuntimeLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
        Resource = "arn:aws:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/bedrock-agentcore/*"
      },
    ]
  })
}

resource "aws_bedrockagentcore_harness" "aiops" {
  harness_name       = "domain_check_aiops"
  execution_role_arn = aws_iam_role.aiops_agent.arn
  max_iterations     = 30
  timeout_seconds    = 600

  model {
    bedrock_model_config {
      model_id   = var.aiops_model_id
      max_tokens = 16000
    }
  }

  system_prompt {
    text = file("${path.module}/../aiops/prompt.md")
  }

  # Every alarm is a fresh investigation.
  memory {
    disabled {}
  }

  depends_on = [aws_iam_role_policy.aiops_agent]
}

# ---------------------------------------------------------------------------
# Trigger: alarm topic -> Lambda -> harness -> approval email
# ---------------------------------------------------------------------------

data "archive_file" "aiops_handler" {
  type        = "zip"
  source_file = "${path.module}/../aiops/handler.py"
  output_path = "${path.module}/.build/aiops_handler.zip"
}

resource "aws_iam_role" "aiops_trigger" {
  name = "${local.name}-aiops-trigger"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "aiops_trigger_logs" {
  role       = aws_iam_role.aiops_trigger.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "aiops_trigger" {
  name = "invoke-agent-and-email"
  role = aws_iam_role.aiops_trigger.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # InvokeHarness also authorizes InvokeAgentRuntime on the harness.
        Effect   = "Allow"
        Action   = ["bedrock-agentcore:InvokeHarness", "bedrock-agentcore:InvokeAgentRuntime"]
        Resource = [aws_bedrockagentcore_harness.aiops.arn, "${aws_bedrockagentcore_harness.aiops.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = data.aws_sns_topic.approval.arn
      },
    ]
  })
}

resource "aws_lambda_function" "aiops_trigger" {
  function_name    = "${local.name}-aiops-trigger"
  role             = aws_iam_role.aiops_trigger.arn
  runtime          = "python3.13"
  handler          = "handler.handler"
  filename         = data.archive_file.aiops_handler.output_path
  source_code_hash = data.archive_file.aiops_handler.output_base64sha256
  timeout          = 900
  memory_size      = 256

  environment {
    variables = {
      HARNESS_ARN      = aws_bedrockagentcore_harness.aiops.arn
      MODEL_ID         = var.aiops_model_id
      REPORT_TOPIC_ARN = data.aws_sns_topic.approval.arn
      REPO_RAW_URL     = "${local.repo_raw_url}/${var.app_ref}"
      ALB_ARN_SUFFIX   = aws_lb.web.arn_suffix
      WEB_ASG_NAME     = aws_autoscaling_group.web.name
      DB_INSTANCE_ID   = aws_instance.db.id
      ALARM_PREFIX     = "${local.name}-"
    }
  }
}

resource "aws_cloudwatch_log_group" "aiops_trigger" {
  name              = "/aws/lambda/${aws_lambda_function.aiops_trigger.function_name}"
  retention_in_days = 30
}

# An investigation costs model tokens: never repeat one automatically.
resource "aws_lambda_function_event_invoke_config" "aiops_trigger" {
  function_name          = aws_lambda_function.aiops_trigger.function_name
  maximum_retry_attempts = 0
}

resource "aws_lambda_permission" "aiops_trigger_sns" {
  statement_id  = "AllowAlarmTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.aiops_trigger.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alarms.arn
}

resource "aws_sns_topic_subscription" "aiops_trigger" {
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.aiops_trigger.arn

  depends_on = [aws_lambda_permission.aiops_trigger_sns]
}
