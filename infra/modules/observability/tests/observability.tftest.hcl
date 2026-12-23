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
  name                   = "aegis-test"
  kms_key_arn            = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  lambda_function_name   = "aegis-test-api"
  lambda_timeout_seconds = 10
  rest_api_name          = "aegis-test-api"
  stage_name             = "v1"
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

run "alarms_notify_an_encrypted_topic" {
  command = plan

  assert {
    condition     = aws_sns_topic.alerts.kms_master_key_id == var.kms_key_arn
    error_message = "The alert topic must be encrypted."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.this) == 6
    error_message = "Expected six alarms without WAF."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.this["lambda-duration-p95"].threshold == 8000
    error_message = "The duration alarm must fire at 80% of the timeout."
  }

  assert {
    condition     = alltrue([for a in aws_cloudwatch_metric_alarm.this : a.treat_missing_data == "notBreaching"])
    error_message = "No traffic must not count as an incident."
  }

  assert {
    condition     = length(aws_sns_topic_subscription.email) == 0
    error_message = "No email subscription without an alert_email."
  }
}

run "waf_alarm_and_email_are_added_when_configured" {
  command = plan

  variables {
    web_acl_name = "aegis-test-api"
    alert_email  = "alerts@example.com"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.this) == 7 && contains(keys(aws_cloudwatch_metric_alarm.this), "waf-blocked-spike")
    error_message = "A WAF alarm must be added when WAF is on, staying within the 10-alarm free tier."
  }

  assert {
    condition     = length(aws_sns_topic_subscription.email) == 1
    error_message = "alert_email must create an email subscription."
  }
}
