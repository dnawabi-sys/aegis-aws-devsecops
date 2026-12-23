locals {
  name = "${var.project}-${var.environment}"

  # The CI deploy role may only create roles under this path, carrying the workload boundary.
  workload_role_path = "/${var.project}/workload/"
}

# Shared resources from the bootstrap stack, found by name rather than copied ARNs.
data "aws_kms_alias" "platform" {
  name = "alias/${var.project}-platform"
}

data "aws_iam_policy" "workload_boundary" {
  name = "${var.project}-workload-boundary"
}

module "data" {
  source = "../../modules/data"

  name                = local.name
  kms_key_arn         = data.aws_kms_alias.platform.target_key_arn
  deletion_protection = var.deletion_protection
}

module "network" {
  source = "../../modules/network"

  name                     = local.name
  availability_zone_ids    = var.availability_zone_ids
  dynamodb_table_arns      = [module.data.table_arn]
  kms_key_arn              = data.aws_kms_alias.platform.target_key_arn
  permissions_boundary_arn = data.aws_iam_policy.workload_boundary.arn
  role_path                = local.workload_role_path
  log_retention_days       = var.log_retention_days
}

module "service" {
  source = "../../modules/service"

  name                     = local.name
  image_uri                = var.image_uri
  table_name               = module.data.table_name
  table_arn                = module.data.table_arn
  subnet_ids               = module.network.private_subnet_ids
  security_group_ids       = [module.network.lambda_security_group_id]
  kms_key_arn              = data.aws_kms_alias.platform.target_key_arn
  permissions_boundary_arn = data.aws_iam_policy.workload_boundary.arn
  role_path                = local.workload_role_path
  log_retention_days       = var.log_retention_days
}

module "api" {
  source = "../../modules/api"

  name                 = local.name
  lambda_function_name = module.service.function_name
  lambda_invoke_arn    = module.service.invoke_arn
  kms_key_arn          = data.aws_kms_alias.platform.target_key_arn
  log_retention_days   = var.log_retention_days
  deletion_protection  = var.deletion_protection
  enable_waf           = var.enable_waf
}

module "observability" {
  source = "../../modules/observability"

  name                   = local.name
  kms_key_arn            = data.aws_kms_alias.platform.target_key_arn
  alert_email            = var.alert_email
  lambda_function_name   = module.service.function_name
  lambda_timeout_seconds = module.service.timeout_seconds
  rest_api_name          = module.api.rest_api_name
  stage_name             = module.api.stage_name
  web_acl_name           = module.api.web_acl_name
}
