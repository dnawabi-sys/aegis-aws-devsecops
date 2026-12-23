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
  availability_zone_ids    = ["use1-az1", "use1-az2"]
  dynamodb_table_arns      = ["arn:aws:dynamodb:us-east-1:123456789012:table/aegis-test-tasks"]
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
  target = data.aws_region.current
  values = { region = "us-east-1" }
}

run "no_public_surface" {
  command = plan

  assert {
    condition     = length(aws_subnet.private) == 2 && alltrue([for s in aws_subnet.private : !s.map_public_ip_on_launch])
    error_message = "Expected two private subnets that never assign public IPs."
  }

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.lambda_to_dynamodb.ip_protocol == "tcp" &&
      aws_vpc_security_group_egress_rule.lambda_to_dynamodb.from_port == 443 &&
      aws_vpc_security_group_egress_rule.lambda_to_dynamodb.to_port == 443 &&
      aws_vpc_security_group_egress_rule.lambda_to_dynamodb.cidr_ipv4 == null &&
      aws_vpc_security_group_egress_rule.lambda_to_dynamodb.cidr_ipv6 == null
    )
    error_message = "Lambda egress must be HTTPS to the DynamoDB prefix list only, never to a CIDR."
  }

  assert {
    condition     = aws_vpc_endpoint.dynamodb.vpc_endpoint_type == "Gateway" && aws_vpc_endpoint.dynamodb.service_name == "com.amazonaws.us-east-1.dynamodb"
    error_message = "DynamoDB must be reached through the free gateway endpoint."
  }
}

run "endpoint_policy_allows_only_project_tables_from_this_account" {
  command = plan

  assert {
    condition = toset(flatten([jsondecode(data.aws_iam_policy_document.dynamodb_endpoint.json).Statement[0].Resource])) == toset([
      "arn:aws:dynamodb:us-east-1:123456789012:table/aegis-test-tasks",
      "arn:aws:dynamodb:us-east-1:123456789012:table/aegis-test-tasks/index/*",
    ])
    error_message = "The endpoint policy must allow only the given tables."
  }

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.dynamodb_endpoint.json).Statement[0].Condition.StringEquals["aws:PrincipalAccount"] == "123456789012"
    error_message = "The endpoint policy must allow only principals from this account."
  }
}

run "flow_logs_are_on_encrypted_and_bounded" {
  command = plan

  assert {
    condition     = aws_flow_log.this.traffic_type == "ALL"
    error_message = "Flow logs must capture all traffic."
  }

  assert {
    condition     = aws_cloudwatch_log_group.flow_logs.kms_key_id == var.kms_key_arn && aws_cloudwatch_log_group.flow_logs.retention_in_days == 365
    error_message = "The flow log group must be encrypted and have a retention period."
  }

  assert {
    condition     = aws_iam_role.flow_logs.permissions_boundary == var.permissions_boundary_arn && aws_iam_role.flow_logs.path == "/aegis/workload/"
    error_message = "The flow logs role must carry the workload boundary and path."
  }
}

run "subnets_are_pinned_by_zone_id" {
  command = plan

  assert {
    condition     = [for s in aws_subnet.private : s.availability_zone_id] == ["use1-az1", "use1-az2"]
    error_message = "Subnets must be placed by AZ ID, which is stable across accounts."
  }
}

run "rejects_a_single_az" {
  command = plan

  variables {
    availability_zone_ids = ["use1-az1"]
  }

  expect_failures = [var.availability_zone_ids]
}

run "rejects_the_zone_lambda_cant_use" {
  command = plan

  variables {
    availability_zone_ids = ["use1-az1", "use1-az3"]
  }

  expect_failures = [var.availability_zone_ids]
}
