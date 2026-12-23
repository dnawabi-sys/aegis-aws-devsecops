# Aegis: DevSecOps IaC pipeline on AWS

Portfolio project for a cloud/DevSecOps engineering role. Repo: `dnawabi-sys/aegis-aws-devsecops`.
It is a secure AWS environment, defined in Terraform and deployed by GitHub Actions, built around
a small Python tasks API. Goal: show real security engineering while costing ~$1–3/month idle.

Area-specific guidance lives in `infra/CLAUDE.md`, `app/CLAUDE.md` and `.github/CLAUDE.md`.

## Architecture

- Client → API Gateway (REST, regional, throttled, JSON access logs; optional WAF) → Cognito
  user-pool authorizer → Lambda (container image from ECR) in private VPC subnets → DynamoDB
  through a gateway endpoint.
- The VPC has no internet gateway and no NAT. Lambda SG: no ingress; egress 443 only to the
  DynamoDB prefix list. The endpoint policy only allows access to the project's own table.
- One customer-managed KMS key (`alias/aegis-platform`) encrypts state, ECR, logs, DynamoDB, SNS
  and Lambda env vars. One key instead of one per service is a deliberate cost tradeoff: say so in docs.
- Observability: CloudWatch log groups (KMS, explicit retention), alarms → KMS-encrypted SNS
  topic with email subscription, one dashboard.
- Account baseline: CloudTrail, IAM Access Analyzer, S3 account public-access block, EBS default
  encryption, IAM password policy, budget alert. GuardDuty, Security Hub and WAF sit behind
  toggles that default off (cost).

## Repo map (target layout)

```
app/                      Python tasks API, tests, Dockerfile
infra/bootstrap/          one-time stack applied by a human admin: state, KMS, ECR, OIDC, CI roles, account baseline
infra/modules/            network, data, service, api, observability
infra/envs/dev/           the dev environment, applied only by CI
policy/                   OPA/Rego rules run with conftest against the Terraform plan
.github/workflows/        ci.yml, deploy.yml, destroy.yml
docs/                     threat-model.md, decisions.md, deploying.md (runbook)
Makefile                  local entry points (all tools run in Docker)
```

## Decisions already made (don't revisit without asking)

- Lambda container image, Python 3.13, FastAPI + Mangum. Not ECS/Fargate (load balancer cost).
- Region `us-east-1`. One environment, `dev`; adding `prod` should only mean copying `infra/envs/dev`.
- Name prefix `aegis` everywhere: resources are `aegis-<env>-<thing>`, CI roles are `aegis-github-*`.
  IAM policies are scoped by this prefix, so a resource that breaks the convention will fail to deploy.
- Two stacks. `bootstrap` holds account-level and long-lived resources and is applied locally by an
  admin. `envs/dev` holds the workload and is applied only by CI.
- Deploy by image digest (`repo@sha256:...`), never by tag. ECR tags are immutable.

## Security rules for every change

- No long-lived AWS keys anywhere. CI authenticates with GitHub OIDC only.
- Every IAM role created in `envs/` sets `permissions_boundary` to the `aegis-workload-boundary`
  policy. The CI deploy role cannot create a role without it.
- No `Action: "*"` with `Resource: "*"`. Scope to ARNs wherever AWS supports it.
- Pin every version: Python deps hash-pinned, Docker base images by digest, GitHub Actions by
  commit SHA (with a `# vX.Y.Z` comment), tool images by version tag.
- Checkov/tflint findings get fixed, or skipped inline with a reason
  (`#checkov:skip=CKV_AWS_XXX: reason`). No blanket or config-file-wide skips.
- Never commit secrets, account IDs or email addresses. Use gitignored `*.tfvars`, `backend.hcl`
  and GitHub repo variables.

## Cost guardrails

- Anything that costs money while idle goes behind a variable that defaults off, and its
  description states the cost. Known: WAF ~$8–10/mo, GuardDuty, Security Hub.
- Never add a NAT gateway or interface VPC endpoints (~$7/mo each); the design avoids them.
- Stay within the free tier: ≤10 CloudWatch alarms, ≤3 dashboards.

## Hard limits for Claude

- The user has no AWS account yet. Everything is validated locally (fmt, validate, lint, scans, tests).
- Never run `terraform apply`/`destroy`, push images, or call AWS APIs that create or change
  resources without asking first.
- Never `git push`, create GitHub repos, or open PRs without asking.
- The user wants to plan each phase before files are written. Agree on the phase plan, then write.

## Local tooling

Terraform, AWS CLI, tflint, checkov, trivy, gitleaks, conftest and hadolint are **not installed**.
Run them through Docker; the Makefile wraps this. Local Python is 3.14 but Lambda runs 3.13, so run
app tests in `python:3.13-slim`.

`make help` lists targets: `test`, `lint`, `lock`, `openapi`, `build`, `fmt`, `validate`, `tflint`, `tftest`, `secrets`, `checkov`,
`hadolint`, `trivy`, `trivy-sarif`, `sbom`, `scan`, `workflow-lint`, `smoke`, `zap`, `policy-test`, `policy-check`, `all`.
CI calls these same targets (make is preinstalled on GitHub runners). Tool image versions are pinned at the top
of the Makefile; keep them in sync with the workflows.

## Build phases

| # | Phase | Status |
|---|-------|--------|
| 0 | Scaffolding, CLAUDE.md files, `git init` | done |
| 1 | App, tests, Dockerfile | done |
| 2 | `infra/bootstrap` stack | done |
| 3 | `infra/modules/*` and `infra/envs/dev` | done |
| 4 | Policy as code (Rego rules and tests) | done |
| 5 | PR workflow (`ci.yml`) | done |
| 6 | Deploy and destroy workflows | done |
| 7 | README (diagram, controls table, costs), threat model | done |

Update this table when a phase is finished. Each phase is its own commit.

## Keeping the docs true

`README.md` (controls table, cost table, limitations), `docs/threat-model.md`, `docs/decisions.md`
and `docs/deploying.md` make specific claims about the code. When a change affects one (a new
control, resource, cost, workflow step or command), update the doc in the same commit. Check
claims against the code rather than memory, re-check AWS prices online before changing cost
numbers, and render changed Mermaid diagrams (`minlag/mermaid-cli`) before committing.
