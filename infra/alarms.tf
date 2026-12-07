# Operate and monitor: CloudWatch alarms on the signals that show the site is
# struggling under load. Every alarm notifies one SNS topic; the AIOps agent
# (aiops/) subscribes to it, reads the metrics and suggests a change.
#
# Thresholds are sized for stage 2 (t3.micro servers) so a short `ab` load
# test trips them.

resource "aws_sns_topic" "alarms" {
  name = "${local.name}-alarms"
}

locals {
  alb_dimensions = { LoadBalancer = aws_lb.web.arn_suffix }
  alarm_actions  = [aws_sns_topic.alarms.arn]
}

# Database tier: one self-managed MySQL server takes every read.
resource "aws_cloudwatch_metric_alarm" "db_cpu_high" {
  alarm_name          = "${local.name}-db-cpu-high"
  alarm_description   = "MySQL server CPU above 70% for 3 minutes: the single database is the bottleneck."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = aws_instance.db.id }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = 70
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# Web tier: Auto Scaling has added every server it is allowed to.
resource "aws_cloudwatch_metric_alarm" "web_at_max" {
  alarm_name          = "${local.name}-web-asg-at-max"
  alarm_description   = "Web Auto Scaling group at its maximum size for 3 minutes: it cannot add capacity."
  namespace           = "AWS/AutoScaling"
  metric_name         = "GroupInServiceInstances"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.web.name }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  threshold           = var.web_max_size
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# What users feel: slow responses.
resource "aws_cloudwatch_metric_alarm" "response_time_high" {
  alarm_name          = "${local.name}-response-time-high"
  alarm_description   = "90th percentile response time above 1 second for 3 minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = local.alb_dimensions
  extended_statistic  = "p90"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
}

# What users feel: errors, from the app (target) or the load balancer itself.
resource "aws_cloudwatch_metric_alarm" "errors_5xx" {
  alarm_name          = "${local.name}-5xx-errors"
  alarm_description   = "More than 1% of requests returned 5xx in 2 of 3 minutes."
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions

  metric_query {
    id          = "error_rate"
    label       = "5xx error rate (%)"
    expression  = "100 * (FILL(target5xx, 0) + FILL(elb5xx, 0)) / requests"
    return_data = true
  }

  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      dimensions  = local.alb_dimensions
      stat        = "Sum"
      period      = 60
    }
  }

  metric_query {
    id = "target5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = local.alb_dimensions
      stat        = "Sum"
      period      = 60
    }
  }

  metric_query {
    id = "elb5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = local.alb_dimensions
      stat        = "Sum"
      period      = 60
    }
  }
}
