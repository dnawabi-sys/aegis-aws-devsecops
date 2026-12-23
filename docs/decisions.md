# Design decisions

Short records of the choices that shape this project: what was decided, why, and what it costs.
Most decisions trade a little realism for a large cost saving while keeping the security
properties; each record says where that line is.

## 1. Lambda container image, not ECS/Fargate

**Decision:** run the API as a Lambda function from a container image (FastAPI + Mangum, Python 3.13).

**Why:** Fargate needs a load balancer (~$16+/month) and a running task even when idle. Lambda
costs nothing idle and scales to zero. A container image (instead of a zip) keeps the image
supply-chain story: base image pinned by digest, Trivy scanning, an SBOM, deploy by digest.

**Tradeoff:** cold starts of a few hundred milliseconds, and a 29-second ceiling set by API
Gateway. Fine for a CRUD API.

## 2. API Gateway REST API, not HTTP API

**Decision:** use a REST API (v1) with a Cognito user-pool authorizer.

**Why:** WAF can attach only to REST APIs, and REST APIs offer request validation, per-method
throttling and customizable gateway responses (used to add security headers to errors).

**Tradeoff:** REST APIs cost more per request ($3.50 vs $1.00 per million), which is irrelevant
at this traffic.

## 3. Private VPC with no NAT gateway and no interface endpoints

**Decision:** the Lambda runs in private subnets with no internet route. Its only path out is
a free DynamoDB **gateway** endpoint.

**Why:** this is the strongest egress control: a compromised function has nowhere to send data
except its own table. It's also the cheapest: a NAT gateway costs ~$33/month and each interface
endpoint ~$7/month per AZ.

**Tradeoff:** the function can't call any other AWS API (no Secrets Manager, no SSM) without
adding interface endpoints. The app needs none. Logs and the Lambda service's own X-Ray trace
segments still work, because the Lambda service sends them from outside the VPC. Tracing inside
the code with the X-Ray SDK would need an X-Ray endpoint.

## 4. One customer-managed KMS key for everything

**Decision:** a single key, `alias/aegis-platform`, encrypts state, ECR, logs, DynamoDB, SNS and
Lambda environment variables.

**Why:** each key costs $1/month, plus up to $2/month more after automatic rotations. One key
per service would make encryption the biggest line on the bill.

**Tradeoff:** a principal allowed to use the key can decrypt more kinds of data than one
service's key would allow. Mitigations: IAM grants key use only alongside access to a specific
store, CloudWatch Logs use is bound to an encryption context in the key policy, and every use is
in CloudTrail. In production, split keys by data class (for example state and CI, application
data, logs).

## 5. Two Terraform stacks: bootstrap and environments

**Decision:** `infra/bootstrap` (state bucket, KMS, ECR, OIDC, CI roles, boundary, account
baseline) is applied once by an admin; `infra/envs/dev` (the workload) is applied only by CI.

**Why:** the pipeline should never be able to change its own permissions or the root of trust.
Splitting the stacks means the CI roles never need IAM rights over themselves, the boundary or
the state bucket, and their policies explicitly deny it.

**Tradeoff:** bootstrap changes need a human with admin credentials. That's intentional.

## 6. Permissions boundary plus a fixed IAM path for workload roles

**Decision:** the deploy role may create roles only under `/aegis/workload/` *and* only with
the `aegis-workload-boundary` boundary attached. Rego checks the same thing on every plan.

**Why:** a role that can create roles can normally make itself admin. The boundary caps what
any created role can ever do, whatever policy is attached to it. The path makes the IAM
conditions simple and auditable.

**Tradeoff:** every new workload permission must fit inside the boundary, so the boundary
changes (in bootstrap) when the workload grows.

## 7. Deploy by image digest; immutable tags

**Decision:** ECR tags are immutable, images are tagged with the git SHA, and Terraform's
`image_uri` must be `repo@sha256:...`. A validation rule and a Rego policy reject tags.

**Why:** a tag can point at different bytes over time; a digest can't. The scanned image is
provably the deployed image, and rollback means redeploying a known digest.

**Tradeoff:** the digest has to flow between jobs (only the digest itself, since GitHub drops
outputs containing masked account IDs).

## 8. Subnets placed by AZ ID, not AZ name

**Decision:** subnets use `availability_zone_id` (for example `use1-az1`), and the module rejects
`use1-az3`.

**Why:** AZ names map to different physical zones in each account; IDs are the same everywhere,
so the configuration means the same thing in any account. Lambda doesn't support `use1-az3`.

## 9. Policy as code on the plan, not just static scans

**Decision:** OPA/Rego rules (run with conftest) check the JSON Terraform plan, on PRs and again
on the exact plan before apply. Checkov and tflint still scan the source.

**Why:** a static scan sees code; a plan shows the resolved values that will reach AWS
(defaults, module wiring, computed tags). Rules on the plan also cover resources added later
without new configuration.

**Tradeoff:** a plan needs cloud credentials. Until an AWS account exists, the rules are
proven against hand-built fixtures in plan JSON format: one that must pass and one that must
fail every policy package.

## 10. Every tool in a pinned Docker image, driven by `make`

**Decision:** Terraform, tflint, Checkov, Trivy, gitleaks, Syft, conftest, hadolint, actionlint,
zizmor and ZAP all run as version-pinned containers. CI calls the same `make` targets.

**Why:** "works on my machine" and "passes in CI" become the same claim, with one place to bump
versions. It also avoids third-party marketplace actions for scanners, which are a
supply-chain risk.

**Tradeoff:** slower first runs while images download, and Docker is required.

## 11. Costly services behind toggles that default off

**Decision:** WAF (~$9/month), GuardDuty and Security Hub are variables that default to
`false`; each description states the cost.

**Why:** the goal is a secure environment that can stay deployed for ~$1–3/month. The code for
each feature is written, tested and scanned, so turning it on is a one-line change.

**Tradeoff:** the default deployment relies on API Gateway throttling (no WAF) and CloudTrail
plus alarms (no GuardDuty). The threat model records this as remaining risk.
