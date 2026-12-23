# Permissions boundary for every role CI creates (the Lambda execution role, the VPC flow logs
# role). A boundary is a ceiling: a role can never do more than this, whatever its own policy
# says. So even if a compromised pipeline wrote `Action: "*"` into a workload role, the role
# could still only write logs, use the project's tables and key, send traces and manage
# Lambda ENIs.
resource "aws_iam_policy" "workload_boundary" {
  name        = local.workload_boundary_name
  description = "Ceiling for every IAM role created by CI in envs/: logs, project tables, platform key, X-Ray, Lambda ENIs"
  policy      = data.aws_iam_policy_document.workload_boundary.json
}

data "aws_iam_policy_document" "workload_boundary" {
  statement {
    sid       = "WriteProjectLogs"
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = local.workload_log_group_arns
  }

  statement {
    #checkov:skip=CKV_AWS_356:Describe calls for log groups/streams have no resource-level permissions.
    sid       = "DescribeLogs"
    actions   = ["logs:DescribeLogGroups", "logs:DescribeLogStreams"]
    resources = ["*"]
  }

  statement {
    sid = "ProjectTableItems"
    actions = [
      "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem",
      "dynamodb:Query", "dynamodb:BatchGetItem", "dynamodb:BatchWriteItem",
      "dynamodb:ConditionCheckItem", "dynamodb:DescribeTable",
    ]
    resources = [
      "arn:${local.partition}:dynamodb:${local.arn_region}:table/${var.project}-*",
      "arn:${local.partition}:dynamodb:${local.arn_region}:table/${var.project}-*/index/*",
    ]
  }

  statement {
    sid       = "PlatformKey"
    actions   = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = [local.kms_key_arn_pattern]

    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "kms:ResourceAliases"
      values   = [local.platform_key_alias]
    }
  }

  statement {
    #checkov:skip=CKV_AWS_356:X-Ray trace submission has no resource-level permissions.
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets"]
    resources = ["*"]
  }

  # What AWSLambdaVPCAccessExecutionRole grants: Lambda managing its own ENIs in our subnets.
  statement {
    #checkov:skip=CKV_AWS_356:Lambda ENI management needs "*"; ENIs are created by the service at runtime.
    #checkov:skip=CKV_AWS_290:Same as above: these are exactly the permissions of AWSLambdaVPCAccessExecutionRole.
    sid = "LambdaVpcEnis"
    actions = [
      "ec2:CreateNetworkInterface", "ec2:DescribeNetworkInterfaces", "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses", "ec2:UnassignPrivateIpAddresses",
      "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups", "ec2:DescribeVpcs",
    ]
    resources = ["*"]
  }
}
