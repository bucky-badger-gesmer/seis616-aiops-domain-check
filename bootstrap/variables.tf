variable "region" {
  description = "AWS region for everything in this project."
  type        = string
  default     = "us-east-1"
}

variable "approval_email" {
  description = "Email address that receives pipeline approval requests. AWS sends a confirmation link first."
  type        = string
}

variable "github_connection_name" {
  description = "Name of an existing, Available GitHub connection (CodePipeline > Settings > Connections)."
  type        = string
  default     = "bucky-badger-gesmer-github"
}

variable "github_repository" {
  description = "GitHub repository the pipeline watches, as owner/name."
  type        = string
  default     = "bucky-badger-gesmer/seis616-aiops-domain-check"
}

variable "branch" {
  description = "Branch that triggers the pipeline."
  type        = string
  default     = "main"
}

variable "terraform_version" {
  description = "Terraform version CodeBuild installs. Keep in step with the version used locally."
  type        = string
  default     = "1.17.3"
}

variable "review_model_id" {
  description = "Bedrock model or inference profile for the AI Review stage."
  type        = string
  default     = "us.amazon.ergo-1.0"
}
