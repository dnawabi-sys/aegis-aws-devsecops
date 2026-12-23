variable "name" {
  description = "Resource name prefix, e.g. aegis-dev."
  type        = string
}

variable "cidr_block" {
  description = "VPC CIDR block."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.cidr_block, 0))
    error_message = "cidr_block must be a valid IPv4 CIDR."
  }
}

variable "availability_zone_ids" {
  description = "AZ IDs (e.g. use1-az1), one private subnet each. IDs, not names: they mean the same physical zone in every account."
  type        = list(string)

  validation {
    condition     = length(var.availability_zone_ids) >= 2 && length(var.availability_zone_ids) <= 3
    error_message = "Use 2 or 3 availability zones: Lambda needs at least two for resilience."
  }

  # Lambda can't place functions in this us-east-1 zone.
  validation {
    condition     = !contains(var.availability_zone_ids, "use1-az3")
    error_message = "use1-az3 doesn't support Lambda VPC networking; pick other zone IDs."
  }
}

variable "dynamodb_table_arns" {
  description = "Tables reachable through the DynamoDB gateway endpoint. Everything else is refused."
  type        = list(string)
}

variable "kms_key_arn" {
  description = "ARN of the KMS key that encrypts the flow log group."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary for the flow logs role (required by the CI deploy role)."
  type        = string
}

variable "role_path" {
  description = "IAM path for roles created here (the CI deploy role may only create roles under it)."
  type        = string
}

variable "log_retention_days" {
  description = "Days to keep flow logs."
  type        = number
}
