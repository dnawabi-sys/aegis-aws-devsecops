# GitHub Actions gets short-lived AWS credentials through OIDC: no access keys exist anywhere.
# Each role trusts exactly one kind of workflow run (an exact `sub` claim, no wildcards).
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 1 : 0

  url            = "https://${local.github_oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "trust_plan" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Pull requests (plan + PR comment) and main (plan before deploy).
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = [local.github_sub.pull_request, local.github_sub.main_branch]
    }
  }
}

data "aws_iam_policy_document" "trust_ecr_push" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only pushes to main may publish images; a pull request never can.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = [local.github_sub.main_branch]
    }
  }
}

data "aws_iam_policy_document" "trust_deploy" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only jobs running in the protected GitHub environment, so its approval rules gate every deploy.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = [local.github_sub.deploy_env]
    }
  }
}

# ---------------- Plan role: read-only, used by PRs and by main before deploying ----------------

resource "aws_iam_role" "github_plan" {
  name                 = "${var.project}-github-plan"
  description          = "GitHub Actions: terraform plan (read-only) for PRs and main"
  assume_role_policy   = data.aws_iam_policy_document.trust_plan.json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy_attachment" "github_plan_readonly" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "github_plan" {
  name   = "state-and-guardrails"
  role   = aws_iam_role.github_plan.id
  policy = data.aws_iam_policy_document.github_plan.json
}

data "aws_iam_policy_document" "github_plan" {
  statement {
    sid       = "StateBucketList"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }

  statement {
    sid       = "ReadEnvState"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_bucket_arn}/envs/*"]
  }

  # Plans take the state lock, which writes and deletes a .tflock object.
  statement {
    sid       = "EnvStateLock"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/envs/*.tflock"]
  }

  statement {
    sid       = "PlatformKeyForState"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = [local.kms_key_arn_pattern]

    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "kms:ResourceAliases"
      values   = [local.platform_key_alias]
    }
  }

  # ReadOnlyAccess can read data and secrets; a plan never needs to. Deny it, so a
  # compromised PR workflow can't read user data, logs or parameters.
  statement {
    sid    = "DenyDataAndSecretReads"
    effect = "Deny"
    actions = [
      "dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan",
      "dynamodb:PartiQLSelect", "dynamodb:ExportTableToPointInTime",
      "cognito-idp:ListUsers", "cognito-idp:AdminGetUser", "cognito-idp:ListUsersInGroup",
      "secretsmanager:GetSecretValue", "ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath",
      "logs:GetLogEvents", "logs:FilterLogEvents", "logs:StartQuery", "logs:GetQueryResults",
    ]
    resources = ["*"]
  }
}

# ---------------- ECR push role: main branch only, one repository only ----------------

resource "aws_iam_role" "github_ecr_push" {
  name                 = "${var.project}-github-ecr-push"
  description          = "GitHub Actions: push images to ${local.ecr_repository_name} from ${var.github_main_branch}"
  assume_role_policy   = data.aws_iam_policy_document.trust_ecr_push.json
  max_session_duration = 3600

  depends_on = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy" "github_ecr_push" {
  name   = "push-api-image"
  role   = aws_iam_role.github_ecr_push.id
  policy = data.aws_iam_policy_document.github_ecr_push.json
}

data "aws_iam_policy_document" "github_ecr_push" {
  statement {
    #checkov:skip=CKV_AWS_356:ecr:GetAuthorizationToken has no resource-level permissions; it must be "*".
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushToApiRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
      "ecr:DescribeImages", "ecr:DescribeImageScanFindings",
    ]
    resources = [local.ecr_repository_arn]
  }
}

# ---------------- Deploy role: GitHub environment only; policies in ci_deploy_policies.tf ----------------

resource "aws_iam_role" "github_deploy" {
  name               = "${var.project}-github-deploy"
  description        = "GitHub Actions: terraform apply/destroy for envs, from the ${var.github_deploy_environment} environment"
  assume_role_policy = data.aws_iam_policy_document.trust_deploy.json
  # VPC Lambda ENIs can take 20-40 minutes to release on destroy; one hour isn't always enough.
  max_session_duration = 7200

  depends_on = [aws_iam_openid_connect_provider.github]
}
