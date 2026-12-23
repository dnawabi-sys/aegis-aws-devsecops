# Permissions for the CI deploy role, split across three managed policies because a single
# managed policy is capped at 6,144 characters. Rules of thumb:
#   - Scope to ARNs with the project prefix wherever the service supports it.
#   - "*" only for actions that have no resource-level permissions (noted inline).
#   - Explicit denies protect the guardrails themselves: the CI roles, the permissions
#     boundary, and the "no internet path" network design.
# When envs/ gains a new resource type, add its permissions here in the same change.

locals {
  deploy_policies = {
    platform = data.aws_iam_policy_document.deploy_platform.minified_json
    workload = data.aws_iam_policy_document.deploy_workload.minified_json
    edge     = data.aws_iam_policy_document.deploy_edge.minified_json
  }

  deploy_policy_descriptions = {
    platform = "State, platform key, read-only discovery, and guardrail denies"
    workload = "Network, DynamoDB, Lambda, logs and API Gateway"
    edge     = "Workload IAM roles (boundary required), Cognito, WAF, SNS and CloudWatch"
  }

  # AWS counts managed policy size without whitespace.
  managed_policy_max_chars = 6144
}

resource "aws_iam_policy" "deploy" {
  for_each = local.deploy_policies

  name        = "${var.project}-github-deploy-${each.key}"
  description = local.deploy_policy_descriptions[each.key]
  policy      = each.value

  lifecycle {
    precondition {
      condition     = length(replace(each.value, "/\\s/", "")) <= local.managed_policy_max_chars
      error_message = "Deploy policy '${each.key}' is over the ${local.managed_policy_max_chars}-character managed policy limit. Move statements to another policy."
    }
  }
}

resource "aws_iam_role_policy_attachment" "deploy" {
  for_each = aws_iam_policy.deploy

  role       = aws_iam_role.github_deploy.name
  policy_arn = each.value.arn
}

# ---------------- platform ----------------

data "aws_iam_policy_document" "deploy_platform" {
  statement {
    sid       = "StateBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketVersioning"]
    resources = [local.state_bucket_arn]
  }

  # Env state only. The bootstrap state, which describes these very roles, is out of reach.
  statement {
    sid       = "EnvStateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/envs/*"]
  }

  statement {
    sid       = "PlatformKeyUse"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = [local.kms_key_arn_pattern]

    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "kms:ResourceAliases"
      values   = [local.platform_key_alias]
    }
  }

  # DynamoDB and Lambda create grants on the key for themselves.
  statement {
    sid       = "PlatformKeyGrantsForAwsServices"
    actions   = ["kms:CreateGrant"]
    resources = [local.kms_key_arn_pattern]

    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "kms:ResourceAliases"
      values   = [local.platform_key_alias]
    }

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }

  statement {
    #checkov:skip=CKV_AWS_356:Describe/List/Get calls Terraform makes while refreshing; most have no resource-level permissions.
    sid = "ReadOnlyDiscovery"
    actions = [
      "ec2:Describe*",
      "logs:Describe*", "logs:ListTagsForResource", "logs:ListTagsLogGroup", "logs:GetLogDelivery", "logs:ListLogDeliveries",
      "iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListRoleTags",
      "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicies", "iam:ListInstanceProfilesForRole",
      "lambda:Get*", "lambda:List*",
      "dynamodb:Describe*", "dynamodb:ListTables", "dynamodb:ListTagsOfResource",
      "cognito-idp:Describe*", "cognito-idp:GetUserPoolMfaConfig", "cognito-idp:ListUserPools",
      "cognito-idp:ListUserPoolClients", "cognito-idp:ListTagsForResource",
      "wafv2:Get*", "wafv2:List*", "wafv2:Describe*",
      "sns:GetTopicAttributes", "sns:GetSubscriptionAttributes", "sns:ListSubscriptionsByTopic",
      "sns:ListTagsForResource", "sns:ListTopics",
      "cloudwatch:DescribeAlarms", "cloudwatch:GetDashboard", "cloudwatch:ListDashboards", "cloudwatch:ListTagsForResource",
      "kms:ListAliases", "sts:GetCallerIdentity",
    ]
    resources = ["*"]
  }

  statement {
    sid         = "DenyOutsideRegion"
    effect      = "Deny"
    not_actions = ["iam:*", "sts:*"]
    resources   = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # The network design has no internet path. CI can't add one, even by mistake.
  statement {
    sid    = "DenyInternetPaths"
    effect = "Deny"
    actions = [
      "ec2:CreateInternetGateway", "ec2:AttachInternetGateway", "ec2:CreateEgressOnlyInternetGateway",
      "ec2:CreateNatGateway", "ec2:AllocateAddress", "ec2:AssociateAddress",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "DenyRemovingBoundaries"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary", "iam:DeleteUserPermissionsBoundary"]
    resources = ["*"]
  }

  # The role can never change itself, its sibling CI roles, their policies or the boundary.
  statement {
    sid       = "DenyTamperingWithGuardrails"
    effect    = "Deny"
    actions   = ["iam:*"]
    resources = [local.workload_boundary_arn, local.ci_role_arn_pattern, local.ci_policy_arn_pattern]
  }
}

# ---------------- workload ----------------

data "aws_iam_policy_document" "deploy_workload" {
  statement {
    #checkov:skip=CKV_AWS_290:EC2 VPC-building actions have no name-based resource ARNs; limited to this region by DenyOutsideRegion, and internet gateways/NAT are explicitly denied.
    #checkov:skip=CKV_AWS_355:Same as above: these EC2 actions can't be scoped to resource ARNs before the resources exist.
    sid = "NetworkWithoutInternet"
    actions = [
      "ec2:CreateVpc", "ec2:DeleteVpc", "ec2:ModifyVpcAttribute",
      "ec2:CreateSubnet", "ec2:DeleteSubnet", "ec2:ModifySubnetAttribute",
      "ec2:CreateRouteTable", "ec2:DeleteRouteTable", "ec2:AssociateRouteTable", "ec2:DisassociateRouteTable",
      "ec2:CreateRoute", "ec2:DeleteRoute", "ec2:ReplaceRoute",
      "ec2:CreateSecurityGroup", "ec2:DeleteSecurityGroup", "ec2:ModifySecurityGroupRules",
      "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress",
      "ec2:UpdateSecurityGroupRuleDescriptionsIngress", "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
      "ec2:CreateVpcEndpoint", "ec2:DeleteVpcEndpoints", "ec2:ModifyVpcEndpoint",
      "ec2:CreateFlowLogs", "ec2:DeleteFlowLogs",
      "ec2:CreateTags", "ec2:DeleteTags",
      "ec2:DeleteNetworkInterface",
    ]
    resources = ["*"]
  }

  # Table management only. The deploy role can't read or write items: no access to user data.
  statement {
    sid = "DynamoDbTables"
    actions = [
      "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable",
      "dynamodb:UpdateContinuousBackups", "dynamodb:DescribeContinuousBackups",
      "dynamodb:UpdateTimeToLive", "dynamodb:DescribeTimeToLive",
      "dynamodb:TagResource", "dynamodb:UntagResource",
    ]
    resources = ["arn:${local.partition}:dynamodb:${local.arn_region}:table/${var.project}-*"]
  }

  statement {
    sid = "LambdaFunctions"
    actions = [
      "lambda:CreateFunction", "lambda:DeleteFunction", "lambda:UpdateFunctionCode",
      "lambda:UpdateFunctionConfiguration", "lambda:PublishVersion",
      "lambda:AddPermission", "lambda:RemovePermission",
      "lambda:PutFunctionConcurrency", "lambda:DeleteFunctionConcurrency",
      "lambda:TagResource", "lambda:UntagResource",
    ]
    resources = ["arn:${local.partition}:lambda:${local.arn_region}:function:${var.project}-*"]
  }

  # Lambda checks the caller can read the image. SetRepositoryPolicy is only used if Lambda
  # decides the repository policy from bootstrap doesn't already allow it to pull.
  statement {
    sid = "LambdaImageFromEcr"
    actions = [
      "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:DescribeImages",
      "ecr:GetRepositoryPolicy", "ecr:SetRepositoryPolicy",
    ]
    resources = [local.ecr_repository_arn]
  }

  statement {
    sid = "WorkloadLogGroups"
    actions = [
      "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy", "logs:DeleteRetentionPolicy",
      "logs:AssociateKmsKey", "logs:DisassociateKmsKey",
      "logs:TagResource", "logs:UntagResource", "logs:TagLogGroup", "logs:UntagLogGroup",
    ]
    resources = local.workload_log_group_arns
  }

  statement {
    #checkov:skip=CKV_AWS_356:CloudWatch Logs delivery and resource-policy actions (used for WAF logging) have no resource-level permissions.
    #checkov:skip=CKV_AWS_290:Same as above.
    sid = "LogDeliveryForWaf"
    actions = [
      "logs:CreateLogDelivery", "logs:UpdateLogDelivery", "logs:DeleteLogDelivery",
      "logs:PutResourcePolicy", "logs:DeleteResourcePolicy", "logs:DescribeResourcePolicies",
    ]
    resources = ["*"]
  }

  # API Gateway's IAM model is path-based: REST APIs, their children, and tags. The
  # account-level settings (/account) belong to bootstrap and aren't included.
  statement {
    sid     = "ApiGatewayRestApis"
    actions = ["apigateway:GET", "apigateway:POST", "apigateway:PUT", "apigateway:PATCH", "apigateway:DELETE"]
    resources = [
      "arn:${local.partition}:apigateway:${local.region}::/restapis",
      "arn:${local.partition}:apigateway:${local.region}::/restapis/*",
      "arn:${local.partition}:apigateway:${local.region}::/tags/*",
    ]
  }

  statement {
    sid       = "ApiGatewayWafAssociation"
    actions   = ["apigateway:SetWebACL"]
    resources = ["arn:${local.partition}:apigateway:${local.region}::/restapis/*/stages/*"]
  }
}

# ---------------- edge and identity ----------------

data "aws_iam_policy_document" "deploy_edge" {
  # The core guardrail: CI may only create or change roles that carry the workload boundary,
  # and only under the workload path. Whatever it writes into a role's policy, the boundary
  # caps what that role can actually do.
  statement {
    sid       = "WorkloadRolesRequireBoundary"
    actions   = ["iam:CreateRole", "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:PutRolePermissionsBoundary"]
    resources = [local.workload_role_arn_pattern]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.workload_boundary_arn]
    }
  }

  statement {
    sid = "ManageWorkloadRoles"
    actions = [
      "iam:DeleteRole", "iam:TagRole", "iam:UntagRole", "iam:UpdateRole",
      "iam:UpdateRoleDescription", "iam:UpdateAssumeRolePolicy",
    ]
    resources = [local.workload_role_arn_pattern]
  }

  statement {
    sid       = "PassWorkloadRolesToTheirServices"
    actions   = ["iam:PassRole"]
    resources = [local.workload_role_arn_pattern]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com", "vpc-flow-logs.amazonaws.com"]
    }
  }

  statement {
    sid       = "WafLoggingServiceLinkedRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["${local.arn_iam}:role/aws-service-role/wafv2.amazonaws.com/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["wafv2.amazonaws.com"]
    }
  }

  statement {
    #checkov:skip=CKV_AWS_356:cognito-idp:CreateUserPool has no resource-level permissions (the pool ID doesn't exist yet).
    sid       = "CognitoCreatePool"
    actions   = ["cognito-idp:CreateUserPool"]
    resources = ["*"]
  }

  # Pool and client management only: no user creation, sign-in or password actions.
  statement {
    sid = "CognitoManagePools"
    actions = [
      "cognito-idp:DeleteUserPool", "cognito-idp:UpdateUserPool", "cognito-idp:SetUserPoolMfaConfig",
      "cognito-idp:CreateUserPoolClient", "cognito-idp:UpdateUserPoolClient", "cognito-idp:DeleteUserPoolClient",
      "cognito-idp:TagResource", "cognito-idp:UntagResource",
    ]
    resources = ["arn:${local.partition}:cognito-idp:${local.arn_region}:userpool/*"]
  }

  statement {
    sid = "WafWebAcls"
    actions = [
      "wafv2:CreateWebACL", "wafv2:UpdateWebACL", "wafv2:DeleteWebACL",
      "wafv2:AssociateWebACL", "wafv2:DisassociateWebACL",
      "wafv2:PutLoggingConfiguration", "wafv2:DeleteLoggingConfiguration",
      "wafv2:TagResource", "wafv2:UntagResource",
    ]
    resources = [
      "arn:${local.partition}:wafv2:${local.arn_region}:regional/webacl/${var.project}-*/*",
      "arn:${local.partition}:wafv2:${local.arn_region}:regional/managedruleset/*/*",
      "arn:${local.partition}:apigateway:${local.region}::/restapis/*/stages/*",
    ]
  }

  statement {
    sid = "SnsAlertTopics"
    actions = [
      "sns:CreateTopic", "sns:DeleteTopic", "sns:SetTopicAttributes",
      "sns:Subscribe", "sns:Unsubscribe", "sns:SetSubscriptionAttributes",
      "sns:TagResource", "sns:UntagResource",
    ]
    resources = ["arn:${local.partition}:sns:${local.arn_region}:${var.project}-*"]
  }

  statement {
    sid       = "CloudWatchAlarms"
    actions   = ["cloudwatch:PutMetricAlarm", "cloudwatch:DeleteAlarms", "cloudwatch:TagResource", "cloudwatch:UntagResource"]
    resources = ["arn:${local.partition}:cloudwatch:${local.arn_region}:alarm:${var.project}-*"]
  }

  statement {
    sid       = "CloudWatchDashboards"
    actions   = ["cloudwatch:PutDashboard", "cloudwatch:DeleteDashboards"]
    resources = ["arn:${local.partition}:cloudwatch::${local.account_id}:dashboard/${var.project}-*"]
  }
}
