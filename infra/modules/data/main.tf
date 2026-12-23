# Single-table design: pk = USER#<cognito sub>, sk = TASK#<id>. On-demand billing costs
# nothing while idle.
resource "aws_dynamodb_table" "tasks" {
  name                        = "${var.name}-tasks"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  range_key                   = "sk"
  deletion_protection_enabled = var.deletion_protection

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = var.kms_key_arn
  }

  # Restore to any second in the last 35 days. Billed per GB stored: pennies for this table.
  point_in_time_recovery {
    enabled = true
  }
}
