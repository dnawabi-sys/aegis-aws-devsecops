terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bootstrap starts on local state because the state bucket doesn't exist yet. After the
  # first apply, migrate it (docs/deploying.md, step 2):
  #   terraform output -raw bootstrap_backend_config > backend.hcl   (gitignored)
  #   uncomment the block below, then: terraform init -migrate-state -backend-config=backend.hcl
  # The bucket name and key ARN contain the account ID, so they stay in backend.hcl, never here.
  #
  # backend "s3" {
  #   key          = "bootstrap/terraform.tfstate"
  #   region       = "us-east-1"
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
