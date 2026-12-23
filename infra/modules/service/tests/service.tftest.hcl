# Offline unit tests for this module: plan with fake credentials, no AWS calls.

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
  name                     = "aegis-test"
  image_uri                = "123456789012.dkr.ecr.us-east-1.amazonaws.com/aegis-api@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  table_name               = "aegis-test-tasks"
  table_arn                = "arn:aws:dynamodb:us-east-1:123456789012:table/aegis-test-tasks"
  subnet_ids               = ["subnet-aaaa", "subnet-bbbb"]
  security_group_ids       = ["sg-cccc"]
  kms_key_arn              = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  permissions_boundary_arn = "arn:aws:iam::123456789012:policy/aegis-workload-boundary"
  role_path                = "/aegis/workload/"
  log_retention_days       = 365
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = data.aws_partition.current
  values = { partition = "aws" }
}

override_data {
  target = data.aws_region.current
  values = { region = "us-east-1" }
}

run "lambda_is_hardened" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.package_type == "Image" && aws_lambda_function.api.image_uri == var.image_uri
    error_message = "The function must run the exact image digest it was given."
  }

  assert {
    condition     = aws_lambda_function.api.tracing_config[0].mode == "Active" && aws_lambda_function.api.logging_config[0].log_format == "JSON"
    error_message = "Tracing must be active and logs must be JSON."
  }

  assert {
    condition     = aws_lambda_function.api.kms_key_arn == var.kms_key_arn
    error_message = "Environment variables must be encrypted with the platform key."
  }

  assert {
    condition     = toset(aws_lambda_function.api.vpc_config[0].subnet_ids) == toset(var.subnet_ids)
    error_message = "The function must run in the given private subnets."
  }

  assert {
    condition     = aws_lambda_function.api.reserved_concurrent_executions == -1
    error_message = "No reserved concurrency by default (new accounts can't reserve any)."
  }
}

run "role_is_bounded_and_least_privilege" {
  command = plan

  assert {
    condition     = aws_iam_role.lambda.permissions_boundary == var.permissions_boundary_arn && aws_iam_role.lambda.path == "/aegis/workload/"
    error_message = "The execution role must carry the workload boundary and path."
  }

  assert {
    condition     = toset(flatten([one([for s in jsondecode(data.aws_iam_policy_document.lambda.json).Statement : s if s.Sid == "TasksTableItems"]).Resource])) == toset([var.table_arn])
    error_message = "Table access must be limited to the one table."
  }

  assert {
    condition = !anytrue([
      for s in jsondecode(data.aws_iam_policy_document.lambda.json).Statement :
      contains(flatten([s.Action]), "dynamodb:Scan") || contains(flatten([s.Action]), "dynamodb:*")
    ])
    error_message = "The role must not be able to scan the table (that would read every user's data)."
  }

  assert {
    condition     = aws_cloudwatch_log_group.lambda.kms_key_id == var.kms_key_arn && aws_cloudwatch_log_group.lambda.retention_in_days == 365
    error_message = "The log group must be encrypted and have a retention period."
  }
}

run "rejects_image_tags" {
  command = plan

  variables {
    image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/aegis-api:latest"
  }

  expect_failures = [var.image_uri]
}

run "rejects_timeouts_api_gateway_cant_wait_for" {
  command = plan

  variables {
    timeout_seconds = 60
  }

  expect_failures = [var.timeout_seconds]
}
