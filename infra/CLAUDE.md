# Infrastructure (Terraform)

Terraform `>= 1.10`, provider `hashicorp/aws ~> 6.0`, region `us-east-1`.

## Stacks

### `bootstrap/`: applied once by a human admin, from a laptop

Owns account-level and long-lived resources, so the CI roles never need permissions for them.

- **State bucket** `aegis-tfstate-<account>-<region>`: versioned, KMS (bucket key on), public access
  blocked, TLS-only bucket policy, `BucketOwnerEnforced`, noncurrent versions expire.
- **KMS key** `alias/aegis-platform`: rotation on, 7-day deletion window. The key policy grants the
  account root plus CloudWatch Logs (encryption-context condition), CloudWatch alarms (to publish
  to the encrypted SNS topic) and CloudTrail.
- **ECR repo** `aegis-api`: immutable tags, scan on push, KMS, lifecycle keeps the last 15 images.
  The repository policy lets `lambda.amazonaws.com` pull, limited to `function:aegis-*`.
- **GitHub OIDC provider**, behind `create_github_oidc_provider` because only one can exist per account.
- **CI roles**, each trusting one narrow `sub` claim:
  | Role | Trusts | Can do |
  |---|---|---|
  | `aegis-github-plan` | `pull_request`, `ref:refs/heads/main` | ReadOnlyAccess + state read/write (lockfile) + key use; explicit deny on DynamoDB item reads |
  | `aegis-github-ecr-push` | `ref:refs/heads/main` | push to `aegis-api` only |
  | `aegis-github-deploy` | `environment:dev` | scoped create/update/delete for workload services, prefix-scoped ARNs, region-locked |
- **Workload permissions boundary** `aegis-workload-boundary`. The deploy role may only create or
  change roles under the IAM path **`/aegis/workload/`** that carry that boundary, may only pass
  them to Lambda and VPC Flow Logs, and is explicitly denied any IAM action on the boundary, the
  `aegis-github-*` roles and their policies. **Every role in `envs/` must set
  `path = "/aegis/workload/"` and `permissions_boundary`**, or the apply fails with AccessDenied.
- **Deploy role details** (`ci_deploy_policies.tf`): three managed policies (platform, workload,
  edge), each under the 6,144-char limit (a `precondition` enforces it; currently ~2.7k/3.2k/2.7k).
  It can read and write state only under `envs/*` (never `bootstrap/`), has no DynamoDB item
  access, is region-locked, and is explicitly denied creating internet gateways, NAT or EIPs.
  Max session is 2h because VPC Lambda destroys can be slow.
- **API Gateway account CloudWatch role** (an account-wide setting).
- **Account baseline**: CloudTrail (multi-region, log file validation, KMS, own bucket), IAM
  Access Analyzer, S3 account public-access block, EBS default encryption, password policy,
  budget alert. GuardDuty and Security Hub are toggles that default off.

Bootstrap starts with local state. After the first apply, write `terraform output -raw
bootstrap_backend_config > backend.hcl` (gitignored), uncomment its partial `backend "s3"` block
and run `terraform init -migrate-state -backend-config=backend.hcl`. Never put the bucket name or
key ARN in `versions.tf`: both contain the account ID. Outputs: `github_actions_variables` (repo
variables to set), `bootstrap_backend_config` and `dev_backend_config` (backend.hcl contents).

Bootstrap conventions:
- Build ARNs from names in `locals.tf` (not from resource attributes) so every IAM policy is
  known at plan time. The offline tests and the policy-size precondition depend on this.
- For KMS permissions, use `key/*` + condition `kms:ResourceAliases = alias/aegis-platform`
  instead of the key ARN, for the same reason.
- `alert_email` is required (no default): the budget is the cost safety net. It goes in the
  gitignored `terraform.tfvars`; `terraform.tfvars.example` shows the shape.
- The state bucket has `prevent_destroy`.

### `envs/dev/`: applied only by CI

- S3 backend with `use_lockfile = true` (native S3 locking, no DynamoDB lock table). Use partial
  config: `-backend-config=backend.hcl` locally (gitignored) or `-backend-config="bucket=..."` in CI.
- **The backend must set `kms_key_id`.** Without it Terraform requests SSE-S3 (AES256), and the
  state bucket policy denies non-KMS uploads, so state writes fail.
- State key must start with `envs/` (e.g. `envs/dev/terraform.tfstate`); the CI roles can't
  reach any other prefix.
- Look up shared resources **by name** with data sources: `aws_kms_alias` for `alias/aegis-platform`,
  `aws_iam_policy` for `aegis-workload-boundary`. Don't hand-copy ARNs into tfvars.
- `image_uri` is a required variable, always a digest, passed in by CI.
- `alert_email` is `sensitive` (env and observability module) so it stays out of plan output and
  the public PR comment. Sensitive values still work in `count`.

## Module conventions (`modules/*`)

- Files: `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf` (`required_providers` only, no
  `provider` block).
- Common inputs: `name` (e.g. `aegis-dev`), `kms_key_arn`, `permissions_boundary_arn`,
  `log_retention_days`. Every variable has a `type` and a `description`; add `validation` where
  a bad value would cause a confusing apply error.
- Tags come from provider `default_tags` (`Project`, `Environment`, `ManagedBy`, `Stack`). Only set
  `Name` on individual resources.
- Use IAM policy documents (`data "aws_iam_policy_document"`), not heredoc JSON.
- Use `aws_vpc_security_group_ingress_rule`/`egress_rule` resources, not inline SG rules.

Module dependency order: `data` → `network` (the endpoint policy needs the table ARN) → `service` → `api` → `observability`.

Module rules learned while building them:
- Inside modules too, build ARNs that IAM policies reference from names (e.g. the Lambda log
  group ARN in `service`), so policies are known at plan time and the tests can inspect them.
- Place subnets by **AZ ID** (`use1-az1`), never AZ name: names map to different physical zones
  in each account. Lambda doesn't support `use1-az3`; the network module rejects it.
- Authenticated API routes live in a resource that hardcodes `COGNITO_USER_POOLS`. Never add a
  variable that could make a task route public; `/health` is a separate resource.
- Write WAF rules as static `rule` blocks, not `dynamic`: Checkov can't see inside the dynamic
  ones and reports the Log4j rule as missing.
- Keep alarm definitions in `observability` uniform (same fields, `tomap()` dimensions) so the
  map has one element type for `for_each`. Stay at or under 10 alarms (free tier).

## Provider v6 notes

- Use `data.aws_region.current.region`; `.name` is deprecated.
- `aws_api_gateway_deployment` has no `stage_name`; always use a separate `aws_api_gateway_stage`.
- `aws_iam_openid_connect_provider` doesn't need `thumbprint_list` for GitHub.

## Gotchas

- **Keep the deploy role in sync.** When a new resource type is added to `envs/`, update
  `aegis-github-deploy`'s policy in bootstrap in the same change (and the boundary, if the workload
  itself needs the permission). Otherwise CI applies fail with AccessDenied.
- Lambda `reserved_concurrent_executions` defaults to `null`. New accounts often have a total
  concurrency limit of 10, so any reservation fails. API Gateway throttling contains abuse instead.
- VPC Lambdas leave ENIs that AWS removes slowly; `destroy` can take 20–40 minutes. That's expected.
- Stage `logging_level` needs bootstrap's API Gateway account role to exist first.
- WAF can't attach to HTTP APIs, which is why this uses a REST API.
- Pre-create the `API-Gateway-Execution-Logs_<api-id>/<stage>` log group with KMS and retention;
  otherwise API Gateway creates it unencrypted and keeps logs forever.
- DynamoDB and Cognito deletion protection are variables, `false` in dev so teardown works.

## Validating locally (no AWS account needed)

```bash
docker run --rm -v "$PWD:/w" -w /w/infra/envs/dev hashicorp/terraform:<ver> init -backend=false
docker run --rm -v "$PWD:/w" -w /w/infra/envs/dev hashicorp/terraform:<ver> validate
docker run --rm -v "$PWD:/w" -w /w hashicorp/terraform:<ver> fmt -check -recursive infra
docker run --rm -v "$PWD:/w" -w /w bridgecrew/checkov:<ver> -d infra --framework terraform
```

Prefer the Makefile targets: `make validate`, `make tflint`, `make tftest`, `make checkov`.

- **`terraform test`** runs offline: each `tests/*.tftest.hcl` uses a provider with fake
  credentials and `override_data` for `aws_caller_identity`/`aws_region`/`aws_partition`, with
  `command = plan`. Assert on security properties, and when adding a test, break the code on
  purpose once to prove the test fails.
  - **Unit tests live with each module** (`modules/<name>/tests/`) and assert on its resources.
    A stack's tests can only see module *outputs*, so `envs/dev/tests` checks wiring only.
  - Assertions can only use values known at plan time; values AWS assigns (ARNs, IDs) are unknown.
- **Use the shared provider cache** (`TF_PLUGIN_CACHE_DIR`, wired into the Makefile's `TF_RUN`).
  Without it every stack and module folder gets its own ~780 MB AWS provider. Never copy `infra/`
  with its `.terraform` folders into `/tmp`: it's a ~3 GB tmpfs and fills up.
- tflint uses `infra/.tflint.hcl` (preset `all`, AWS ruleset pinned). `terraform_standard_module_structure`
  is off because root stacks are split by concern; modules still use main/variables/outputs.
- Commit `.terraform.lock.hcl`. After changing providers, re-lock for all platforms:
  `terraform providers lock -platform=linux_amd64 -platform=linux_arm64 -platform=darwin_arm64 -platform=darwin_amd64`.
- A `#checkov:skip` inside a `data "aws_iam_policy_document"` applies to the whole document, so
  say in the reason which statements it's for.

## Policy as code (`policy/`)

Rego (v1 syntax) rules run with conftest against `terraform show -json` output of **env**
plans (`conftest test --all-namespaces --policy policy plan.json`). They check every resource
of a type in the plan, so new resources are covered without new tests. They don't run on
bootstrap: its admin-created CI roles intentionally have no workload boundary.

| Package | Rules |
|---|---|
| `terraform.iam` | roles carry the workload boundary and `/<project>/workload/` path; no `*` on `*`; no `iam:` actions in workload policies; unknown policies only `warn` |
| `terraform.dynamodb` | customer-managed KMS key; point-in-time recovery |
| `terraform.lambda` | in a VPC; active tracing; env vars KMS-encrypted; image pinned by digest |
| `terraform.logs` | KMS key; retention set (0 = forever is denied) |
| `terraform.tags` | `Project`, `Environment`, `ManagedBy` in `tags_all` on every taggable resource |
| `terraform.network` | no open ingress (v4/v6, all three SG rule styles); empty default SG; no IGW/NAT/EIP; no default routes; no public-IP subnets |

Conventions:
- `policy/lib/plan.rego` reads the plan: `resources(type)`, `resources_after` (skips deletes,
  keeps no-ops), `get` (null-safe), `is_unknown`. Rules must **skip values unknown until
  apply**, never fail on them.
- Every rule has passing and failing cases in its `*_test.rego`, built with `lib/testing.rego`.
- `policy/fixtures/dev-plan.json` mirrors the dev stack and must pass; `insecure-plan.json`
  must fail in every package. Both are hand-built in plan JSON shape (no real plan exists
  without AWS). When adding a rule, add a violation to `insecure-plan.json` and add the package
  to `POLICY_PACKAGES` in the Makefile.
- `make policy-test` runs `conftest fmt --check`, `verify`, and both fixtures.
