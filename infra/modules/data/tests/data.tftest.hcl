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
  name        = "aegis-test"
  kms_key_arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
}

run "table_is_encrypted_recoverable_and_on_demand" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.tasks.server_side_encryption[0].enabled && aws_dynamodb_table.tasks.server_side_encryption[0].kms_key_arn == var.kms_key_arn
    error_message = "The table must be encrypted with the given KMS key."
  }

  assert {
    condition     = aws_dynamodb_table.tasks.point_in_time_recovery[0].enabled
    error_message = "Point-in-time recovery must be on."
  }

  assert {
    condition     = aws_dynamodb_table.tasks.billing_mode == "PAY_PER_REQUEST"
    error_message = "On-demand billing keeps idle cost at zero."
  }

  assert {
    condition     = !aws_dynamodb_table.tasks.deletion_protection_enabled
    error_message = "Deletion protection defaults off so dev can be torn down."
  }
}
