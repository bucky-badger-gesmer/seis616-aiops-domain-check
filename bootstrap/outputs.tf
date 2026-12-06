output "state_bucket" {
  description = "Bucket holding infra/ state. Pass it to `terraform init -backend-config=\"bucket=...\"` when running infra/ locally."
  value       = aws_s3_bucket.state.bucket
}

output "pipeline_url" {
  description = "The pipeline in the AWS console."
  value       = "https://${var.region}.console.aws.amazon.com/codesuite/codepipeline/pipelines/${aws_codepipeline.main.name}/view?region=${var.region}"
}
