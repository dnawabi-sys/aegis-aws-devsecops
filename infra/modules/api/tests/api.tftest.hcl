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
  name                 = "aegis-test"
  lambda_function_name = "aegis-test-api"
  lambda_invoke_arn    = "arn:aws:apigateway:us-east-1:lambda:path/2015-03-31/functions/arn:aws:lambda:us-east-1:123456789012:function:aegis-test-api/invocations"
  kms_key_arn          = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  log_retention_days   = 365
}

run "every_task_route_requires_cognito" {
  command = plan

  assert {
    condition     = length(aws_api_gateway_method.tasks) == 5 && alltrue([for m in aws_api_gateway_method.tasks : m.authorization == "COGNITO_USER_POOLS"])
    error_message = "All five task routes must require a Cognito token."
  }

  assert {
    condition     = aws_api_gateway_method.health.authorization == "NONE" && aws_api_gateway_method.health.http_method == "GET"
    error_message = "Only GET /health is public."
  }
}

run "stage_logs_and_throttles_safely" {
  command = plan

  assert {
    condition     = !aws_api_gateway_method_settings.all.settings[0].data_trace_enabled && aws_api_gateway_method_settings.all.settings[0].logging_level == "ERROR"
    error_message = "Full request/response logging must be off: it would capture tokens and user data."
  }

  assert {
    condition     = aws_api_gateway_method_settings.all.settings[0].throttling_rate_limit == 10 && aws_api_gateway_method_settings.all.settings[0].throttling_burst_limit == 20
    error_message = "Stage throttling must be on."
  }

  assert {
    condition = alltrue([
      for group in [aws_cloudwatch_log_group.access, aws_cloudwatch_log_group.execution] :
      group.kms_key_id == var.kms_key_arn && group.retention_in_days == 365
    ])
    error_message = "Access and execution log groups must be encrypted and have a retention period."
  }

  assert {
    condition     = aws_api_gateway_stage.this.xray_tracing_enabled
    error_message = "X-Ray tracing must be on for the stage."
  }

  assert {
    condition     = alltrue([for r in aws_api_gateway_gateway_response.defaults : r.response_parameters["gatewayresponse.header.X-Content-Type-Options"] == "'nosniff'"])
    error_message = "Gateway error responses must carry security headers."
  }
}

run "cognito_is_locked_down" {
  command = plan

  assert {
    condition     = aws_cognito_user_pool.this.admin_create_user_config[0].allow_admin_create_user_only
    error_message = "Self sign-up must be disabled."
  }

  assert {
    condition     = aws_cognito_user_pool.this.password_policy[0].minimum_length >= 14
    error_message = "Passwords must be at least 14 characters."
  }

  assert {
    condition     = !aws_cognito_user_pool_client.api.generate_secret && aws_cognito_user_pool_client.api.prevent_user_existence_errors == "ENABLED"
    error_message = "The public client must have no secret, and sign-in errors must not reveal which emails exist."
  }
}

run "waf_is_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_wafv2_web_acl.this) == 0 && output.web_acl_name == null
    error_message = "WAF costs money and must default off."
  }
}

run "waf_turns_on_with_rate_limit_and_redacted_logs" {
  command = plan

  variables {
    enable_waf = true
  }

  assert {
    condition     = length(aws_wafv2_web_acl.this) == 1 && length(aws_wafv2_web_acl_association.stage) == 1
    error_message = "enable_waf must create the web ACL and attach it to the stage."
  }

  assert {
    condition     = one([for r in aws_wafv2_web_acl.this[0].rule : r if r.name == "rate-limit-per-ip"]).statement[0].rate_based_statement[0].limit == 300
    error_message = "The WAF must rate-limit each IP."
  }

  assert {
    condition     = aws_wafv2_web_acl_logging_configuration.this[0].redacted_fields[0].single_header[0].name == "authorization"
    error_message = "WAF logs must redact the Authorization header."
  }
}
