output "site_url" {
  description = "The website."
  value       = "http://${aws_instance.web.public_dns}"
}

output "web_instance_id" {
  description = "Connect with: aws ssm start-session --target <id>"
  value       = aws_instance.web.id
}
