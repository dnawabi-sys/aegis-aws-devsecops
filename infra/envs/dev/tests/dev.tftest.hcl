# Offline wiring tests for the dev stack: plan it with fake credentials and overridden lookups.
# Each module's own security properties are unit-tested in infra/modules/<name>/tests.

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
  image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/aegis-api@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
}

# ---------------- Lookups that would otherwise call AWS ----------------

override_data {
  target = data.aws_kms_alias.platform
  values = {
    arn            = "arn:aws:kms:us-east-1:123456789012:alias/aegis-platform"
    target_key_arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
    target_key_id  = "11111111-2222-3333-4444-555555555555"
  }
}

override_data {
  target = data.aws_iam_policy.workload_boundary
  values = {
    arn  = "arn:aws:iam::123456789012:policy/aegis-workload-boundary"
    name = "aegis-workload-boundary"
  }
}

override_data {
  target = module.network.data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = module.network.data.aws_region.current
  values = { region = "us-east-1" }
}

override_data {
  target = module.service.data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = module.observability.data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = module.observability.data.aws_partition.current
  values = { partition = "aws" }
}

override_data {
  target = module.observability.data.aws_region.current
  values = { region = "us-east-1" }
}

# ---------------- Tests ----------------

run "stack_plans_with_defaults" {
  command = plan

  assert {
    condition     = length(module.observability.alarm_names) == 6 && alltrue([for n in module.observability.alarm_names : startswith(n, "aegis-dev-")])
    error_message = "Expected six alarms named with the aegis-dev- prefix (IAM policies are scoped by it)."
  }

  assert {
    condition     = module.api.web_acl_name == null
    error_message = "WAF must be off by default."
  }

  assert {
    condition     = output.function_name == "aegis-dev-api" && output.table_name == "aegis-dev-tasks"
    error_message = "Resource names must follow aegis-<env>-<thing>."
  }

  assert {
    condition     = module.service.timeout_seconds == 10
    error_message = "The duration alarm is wired to the function's real timeout."
  }
}

run "stack_plans_with_waf_and_email" {
  command = plan

  variables {
    enable_waf  = true
    alert_email = "alerts@example.com"
  }

  assert {
    condition     = module.api.web_acl_name == "aegis-dev-api" && length(module.observability.alarm_names) == 7
    error_message = "With WAF on, the web ACL exists and its alarm is wired in."
  }
}

run "rejects_image_tags" {
  command = plan

  variables {
    image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/aegis-api:latest"
  }

  expect_failures = [var.image_uri]
}
