variable "name" {
  description = "Resource name prefix, e.g. aegis-dev."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key that encrypts the alert topic."
  type        = string
}

variable "alert_email" {
  description = "Email for alarm notifications, or null for console-only alarms."
  type        = string
  default     = null
  sensitive   = true
}

variable "lambda_function_name" {
  description = "Function to alarm on."
  type        = string
}

variable "lambda_timeout_seconds" {
  description = "Function timeout; the duration alarm fires at 80% of it."
  type        = number
}

variable "rest_api_name" {
  description = "REST API name (ApiName dimension)."
  type        = string
}

variable "stage_name" {
  description = "API stage (Stage dimension)."
  type        = string
}

variable "web_acl_name" {
  description = "WAF web ACL name, or null when WAF is off."
  type        = string
  default     = null
}
