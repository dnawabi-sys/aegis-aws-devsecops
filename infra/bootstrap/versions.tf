terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bootstrap starts on local state because the state bucket doesn't exist yet.
  # After the first apply, fill this in from `terraform output dev_backend_config`
  # (bucket and kms_key_id), uncomment it, and run `terraform init -migrate-state`.
  #
  # backend "s3" {
  #   bucket       = "aegis-tfstate-<account-id>-us-east-1"
  #   key          = "bootstrap/terraform.tfstate"
  #   region       = "us-east-1"
  #   kms_key_id   = "<platform key ARN>"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = var.region

  # Refuse to run against any account other than the intended one.
  allowed_account_ids = var.allowed_account_id == null ? null : [var.allowed_account_id]

  default_tags {
    tags = local.tags
  }
}
