data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region

  tags = {
    Project     = var.project
    Environment = "shared"
    ManagedBy   = "terraform"
    Stack       = "bootstrap"
    Repository  = var.github_repository
  }

  # ARNs are built from names instead of resource attributes so every IAM policy is known
  # at plan time. That lets the size preconditions and `terraform test` check them offline.
  arn_iam    = "arn:${local.partition}:iam::${local.account_id}"
  arn_region = "${local.region}:${local.account_id}"

  platform_key_alias  = "alias/${var.project}-platform"
  kms_key_arn_pattern = "arn:${local.partition}:kms:${local.arn_region}:key/*"

  state_bucket_name = "${var.project}-tfstate-${local.account_id}-${local.region}"
  state_bucket_arn  = "arn:${local.partition}:s3:::${local.state_bucket_name}"

  cloudtrail_bucket_name = "${var.project}-cloudtrail-${local.account_id}-${local.region}"
  cloudtrail_bucket_arn  = "arn:${local.partition}:s3:::${local.cloudtrail_bucket_name}"
  trail_name             = "${var.project}-account-trail"
  trail_arn              = "arn:${local.partition}:cloudtrail:${local.arn_region}:trail/${local.trail_name}"

  ecr_repository_name = "${var.project}-api"
  ecr_repository_arn  = "arn:${local.partition}:ecr:${local.arn_region}:repository/${local.ecr_repository_name}"

  # Roles the CI deploy role may create live under this path; nothing else is reachable.
  workload_role_path        = "/${var.project}/workload/"
  workload_role_arn_pattern = "${local.arn_iam}:role${local.workload_role_path}*"
  workload_boundary_name    = "${var.project}-workload-boundary"
  workload_boundary_arn     = "${local.arn_iam}:policy/${local.workload_boundary_name}"

  ci_role_arn_pattern   = "${local.arn_iam}:role/${var.project}-github-*"
  ci_policy_arn_pattern = "${local.arn_iam}:policy/${var.project}-github-*"

  github_oidc_host         = "token.actions.githubusercontent.com"
  github_oidc_provider_arn = "${local.arn_iam}:oidc-provider/${local.github_oidc_host}"
  github_sub = {
    pull_request = "repo:${var.github_repository}:pull_request"
    main_branch  = "repo:${var.github_repository}:ref:refs/heads/${var.github_main_branch}"
    deploy_env   = "repo:${var.github_repository}:environment:${var.github_deploy_environment}"
  }

  # Log groups the workloads (and the deploy role) may manage.
  workload_log_group_prefixes = [
    "/aws/lambda/${var.project}-",
    "/aws/apigateway/${var.project}-",
    "/aws/vpc/${var.project}-",
    "aws-waf-logs-${var.project}-",
    "API-Gateway-Execution-Logs_",
  ]
  workload_log_group_arns = [
    for prefix in local.workload_log_group_prefixes :
    "arn:${local.partition}:logs:${local.arn_region}:log-group:${prefix}*"
  ]
}
