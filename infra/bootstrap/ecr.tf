# Lives in bootstrap, not in the env stack: the image must exist before the Lambda that runs
# it can be created, and CI pushes here before it deploys.
resource "aws_ecr_repository" "api" {
  name                 = local.ecr_repository_name
  image_tag_mutability = "IMMUTABLE" # a pushed tag can never be overwritten
  force_delete         = var.ecr_force_delete

  image_scanning_configuration {
    scan_on_push = true # free basic scan, a second opinion after Trivy in CI
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.platform.arn
  }
}

resource "aws_ecr_lifecycle_policy" "api" {
  repository = aws_ecr_repository.api.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the ${var.ecr_keep_images} most recent images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = var.ecr_keep_images
      }
      action = { type = "expire" }
    }]
  })
}

# Lambda pulls images with its service principal. Allowing it here up front, limited to
# this project's functions, means the deploy role never has to rewrite this policy.
resource "aws_ecr_repository_policy" "api" {
  repository = aws_ecr_repository.api.name
  policy     = data.aws_iam_policy_document.ecr_lambda_pull.json
}

data "aws_iam_policy_document" "ecr_lambda_pull" {
  statement {
    sid     = "LambdaPullForProjectFunctions"
    actions = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "aws:sourceArn"
      values   = ["arn:${local.partition}:lambda:${local.arn_region}:function:${var.project}-*"]
    }
  }
}
