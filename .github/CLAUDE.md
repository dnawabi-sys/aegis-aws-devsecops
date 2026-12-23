# GitHub Actions

## Workflows

- **`ci.yml`** (written): on `pull_request` to `main` and `workflow_call`. Each job runs the same
  `make` target used locally, so the Makefile is the single source of tool versions and flags.
  Jobs, in parallel:
  - `secrets`: `make secrets` (gitleaks, full history, `fetch-depth: 0`)
  - `app`: `make lint` (ruff, bandit, pip-audit), `make test` (pytest, 90% coverage gate)
  - `iac`: `make validate tftest tflint checkov`, then Checkov SARIF upload (category `checkov`)
  - `policy`: `make policy-test` (conftest fmt, verify, both fixtures; no AWS needed)
  - `container`: `make hadolint build trivy-sarif`, Trivy SARIF upload (category `trivy`),
    `make trivy` (the gate), `make sbom openapi`, artifact `sbom-and-openapi` (30 days)
  - `workflow-lint`: `make workflow-lint` (actionlint with shellcheck, zizmor; `GH_TOKEN` enables
    zizmor's online audits)
  - `plan`: PR only, needs all of the above; skipped for fork PRs and while `vars.AWS_PLAN_ROLE_ARN`
    is empty. OIDC → resolve the deployed image (`aws lambda get-function`, else an all-zero digest
    placeholder) → `init` with `bucket`/`kms_key_id`/`region` backend config → `plan -out=tfplan`
    → `reports/plan.json` → `make policy-check` → one PR comment, found and updated by the
    `<!-- aegis-plan -->` marker, with 12-digit numbers (account IDs) masked.
- **`deploy.yml`** (phase 6): on push to `main`. Calls `ci.yml`, then:
  `build-push` (push image, output digest) → `deploy` (`environment: dev`, apply with `image_uri=<repo>@<digest>`)
  → `verify` (smoke test, plus a ZAP API scan from the exported OpenAPI schema).
  **The job that calls `ci.yml` must grant every permission its jobs request** (`contents: read`,
  `security-events: write`, `id-token: write`, `pull-requests: write`), even though `plan` is
  skipped on push; GitHub checks this before running. Use a concurrency group that differs from
  ci.yml's `ci-<event>-<ref>` (e.g. `deploy-dev`), or the nested run deadlocks.
- **`destroy.yml`** (phase 6): `workflow_dispatch` only, requires typing the environment name, runs in `environment: dev`.
- **`dependabot.yml`**: weekly, grouped, 7-day cooldown (zizmor requires ≥7) for pip, docker
  (`/app`), github-actions and terraform (bootstrap, envs/dev, `modules/*`).

## Role per job

| Job | Role | OIDC `sub` it matches |
|---|---|---|
| `plan` | `aegis-github-plan` | `repo:dnawabi-sys/aegis-aws-devsecops:pull_request` |
| `build-push` | `aegis-github-ecr-push` | `...:ref:refs/heads/main` |
| `deploy`, `destroy` | `aegis-github-deploy` | `...:environment:dev` |

## Repo variables (Settings → Variables, not Secrets; none of these are sensitive)

`AWS_REGION`, `AWS_PLAN_ROLE_ARN`, `AWS_ECR_PUSH_ROLE_ARN`, `AWS_DEPLOY_ROLE_ARN`, `TF_STATE_BUCKET`,
`TF_STATE_KMS_KEY_ARN`, `ECR_REPOSITORY`. Bootstrap's `github_actions_variables` output lists them all.
Pass `kms_key_id` to `terraform init` too; the state bucket refuses non-KMS writes.

One optional **secret**: `ALERT_EMAIL`. It isn't really secret, but the repo is public and Actions
prints step `env:` values in logs; only secrets get masked. Terraform also marks `alert_email`
`sensitive`, so it never appears in the plan or the PR comment. Account IDs do appear in logs
inside role ARNs (AWS doesn't treat them as secret); `mask-aws-account-id` hides them after login.

## Rules

- Workflow-level `permissions: contents: read`. Jobs add only what they need: `id-token: write`
  to assume a role, `security-events: write` for SARIF upload, `pull-requests: write` for the plan comment.
- Pin every action to a full commit SHA with a `# vX.Y.Z` comment. Dependabot keeps them current.
- Run third-party scanners (gitleaks, Trivy, Syft, Checkov, conftest, hadolint, actionlint, zizmor, ZAP) as
  version-pinned Docker images, not marketplace actions. Mutable action tags have been hijacked in
  real supply-chain attacks (e.g. `tj-actions/changed-files`, 2025).
- Never use `pull_request_target`. Never interpolate `${{ github.event.* }}` or other untrusted
  input straight into `run:` scripts; pass it through `env:` (prevents script injection).
- PRs from forks get no OIDC token, so the `plan` job is skipped for forks. SARIF uploads are
  skipped for forks too (read-only token).
- `persist-credentials: false` on every checkout. No `actions/cache` (cache poisoning).
- Every job sets `timeout-minutes` and runs on `ubuntu-24.04`, not `-latest`.
- `setup-terraform` uses `terraform_wrapper: false` so `terraform show -json` output is clean.
- Run `make workflow-lint` after any workflow change; actionlint and zizmor must be clean.
- The PR plan uses the image currently deployed on the Lambda (falling back to a placeholder), so
  the plan doesn't show a fake image change on every PR.

## Gate thresholds

| Tool | Fails the build on |
|---|---|
| gitleaks | any finding |
| ruff, bandit | any finding |
| pip-audit | any known vulnerability |
| pytest | a failure, or coverage < 90% |
| terraform fmt/validate, tflint | any error |
| Checkov | any failed check that isn't skipped inline with a reason |
| conftest | any `deny` |
| hadolint | warning or worse |
| Trivy | HIGH/CRITICAL with a fix available (MEDIUM+ also go to code scanning as SARIF) |
| actionlint, zizmor | any finding |
| ZAP | report-only at first; becomes a gate once its rules are tuned (say so in the README) |
