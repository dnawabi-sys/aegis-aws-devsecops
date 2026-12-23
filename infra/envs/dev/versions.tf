terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial config. Supply the rest at init time:
  #   locally: terraform init -backend-config=backend.hcl   (copy backend.hcl.example)
  #   CI:      terraform init -backend-config="bucket=..." -backend-config="kms_key_id=..."
  # kms_key_id is required: the state bucket refuses writes that aren't KMS-encrypted.
  backend "s3" {
    key          = "envs/dev/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = var.allowed_account_id == null ? null : [var.allowed_account_id]

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
      Stack       = "envs/${var.environment}"
      Repository  = var.github_repository
    }
  }
}
