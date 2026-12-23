variable "project" {
  description = "Name prefix; must match the bootstrap stack, whose IAM policies are scoped by it."
  type        = string
  default     = "aegis"
}

variable "environment" {
  description = "Environment name, used in resource names (aegis-<environment>-...)."
  type        = string
  default     = "dev"
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "allowed_account_id" {
  description = "If set, Terraform refuses to run against any other AWS account."
  type        = string
  default     = null

  validation {
    condition     = var.allowed_account_id == null || can(regex("^[0-9]{12}$", var.allowed_account_id))
    error_message = "allowed_account_id must be a 12-digit AWS account ID."
  }
}

variable "availability_zone_ids" {
  description = "AZ IDs for the private subnets. IDs (not names) are the same physical zones in every account."
  type        = list(string)
  default     = ["use1-az1", "use1-az2"]
}

variable "github_repository" {
  description = "Repository that manages this stack (recorded as a tag)."
  type        = string
  default     = "dnawabi-sys/aegis-aws-devsecops"
}

variable "image_uri" {
  description = "API image pinned by digest. CI passes the digest it just scanned and pushed."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$", var.image_uri))
    error_message = "image_uri must be an ECR image pinned by digest (<repo>@sha256:<digest>), never a tag."
  }
}

variable "alert_email" {
  description = "Email for alarm notifications. Optional: without it, alarms show only in the console. Sensitive so it stays out of plan output and PR comments."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.alert_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be a valid email address or null."
  }
}

variable "enable_waf" {
  description = "Attach a WAF web ACL to the API. COSTS ~$8-10/month while it exists."
  type        = bool
  default     = false
}

variable "deletion_protection" {
  description = "Protect the table and user pool from deletion. False in dev so the environment can be torn down."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "Days to keep logs. A year of this environment's logs costs pennies."
  type        = number
  default     = 365
}
