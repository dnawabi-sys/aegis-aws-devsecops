# Aegis: a DevSecOps pipeline for a secure AWS environment

[![Deploy](https://github.com/dnawabi-sys/aegis-aws-devsecops/actions/workflows/deploy.yml/badge.svg)](https://github.com/dnawabi-sys/aegis-aws-devsecops/actions/workflows/deploy.yml)

A small serverless tasks API on AWS, with the security work around it as the main point. The
infrastructure is Terraform. GitHub Actions deploys it with short-lived OIDC credentials only.
Every change is checked by tests, scanners and policy as code before anything reaches AWS. The
environment costs about **$1–3 a month while idle**.

**What this project demonstrates**

- **Infrastructure as code:** Terraform with reusable modules, two stacks with separate blast
  radius, remote state that is encrypted, versioned and locked, and offline `terraform test`
  suites.
- **Least-privilege identity:** GitHub OIDC instead of access keys. Three CI roles each trust
  exactly one branch, event or environment. A permissions boundary caps every role the pipeline
  creates.
- **Network isolation:** the Lambda runs in a VPC with no internet gateway and no NAT. It can
  reach exactly one thing, its own DynamoDB table, through a gateway endpoint.
- **Shift-left security:** secret scanning, SAST, dependency audit, IaC scanning, container CVE
  scanning, an SBOM, workflow linting and OPA/Rego policies run on every pull request, against
  the real Terraform plan.
- **Supply chain:** dependencies hash-pinned, base image pinned by digest, actions pinned by
  commit SHA, deploys by image digest, Dependabot with a cooldown.
- **Operations:** encrypted logs with retention, alarms sent to an encrypted SNS topic, a
  dashboard, a budget alert, and a one-click teardown.

## Architecture

```mermaid
flowchart LR
  client(["Client"]) -->|"HTTPS + Cognito ID token"| apigw

  subgraph public["AWS managed edge"]
    waf["WAF (optional): rate limit,<br/>IP reputation, OWASP rules"] -.-> apigw
    apigw["API Gateway (REST)<br/>throttling, JSON access logs"]
    cognito["Cognito user pool<br/>admin-created users, optional MFA"]
    apigw -->|"verify token"| cognito
  end

  subgraph vpc["VPC: private subnets, no internet gateway, no NAT"]
    lambda["Lambda (container image)<br/>FastAPI + Mangum"]
    endpoint["DynamoDB gateway endpoint<br/>policy: this table only"]
  end

  apigw -->|"invoke"| lambda
  lambda -->|"SG: egress 443 to the<br/>DynamoDB prefix list only"| endpoint
  endpoint --> ddb[("DynamoDB<br/>point-in-time recovery")]

  lambda -.-> logs["CloudWatch Logs<br/>+ alarms → SNS"]
```

A request carries a Cognito ID token. API Gateway rejects any request without a valid token
before the function runs. The app reads the user's identity only from the claims API Gateway
verified, and keys every item by that user. One user can't read or change another user's tasks,
even by guessing an ID.

One customer-managed KMS key encrypts everything at rest: Terraform state, ECR images, logs,
DynamoDB, SNS and Lambda environment variables.

The account baseline lives in its own stack: CloudTrail, IAM Access Analyzer, the account-wide
S3 public access block, EBS default encryption, a password policy and a budget alert.
GuardDuty, Security Hub and WAF are behind toggles that default to off, because they cost money
while idle.

## Pipeline

```mermaid
flowchart LR
  pr["Pull request"] --> gates
  subgraph gates["CI gates (parallel)"]
    direction TB
    g1["gitleaks: full history"]
    g2["ruff · bandit · pip-audit · pytest 90% gate"]
    g3["terraform validate + test · tflint · Checkov"]
    g4["conftest: Rego unit tests"]
    g5["hadolint · Trivy · SBOM"]
    g6["actionlint · zizmor"]
  end
  gates --> plan["terraform plan<br/>+ Rego policy check<br/>→ PR comment"]

  main["Merge to main"] --> gates2["same CI gates"] --> build["build · Trivy · push<br/>by digest"]
  build --> deploy["plan → policy gate → apply<br/>(environment: dev)"] --> verify["smoke test<br/>+ ZAP API scan"]
```

- **PRs** ([ci.yml](.github/workflows/ci.yml)): every gate runs the same `make` target you run
  locally, in the same pinned Docker image. The `plan` job signs in with a read-only role and
  plans the dev stack. It checks that plan with the Rego policies and posts it as a PR comment,
  with account IDs masked.
- **Main** ([deploy.yml](.github/workflows/deploy.yml)): reruns all the gates. It then builds the
  image, scans those exact bits and pushes them, and deploys **by digest**. The policies run
  again on the exact plan being applied. A smoke test and an OWASP ZAP scan check the live API.
- **Teardown** ([destroy.yml](.github/workflows/destroy.yml)): manual, and you have to type the
  environment name. It removes the whole workload stack.

## Security controls

| Control | Where | Verified by |
|---|---|---|
| No long-lived cloud credentials: CI uses GitHub OIDC, and each role trusts one exact `sub` claim | [oidc.tf](infra/bootstrap/oidc.tf) | Terraform tests (a wildcard trust fails them) |
| Deploy role scoped to `aegis-*` ARNs and one region; explicitly denied IGW/NAT/EIP and any change to its own roles | [ci_deploy_policies.tf](infra/bootstrap/ci_deploy_policies.tf) | Terraform tests, Checkov |
| Every role the pipeline creates must carry the permissions boundary and a fixed IAM path | [boundary.tf](infra/bootstrap/boundary.tf), [iam.rego](policy/terraform/iam.rego) | IAM condition at apply time; conftest on every plan |
| Private network: no internet route, Lambda egress only to DynamoDB, endpoint policy only for this table | [network](infra/modules/network) | Terraform tests, [network.rego](policy/terraform/network.rego) |
| Encryption at rest with a customer-managed KMS key (rotated yearly) for every data store and log | [kms.tf](infra/bootstrap/kms.tf), all modules | Checkov; DynamoDB, logs and Lambda Rego rules |
| Terraform state: versioned, KMS-only writes, TLS only, public access blocked, native locking | [state.tf](infra/bootstrap/state.tf) | Bucket policy denies; Terraform tests |
| Authentication on every task route (hardcoded, no switch to turn it off); admin-only sign-up; 14-character passwords; optional TOTP MFA; 60-minute tokens; no user-enumeration errors | [api module](infra/modules/api) | Terraform tests; smoke test sends no token and a forged `alg: none` token (both 401) |
| Tenant isolation: identity only from verified claims; partition key `USER#<sub>` | [app](app/src/aegis_api) | pytest cross-user tests |
| Strict input validation: unknown fields rejected, length limits, ID format checked | [models.py](app/src/aegis_api/models.py) | pytest (422 cases) |
| Abuse limits: API throttling (10 rps, burst 20); optional WAF rate limit and managed rules | [api module](infra/modules/api) | Checkov |
| Security headers (HSTS, CSP, nosniff, frame deny, CORP, no-store) on app *and* API Gateway error responses | [main.py](app/src/aegis_api/main.py), [api main.tf](infra/modules/api/main.tf) | pytest, smoke test, ZAP |
| Logging without secrets: JSON access logs, request/response data tracing off, every log group KMS-encrypted with set retention; VPC flow logs; CloudTrail with log file validation | modules, [cloudtrail.tf](infra/bootstrap/cloudtrail.tf) | [logs.rego](policy/terraform/logs.rego), Checkov |
| Detection: alarms for errors, throttles, latency, 5xx and 4xx rate, sent to an encrypted SNS topic; budget alert; Access Analyzer | [observability](infra/modules/observability), [baseline.tf](infra/bootstrap/baseline.tf) | Terraform tests |
| Supply chain: hash-pinned Python deps, digest-pinned base image, SHA-pinned actions, version-pinned tool images, Dependabot with a 7-day cooldown | [requirements.txt](app/requirements.txt), [Dockerfile](app/Dockerfile), workflows | `pip --require-hashes`, zizmor |
| Hardened image: OS packages patched at build, pip removed, no fixable HIGH/CRITICAL CVEs, SBOM per release | [Dockerfile](app/Dockerfile) | Trivy gate, hadolint, Syft |
| Immutable releases: ECR tags immutable, scanned on push; Lambda deployed by digest only | [ecr.tf](infra/bootstrap/ecr.tf), [service](infra/modules/service) | Variable validation, [lambda.rego](policy/terraform/lambda.rego) |
| Pipeline hardening: read-only default token, per-job permissions, no `pull_request_target`, untrusted input only via `env:`, no persisted git credentials, no cloud access for fork PRs | [.github/workflows](.github/workflows) | actionlint, zizmor |
| Policy gate before apply: the exact plan being applied must pass every Rego rule | [deploy.yml](.github/workflows/deploy.yml), [policy/](policy) | conftest |
| Secrets never committed: gitleaks over the full history; account IDs and emails only in gitignored files and repo settings | [.gitignore](.gitignore) | gitleaks |

The [threat model](docs/threat-model.md) maps these controls to specific threats and lists the
risk that remains.

## Cost

Prices are us-east-1 list prices, checked December 2026. Idle means deployed, with no traffic.

| Item | Idle cost / month | Notes |
|---|---|---|
| KMS customer-managed key | $1.00 → $3.00 | $1/key. Yearly automatic rotation adds $1/month for each of the first two rotations: $1 in year 1, $2 in year 2, then $3. |
| ECR image storage | ~$0.05–0.10 | $0.10/GB-month. The lifecycle policy keeps the last 15 images, and shared layers are stored once. |
| S3 (Terraform state, CloudTrail logs) | < $0.10 | Small objects. The first CloudTrail management-event trail is free. |
| CloudWatch Logs, 6 alarms, 1 dashboard | ~$0 | Free tier covers up to 10 alarms and 3 dashboards. |
| API Gateway, Lambda, DynamoDB, Cognito, SNS | ~$0 | Pay per request; Cognito is free up to 10,000 monthly active users. |
| VPC, subnets, gateway endpoint, IAM, Access Analyzer, budget | $0 | No NAT gateway (~$33/month) and no interface endpoints (~$7/month each), by design. |
| **Total** | **~$1–3** | Optional extras below are off by default. |
| WAF (`enable_waf`) | ~$9 | $5 web ACL + $1 × 4 rules and rule groups. AWS's pricing from Feb 2027: ~$7.30 per protected resource. |
| GuardDuty (`enable_guardduty`) | ~$1–5 | 30-day free trial, then usage-based. |
| Security Hub (`enable_securityhub`) | varies | Per check; most controls also need AWS Config, which costs extra. |

The budget alert emails at 50% and 100% of a $10 monthly budget, and when forecast spend
passes 100%. The Destroy workflow removes everything but the bootstrap stack. The
[decisions](docs/decisions.md) doc explains the cost tradeoffs, including the single KMS key.

## Run it locally (no AWS account needed)

You need Docker and `make`. Every tool runs in a pinned container, so nothing else is installed.

```bash
make help          # list targets
make all           # every check: lint, tests, Terraform, policies, workflows, scans
make test          # app tests (Python 3.13) with the 90% coverage gate
make tftest        # Terraform tests for every module and stack, offline
make policy-test   # Rego unit tests plus good and bad plan fixtures
make scan          # gitleaks, Checkov, hadolint, Trivy
```

To deploy into your own AWS account, follow [docs/deploying.md](docs/deploying.md). It covers
bootstrap, repository settings, the first deploy, calling the API and teardown.

## Repository layout

```
app/                  Python tasks API (FastAPI + Mangum), tests, hardened Dockerfile
infra/bootstrap/      one-time admin stack: state, KMS, ECR, OIDC + CI roles, boundary, account baseline
infra/modules/        network, data, service, api, observability (each with offline tests)
infra/envs/dev/       the dev environment, applied only by CI
policy/               OPA/Rego rules for Terraform plans, unit tests, plan fixtures
.github/workflows/    ci.yml (PR gates + plan), deploy.yml, destroy.yml
scripts/              smoke test, Cognito token helper
docs/                 threat model, design decisions, deployment runbook
```

## Limitations and next steps

- **Not deployed yet.** The author has no AWS account at the time of writing. Everything is
  validated locally and in CI without AWS. The Rego policies are tested against hand-built plan
  fixtures in the real plan JSON format. The `plan` and deploy jobs stay skipped until the
  repository variables exist.
- **ZAP is unauthenticated and report-only.** It checks the public surface (`/health`, the 401
  responses, headers). Authenticated scanning with a dedicated test user, then making ZAP a
  gate, is the next step.
- **One environment.** Adding `prod` means copying `infra/envs/dev` (resource names, IAM
  scoping and policies already key off the environment name). It also means adding a `prod`
  GitHub environment with required reviewers, and letting the deploy role trust that
  environment, which is a bootstrap change.
- **One KMS key** for every service, a deliberate cost tradeoff ([decisions](docs/decisions.md)).
- **Account IDs appear in CI logs** inside role ARNs (AWS doesn't treat them as secret). They are
  masked after sign-in and in PR comments.
