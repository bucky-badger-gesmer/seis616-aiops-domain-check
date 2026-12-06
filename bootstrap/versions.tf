terraform {
  # 1.10+ for S3 native state locking (use_lockfile) in infra/.
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bootstrap keeps its own state locally (gitignored): it creates the bucket
  # that everything else stores state in.
}

# Credentials come from the environment (AWS_PROFILE), not from code.
provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = "domain-check"
    }
  }
}
