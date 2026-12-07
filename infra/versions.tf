terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    # Zips the AIOps Lambda handler (aiops/handler.py).
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }

  # The bucket name includes the account ID, so it is passed at init:
  #   terraform init -backend-config="bucket=domain-check-tfstate-<account-id>"
  # (the pipeline does this from its TF_STATE_BUCKET variable).
  backend "s3" {
    key          = "infra/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project = "domain-check"
    }
  }
}
