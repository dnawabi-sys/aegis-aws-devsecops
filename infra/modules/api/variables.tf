variable "name" {
  description = "Resource name prefix, e.g. aegis-dev."
  type        = string
}

variable "stage_name" {
  description = "API Gateway stage, which is also the first segment of the URL path."
  type        = string
  default     = "v1"
}

variable "lambda_function_name" {
  description = "Function the API invokes."
  type        = string
}

variable "lambda_invoke_arn" {
  description = "Invoke ARN of that function."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key for the API's log groups."
  type        = string
}

variable "log_retention_days" {
  description = "Days to keep access, execution and WAF logs."
  type        = number
}

variable "throttle_rate_limit" {
  description = "Steady-state requests per second allowed across the whole stage."
  type        = number
  default     = 10
}

variable "throttle_burst_limit" {
  description = "Burst of requests allowed above the steady rate."
  type        = number
  default     = 20
}

variable "deletion_protection" {
  description = "Block deleting the Cognito user pool. Keep false in dev so the environment can be torn down."
  type        = bool
  default     = false
}

variable "enable_waf" {
  description = "Attach a WAF web ACL (rate limiting + AWS managed rules). COSTS ~$8-10/month while it exists."
  type        = bool
  default     = false
}

variable "waf_rate_limit" {
  description = "Requests per IP per 5-minute window before WAF blocks that IP."
  type        = number
  default     = 300

  validation {
    condition     = var.waf_rate_limit >= 10
    error_message = "waf_rate_limit must be at least 10 (the AWS minimum)."
  }
}
