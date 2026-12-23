# GitHub Actions

## Workflows

- **`ci.yml`**: on `pull_request` and `workflow_call`. Jobs:
  - `secrets`: gitleaks over full history
  - `app`: ruff, bandit, pip-audit, pytest with coverage gate
  - `iac`: `terraform fmt -check`, `validate` for each root, tflint, Checkov (SARIF upload)
  - `container`: hadolint, build, Trivy image scan (SARIF upload), Syft SBOM artifact
  - `plan`: PR only, after the others pass. `terraform plan -out=tfplan`, then
    `terraform show -json tfplan > plan.json` and `conftest test --all-namespaces --policy policy plan.json`
    (env stack only), then the plan summary as a PR comment
  - `policy`: `conftest fmt --check policy` and `conftest verify --policy policy` (no AWS needed)
- **`deploy.yml`**: on push to `main`. Calls `ci.yml`, then:
  `build-push` (push image, output digest) → `deploy` (`environment: dev`, apply with `image_uri=<repo>@<digest>`)
  → `verify` (smoke test, plus a ZAP API scan from the exported OpenAPI schema).
- **`destroy.yml`**: `workflow_dispatch` only, requires typing the environment name, runs in `environment: dev`.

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

## Rules

- Workflow-level `permissions: contents: read`. Jobs add only what they need: `id-token: write`
  to assume a role, `security-events: write` for SARIF upload, `pull-requests: write` for the plan comment.
- Pin every action to a full commit SHA with a `# vX.Y.Z` comment. Dependabot keeps them current.
- Run third-party scanners (gitleaks, Trivy, Syft, Checkov, conftest, hadolint, ZAP) as
  version-pinned Docker images, not marketplace actions. Mutable action tags have been hijacked in
  real supply-chain attacks (e.g. `tj-actions/changed-files`, 2025).
- Never use `pull_request_target`. Never interpolate `${{ github.event.* }}` or other untrusted
  input straight into `run:` scripts; pass it through `env:` (prevents script injection).
- PRs from forks get no OIDC token, so the `plan` job is skipped for forks.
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
| Trivy | HIGH/CRITICAL with a fix available |
| ZAP | report-only at first; becomes a gate once its rules are tuned (say so in the README) |
