variable "project" {
  description = "Name prefix for every resource. IAM policies are scoped by it, so keep it short and stable."
  type        = string
  default     = "aegis"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,19}$", var.project))
    error_message = "project must be 2-20 characters: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "region" {
  description = "AWS region for every regional resource."
  type        = string
  default     = "us-east-1"
}

variable "allowed_account_id" {
  description = "If set, Terraform refuses to run against any other AWS account (guards against applying with the wrong credentials)."
  type        = string
  default     = null

  validation {
    condition     = var.allowed_account_id == null || can(regex("^[0-9]{12}$", var.allowed_account_id))
    error_message = "allowed_account_id must be a 12-digit AWS account ID."
  }
}

variable "alert_email" {
  description = "Email address for budget alerts. Required: the budget is the cost safety net. Set it in terraform.tfvars, which is gitignored."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be a valid email address."
  }
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in USD. Alerts at 50% and 100% of actual spend, and at 100% of forecast."
  type        = number
  default     = 10

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0."
  }
}

# ---------- GitHub OIDC ----------

variable "github_repository" {
  description = "GitHub repository (owner/name) whose workflows may assume the CI roles."
  type        = string
  default     = "dnawabi-sys/aegis-aws-devsecops"

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name."
  }
}

variable "github_main_branch" {
  description = "Branch whose pushes may publish images and run plans."
  type        = string
  default     = "main"
}

variable "github_deploy_environment" {
  description = "GitHub environment whose jobs may assume the deploy role. Protection rules on it (required reviewers, branch limits) gate every deploy."
  type        = string
  default     = "dev"
}

variable "create_github_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set false if this account already has one: only one may exist per account."
  type        = bool
  default     = true
}

# ---------- Account baseline ----------

variable "enable_cloudtrail" {
  description = "Multi-region trail of management events, with log file validation. Free for the first trail in an account; S3 storage costs pennies."
  type        = bool
  default     = true
}

variable "cloudtrail_retention_days" {
  description = "Days to keep CloudTrail log files in S3."
  type        = number
  default     = 365
}

variable "enable_guardduty" {
  description = "GuardDuty threat detection. COSTS MONEY: 30-day free trial, then usage-based (roughly $1-5/month for a small, quiet account)."
  type        = bool
  default     = false
}

variable "enable_securityhub" {
  description = "Security Hub with the AWS Foundational Security Best Practices standard. COSTS MONEY per check, and most controls also need AWS Config recording, which is not managed here and costs extra."
  type        = bool
  default     = false
}

# ---------- State and images ----------

variable "state_noncurrent_version_days" {
  description = "Days to keep old versions of Terraform state files (for recovery) before they expire."
  type        = number
  default     = 90
}

variable "ecr_keep_images" {
  description = "Number of most recent images to keep in ECR; older ones expire."
  type        = number
  default     = 15
}

variable "ecr_force_delete" {
  description = "Let `terraform destroy` delete the ECR repository even if it still holds images."
  type        = bool
  default     = false
}
