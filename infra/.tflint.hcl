config {
  call_module_type = "local"
}

plugin "terraform" {
  enabled = true
  preset  = "all"
}

# Root stacks are split into files by concern (kms.tf, state.tf, oidc.tf...), which reads
# better than one long main.tf. Reusable modules under modules/ still follow the standard layout.
rule "terraform_standard_module_structure" {
  enabled = false
}

plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
