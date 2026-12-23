variable "name" {
  description = "Resource name prefix, e.g. aegis-dev."
  type        = string
}

variable "image_uri" {
  description = "Container image to run, pinned by digest (<repo>@sha256:<64 hex>). Tags are refused: a deploy must name exactly what was scanned."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$", var.image_uri))
    error_message = "image_uri must be an ECR image pinned by digest: <account>.dkr.ecr.<region>.amazonaws.com/<repo>@sha256:<digest>."
  }
}

variable "table_name" {
  description = "DynamoDB table the function reads and writes."
  type        = string
}

variable "table_arn" {
  description = "ARN of that table (the only one the role can touch)."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the function's ENIs."
  type        = list(string)
}

variable "security_group_ids" {
  description = "Security groups for the function's ENIs."
  type        = list(string)
}

variable "kms_key_arn" {
  description = "KMS key for the log group, env vars and the table."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary for the execution role (required by the CI deploy role)."
  type        = string
}

variable "role_path" {
  description = "IAM path for the execution role (the CI deploy role may only create roles under it)."
  type        = string
}

variable "log_retention_days" {
  description = "Days to keep function logs."
  type        = number
}

variable "log_level" {
  description = "Application log level."
  type        = string
  default     = "INFO"

  validation {
    condition     = contains(["TRACE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL"], var.log_level)
    error_message = "log_level must be one of TRACE, DEBUG, INFO, WARN, ERROR, FATAL."
  }
}

variable "memory_size" {
  description = "Memory in MB (CPU scales with it)."
  type        = number
  default     = 512
}

variable "timeout_seconds" {
  description = "Function timeout. API Gateway gives up at 29 seconds anyway."
  type        = number
  default     = 10

  validation {
    condition     = var.timeout_seconds >= 1 && var.timeout_seconds <= 29
    error_message = "timeout_seconds must be 1-29 (API Gateway's integration limit)."
  }
}

variable "reserved_concurrency" {
  description = "Reserved concurrency, or null for none. New accounts have a total limit of 10, which makes any reservation fail."
  type        = number
  default     = null
}
