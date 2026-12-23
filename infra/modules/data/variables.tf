variable "name" {
  description = "Resource name prefix, e.g. aegis-dev."
  type        = string
}

variable "kms_key_arn" {
  description = "ARN of the KMS key that encrypts the table."
  type        = string
}

variable "deletion_protection" {
  description = "Block table deletion. Keep false in dev so the environment can be torn down."
  type        = bool
  default     = false
}
