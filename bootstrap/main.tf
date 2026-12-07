# Applied once by hand. Creates what the pipeline needs to run Terraform:
#
#   git push -> Source -> Review (AI, Amazon Ergo) -> Plan (read-only role)
#            -> Approval (email) -> Apply

data "aws_caller_identity" "current" {}

data "aws_codestarconnections_connection" "github" {
  name = var.github_connection_name
}

locals {
  name            = "domain-check"
  account_id      = data.aws_caller_identity.current.account_id
  codebuild_image = "aws/codebuild/amazonlinux-x86_64-standard:6.0"
}

# ---------------------------------------------------------------------------
# Buckets: Terraform state for infra/, and pipeline artifacts
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "state" {
  bucket = "${local.name}-tfstate-${local.account_id}"

  # Class project: lets `terraform destroy` remove the bucket with its contents.
  # Destroy infra/ through the pipeline (or locally) first.
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket" "artifacts" {
  bucket        = "${local.name}-pipeline-${local.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------------------------------------------------------------------------
# Approval notifications
# ---------------------------------------------------------------------------

resource "aws_sns_topic" "approval" {
  name         = "${local.name}-approval"
  display_name = "Domain Check approval"
}

resource "aws_sns_topic_subscription" "approval_email" {
  topic_arn = aws_sns_topic.approval.arn
  protocol  = "email"
  endpoint  = var.approval_email
}

# ---------------------------------------------------------------------------
# CodeBuild roles. Plan runs before approval, so it gets read-only access:
# a commit cannot change AWS until a person approves it.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "codebuild_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

# What every build needs: write its logs, read and write pipeline artifacts,
# and use the state bucket (state file and its .tflock file).
data "aws_iam_policy_document" "build_basics" {
  statement {
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${var.region}:${local.account_id}:log-group:/aws/codebuild/${local.name}-*"]
  }

  statement {
    actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/*"]
  }

  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  statement {
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/*"]
  }
}

resource "aws_iam_role" "plan" {
  name               = "${local.name}-plan"
  assume_role_policy = data.aws_iam_policy_document.codebuild_trust.json
}

resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "plan_basics" {
  name   = "build-basics"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.build_basics.json
}

# Terraform opens ephemeral resources during plan as well as apply. infra/
# generates the database password with Secrets Manager's GetRandomPassword,
# which returns a random string and changes nothing.
resource "aws_iam_role_policy" "plan_random_password" {
  name = "random-password"
  role = aws_iam_role.plan.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetRandomPassword"
      Resource = "*"
    }]
  })
}

resource "aws_iam_role" "apply" {
  name               = "${local.name}-apply"
  assume_role_policy = data.aws_iam_policy_document.codebuild_trust.json
}

# PowerUserAccess covers EC2, ELB, Auto Scaling, RDS, CloudWatch, Bedrock and
# so on, but no IAM. The statement below adds IAM only for this project's names.
resource "aws_iam_role_policy_attachment" "apply_power_user" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

resource "aws_iam_role_policy" "apply_basics" {
  name   = "build-basics"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.build_basics.json
}

data "aws_iam_policy_document" "apply_project_iam" {
  statement {
    actions = ["iam:*"]
    resources = [
      "arn:aws:iam::${local.account_id}:role/${local.name}-*",
      "arn:aws:iam::${local.account_id}:instance-profile/${local.name}-*",
      "arn:aws:iam::${local.account_id}:policy/${local.name}-*",
    ]
  }

  # Keep the pipeline's own roles out of reach of the pipeline.
  statement {
    effect  = "Deny"
    actions = ["iam:*"]
    resources = [
      aws_iam_role.plan.arn,
      "arn:aws:iam::${local.account_id}:role/${local.name}-apply",
      "arn:aws:iam::${local.account_id}:role/${local.name}-pipeline",
      "arn:aws:iam::${local.account_id}:role/${local.name}-review",
    ]
  }

  statement {
    actions   = ["iam:List*", "iam:Get*"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "apply_project_iam" {
  name   = "project-iam"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_project_iam.json
}

# Review role: write logs, read the source artifact, call the review model.
# A cross-Region inference profile routes to the model in several Regions, so
# the role needs the profile and the model in each of them.
data "aws_bedrock_inference_profile" "review" {
  inference_profile_id = var.review_model_id
}

data "aws_iam_policy_document" "review" {
  statement {
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${var.region}:${local.account_id}:log-group:/aws/codebuild/${local.name}-*"]
  }

  statement {
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.artifacts.arn}/*"]
  }

  statement {
    actions = ["bedrock:InvokeModel"]
    resources = concat(
      [data.aws_bedrock_inference_profile.review.inference_profile_arn],
      data.aws_bedrock_inference_profile.review.models[*].model_arn,
    )
  }
}

resource "aws_iam_role" "review" {
  name               = "${local.name}-review"
  assume_role_policy = data.aws_iam_policy_document.codebuild_trust.json
}

resource "aws_iam_role_policy" "review" {
  name   = "review"
  role   = aws_iam_role.review.id
  policy = data.aws_iam_policy_document.review.json
}

# ---------------------------------------------------------------------------
# CodeBuild projects (buildspecs live in the repo under pipeline/)
# ---------------------------------------------------------------------------

resource "aws_codebuild_project" "review" {
  name         = "${local.name}-review"
  description  = "AI coding agent review of infra/ (${var.review_model_id})"
  service_role = aws_iam_role.review.arn

  artifacts {
    type = "CODEPIPELINE"
  }

  source {
    type      = "CODEPIPELINE"
    buildspec = "pipeline/review.yml"
  }

  environment {
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = local.codebuild_image
    type         = "LINUX_CONTAINER"

    environment_variable {
      name  = "BEDROCK_MODEL_ID"
      value = var.review_model_id
    }
  }
}

resource "aws_codebuild_project" "plan" {
  name         = "${local.name}-plan"
  description  = "terraform plan for infra/ (read-only)"
  service_role = aws_iam_role.plan.arn

  artifacts {
    type = "CODEPIPELINE"
  }

  source {
    type      = "CODEPIPELINE"
    buildspec = "pipeline/plan.yml"
  }

  environment {
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = local.codebuild_image
    type         = "LINUX_CONTAINER"

    environment_variable {
      name  = "TF_STATE_BUCKET"
      value = aws_s3_bucket.state.bucket
    }

    environment_variable {
      name  = "TF_VERSION"
      value = var.terraform_version
    }
  }
}

resource "aws_codebuild_project" "apply" {
  name         = "${local.name}-apply"
  description  = "terraform apply of the approved plan for infra/"
  service_role = aws_iam_role.apply.arn

  artifacts {
    type = "CODEPIPELINE"
  }

  source {
    type      = "CODEPIPELINE"
    buildspec = "pipeline/apply.yml"
  }

  environment {
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = local.codebuild_image
    type         = "LINUX_CONTAINER"

    environment_variable {
      name  = "TF_STATE_BUCKET"
      value = aws_s3_bucket.state.bucket
    }

    environment_variable {
      name  = "TF_VERSION"
      value = var.terraform_version
    }
  }
}

# ---------------------------------------------------------------------------
# Pipeline
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "pipeline_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["codepipeline.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "pipeline" {
  name               = "${local.name}-pipeline"
  assume_role_policy = data.aws_iam_policy_document.pipeline_trust.json
}

data "aws_iam_policy_document" "pipeline" {
  statement {
    actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:GetBucketVersioning"]
    resources = [aws_s3_bucket.artifacts.arn, "${aws_s3_bucket.artifacts.arn}/*"]
  }

  statement {
    actions   = ["codeconnections:UseConnection", "codestar-connections:UseConnection"]
    resources = [data.aws_codestarconnections_connection.github.arn]
  }

  statement {
    actions   = ["codebuild:StartBuild", "codebuild:BatchGetBuilds"]
    resources = [aws_codebuild_project.review.arn, aws_codebuild_project.plan.arn, aws_codebuild_project.apply.arn]
  }

  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.approval.arn]
  }
}

resource "aws_iam_role_policy" "pipeline" {
  name   = "pipeline"
  role   = aws_iam_role.pipeline.id
  policy = data.aws_iam_policy_document.pipeline.json
}

resource "aws_codepipeline" "main" {
  name          = local.name
  pipeline_type = "V2"
  role_arn      = aws_iam_role.pipeline.arn

  artifact_store {
    location = aws_s3_bucket.artifacts.bucket
    type     = "S3"
  }

  stage {
    name = "Source"

    action {
      name             = "Source"
      namespace        = "SourceVariables"
      category         = "Source"
      owner            = "AWS"
      provider         = "CodeStarSourceConnection"
      version          = "1"
      output_artifacts = ["source"]

      configuration = {
        ConnectionArn    = data.aws_codestarconnections_connection.github.arn
        FullRepositoryId = var.github_repository
        BranchName       = var.branch
      }
    }
  }

  stage {
    name = "Review"

    action {
      name            = "AICodeReview"
      namespace       = "ReviewVariables"
      category        = "Build"
      owner           = "AWS"
      provider        = "CodeBuild"
      version         = "1"
      input_artifacts = ["source"]

      configuration = {
        ProjectName = aws_codebuild_project.review.name
      }
    }
  }

  stage {
    name = "Plan"

    action {
      name             = "TerraformPlan"
      namespace        = "PlanVariables"
      category         = "Build"
      owner            = "AWS"
      provider         = "CodeBuild"
      version          = "1"
      input_artifacts  = ["source"]
      output_artifacts = ["plan"]

      configuration = {
        ProjectName = aws_codebuild_project.plan.name
      }
    }
  }

  stage {
    name = "Approval"

    action {
      name     = "ReviewPlan"
      category = "Approval"
      owner    = "AWS"
      provider = "Manual"
      version  = "1"

      configuration = {
        NotificationArn = aws_sns_topic.approval.arn
        # Commit ID, not message: approval text is capped at 1,000 characters.
        CustomData = "Commit #{SourceVariables.CommitId} | AI review (${var.review_model_id}): #{ReviewVariables.REVIEW_SUMMARY} | Terraform: #{PlanVariables.PLAN_SUMMARY} | Full review and plan are in the AICodeReview and TerraformPlan build logs."
      }
    }
  }

  stage {
    name = "Apply"

    action {
      name            = "TerraformApply"
      category        = "Build"
      owner           = "AWS"
      provider        = "CodeBuild"
      version         = "1"
      input_artifacts = ["plan"]

      configuration = {
        ProjectName = aws_codebuild_project.apply.name
      }
    }
  }
}
