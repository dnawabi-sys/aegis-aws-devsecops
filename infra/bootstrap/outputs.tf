output "state_bucket" {
  description = "S3 bucket holding Terraform state for every stack."
  value       = aws_s3_bucket.state.id
}

output "platform_key_arn" {
  description = "ARN of the platform KMS key."
  value       = aws_kms_key.platform.arn
}

output "platform_key_alias" {
  description = "Alias the env stacks use to look up the platform key."
  value       = aws_kms_alias.platform.name
}

output "ecr_repository_url" {
  description = "Push the API image here."
  value       = aws_ecr_repository.api.repository_url
}

output "workload_boundary_arn" {
  description = "Permissions boundary every CI-created role must carry."
  value       = aws_iam_policy.workload_boundary.arn
}

output "workload_role_path" {
  description = "IAM path every CI-created role must use."
  value       = local.workload_role_path
}

output "github_actions_variables" {
  description = "Set these as repository variables (Settings > Secrets and variables > Actions > Variables). None are secret."
  value = {
    AWS_REGION            = local.region
    AWS_PLAN_ROLE_ARN     = aws_iam_role.github_plan.arn
    AWS_ECR_PUSH_ROLE_ARN = aws_iam_role.github_ecr_push.arn
    AWS_DEPLOY_ROLE_ARN   = aws_iam_role.github_deploy.arn
    TF_STATE_BUCKET       = aws_s3_bucket.state.id
    TF_STATE_KMS_KEY_ARN  = aws_kms_key.platform.arn
    ECR_REPOSITORY        = aws_ecr_repository.api.name
  }
}

output "bootstrap_backend_config" {
  description = "Contents for infra/bootstrap/backend.hcl (gitignored), used to migrate this stack's state into the bucket."
  value       = <<-EOT
    bucket     = "${aws_s3_bucket.state.id}"
    kms_key_id = "${aws_kms_key.platform.arn}"
  EOT
}

output "dev_backend_config" {
  description = "Contents for infra/envs/dev/backend.hcl (gitignored), for running the dev stack locally."
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.id}"
    key          = "envs/dev/terraform.tfstate"
    region       = "${local.region}"
    kms_key_id   = "${aws_kms_key.platform.arn}"
    encrypt      = true
    use_lockfile = true
  EOT
}
