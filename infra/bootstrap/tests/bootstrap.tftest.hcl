# Offline tests: `terraform test` plans the stack with fake credentials and an overridden
# account ID, then checks security properties. No AWS account or API calls needed.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

variables {
  alert_email       = "alerts@example.com"
  github_repository = "dnawabi-sys/aegis-aws-devsecops"
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
    arn        = "arn:aws:iam::123456789012:user/test"
    user_id    = "AIDATEST"
  }
}

override_data {
  target = data.aws_region.current
  values = {
    region = "us-east-1"
  }
}

override_data {
  target = data.aws_partition.current
  values = {
    partition  = "aws"
    dns_suffix = "amazonaws.com"
  }
}

run "ci_roles_trust_exact_github_subjects" {
  command = plan

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.trust_deploy.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:dnawabi-sys/aegis-aws-devsecops:environment:dev"
    error_message = "The deploy role must trust only jobs in this repo's dev environment."
  }

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.trust_ecr_push.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:dnawabi-sys/aegis-aws-devsecops:ref:refs/heads/main"
    error_message = "The ECR push role must trust only the main branch."
  }

  assert {
    condition = toset(jsondecode(data.aws_iam_policy_document.trust_plan.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"]) == toset([
      "repo:dnawabi-sys/aegis-aws-devsecops:pull_request",
      "repo:dnawabi-sys/aegis-aws-devsecops:ref:refs/heads/main",
    ])
    error_message = "The plan role must trust only pull requests and main."
  }

  assert {
    condition = alltrue([
      for doc in [data.aws_iam_policy_document.trust_plan, data.aws_iam_policy_document.trust_ecr_push, data.aws_iam_policy_document.trust_deploy] :
      !strcontains(doc.json, "*") && jsondecode(doc.json).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
    ])
    error_message = "Trust policies must not use wildcards and must require the sts.amazonaws.com audience."
  }
}

run "deploy_role_guardrails" {
  command = plan

  assert {
    condition     = alltrue([for name, json in local.deploy_policies : length(replace(json, "/\\s/", "")) <= 6144])
    error_message = "Every deploy policy must fit the 6,144-character managed policy limit."
  }

  assert {
    condition     = one([for s in jsondecode(data.aws_iam_policy_document.deploy_edge.json).Statement : s if s.Sid == "WorkloadRolesRequireBoundary"]).Condition.StringEquals["iam:PermissionsBoundary"] == "arn:aws:iam::123456789012:policy/aegis-workload-boundary"
    error_message = "Creating or changing a workload role must require the workload permissions boundary."
  }

  assert {
    condition = alltrue(flatten([
      for doc in [data.aws_iam_policy_document.deploy_platform, data.aws_iam_policy_document.deploy_workload, data.aws_iam_policy_document.deploy_edge] : [
        for s in jsondecode(doc.json).Statement :
        try(s.Effect, "Allow") == "Deny" || length(setintersection(toset(flatten([try(s.Action, [])])), toset(["*", "iam:*"]))) == 0
      ]
    ]))
    error_message = "No Allow statement in the deploy policies may grant \"*\" or \"iam:*\"."
  }

  assert {
    condition = toset(flatten([one([for s in jsondecode(data.aws_iam_policy_document.deploy_platform.json).Statement : s if s.Sid == "DenyTamperingWithGuardrails"]).Resource])) == toset([
      "arn:aws:iam::123456789012:policy/aegis-workload-boundary",
      "arn:aws:iam::123456789012:role/aegis-github-*",
      "arn:aws:iam::123456789012:policy/aegis-github-*",
    ])
    error_message = "The deploy role must be denied all IAM actions on the CI roles, their policies and the boundary."
  }

  assert {
    condition     = contains([for s in jsondecode(data.aws_iam_policy_document.deploy_platform.json).Statement : s.Sid], "DenyInternetPaths")
    error_message = "The deploy role must be denied creating internet gateways and NAT."
  }

  assert {
    condition     = !strcontains(data.aws_iam_policy_document.deploy_platform.json, "bootstrap/")
    error_message = "The deploy role must not be able to touch the bootstrap state."
  }
}

run "state_bucket_is_locked_down" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "State bucket versioning must be on."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.state.block_public_acls,
      aws_s3_bucket_public_access_block.state.block_public_policy,
      aws_s3_bucket_public_access_block.state.ignore_public_acls,
      aws_s3_bucket_public_access_block.state.restrict_public_buckets,
    ])
    error_message = "State bucket public access must be fully blocked."
  }

  assert {
    condition     = toset([for s in jsondecode(data.aws_iam_policy_document.state_bucket.json).Statement : s.Sid]) == toset(["DenyInsecureTransport", "DenyNonKmsEncryption"])
    error_message = "State bucket policy must deny non-TLS access and non-KMS encryption."
  }
}

run "ecr_is_immutable_and_scanned" {
  command = plan

  assert {
    condition     = aws_ecr_repository.api.image_tag_mutability == "IMMUTABLE"
    error_message = "ECR tags must be immutable."
  }

  assert {
    condition     = aws_ecr_repository.api.image_scanning_configuration[0].scan_on_push
    error_message = "ECR must scan images on push."
  }

  assert {
    condition     = aws_ecr_repository.api.encryption_configuration[0].encryption_type == "KMS"
    error_message = "ECR must encrypt images with KMS."
  }
}

run "paid_services_are_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_guardduty_detector.this) == 0 && length(aws_securityhub_account.this) == 0
    error_message = "GuardDuty and Security Hub cost money and must default off."
  }

  assert {
    condition     = length(aws_cloudtrail.account) == 1 && aws_cloudtrail.account[0].enable_log_file_validation && aws_cloudtrail.account[0].is_multi_region_trail
    error_message = "The free CloudTrail trail must be on by default, multi-region, with log file validation."
  }
}

run "paid_services_can_be_enabled" {
  command = plan

  variables {
    enable_guardduty   = true
    enable_securityhub = true
  }

  assert {
    condition     = length(aws_guardduty_detector.this) == 1 && length(aws_securityhub_standards_subscription.fsbp) == 1
    error_message = "The toggles must create GuardDuty and Security Hub."
  }
}

run "rejects_invalid_alert_email" {
  command = plan

  variables {
    alert_email = "not-an-email"
  }

  expect_failures = [var.alert_email]
}

run "rejects_invalid_github_repository" {
  command = plan

  variables {
    github_repository = "no-owner-here"
  }

  expect_failures = [var.github_repository]
}
