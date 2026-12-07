output "site_url" {
  description = "The website, through the load balancer."
  value       = "http://${aws_lb.web.dns_name}"
}

output "web_asg_name" {
  description = "List the web servers with: aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names <name>"
  value       = aws_autoscaling_group.web.name
}

output "db_instance_id" {
  description = "Connect with: aws ssm start-session --target <id>"
  value       = aws_instance.db.id
}

output "alarm_topic_arn" {
  description = "SNS topic every alarm notifies; the AIOps agent subscribes to it."
  value       = aws_sns_topic.alarms.arn
}
