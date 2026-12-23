# Threat model

Scope: the dev environment (`infra/envs/dev`), the bootstrap stack that supports it
(`infra/bootstrap`), and the GitHub repository and workflows that change them. Method: STRIDE
per component. Each threat lists its mitigation, the file that implements it, and the risk that
remains.

## What we protect

| Asset | Why it matters |
|---|---|
| Users' tasks (DynamoDB) | Confidentiality and integrity of user data; no user may see another's tasks |
| User accounts (Cognito) | Account takeover gives access to that user's data |
| AWS account | Takeover means data theft, resource abuse (crypto mining) and an unbounded bill |
| CI/CD pipeline and its roles | Whoever controls the pipeline controls what runs in AWS |
| Terraform state | Holds resource IDs and config; tampering can redirect or destroy infrastructure |
| Release artifacts (images in ECR) | A swapped image runs attacker code with the function's permissions |

## Trust boundaries

```mermaid
flowchart LR
  internet(["Internet<br/>(untrusted)"]) -->|"B1: TLS, token check,<br/>throttling, optional WAF"| apigw["API Gateway"]
  apigw -->|"B2: invoke with<br/>verified claims"| lambda["Lambda in private VPC"]
  lambda -->|"B3: SG + endpoint policy"| ddb[("DynamoDB")]
  dev(["Contributors and<br/>fork PRs"]) -->|"B4: PR review,<br/>CI gates"| gh["GitHub Actions"]
  gh -->|"B5: OIDC, one sub per role,<br/>boundary, policy gate"| aws["AWS control plane"]
  admin(["Admin laptop"]) -->|"B6: bootstrap only"| aws
```

## Threats and mitigations

### Public API (API Gateway, Cognito): boundary B1

| STRIDE | Threat | Mitigation | Remaining risk |
|---|---|---|---|
| Spoofing | Calling task routes without a valid identity, or with a forged token | Cognito authorizer hardcoded on every task route, with no variable that could turn it off ([api main.tf](../infra/modules/api/main.tf)). The smoke test sends no token and a forged `alg: none` token after every deploy (both must get 401). | `/health` is public by design and returns only the status and version |
| Spoofing | Password guessing, credential stuffing | 14-character minimum; admin-only user creation (no public sign-up); `prevent_user_existence_errors` stops account enumeration; Cognito's built-in sign-in throttling; optional TOTP MFA ([cognito.tf](../infra/modules/api/cognito.tf)) | MFA is optional rather than required, to keep the demo easy to use; required for any real deployment |
| Tampering | Injection through request bodies, query or path | Pydantic models reject unknown fields and enforce lengths; task IDs must be 32 hex characters; DynamoDB expressions use placeholders, never string building ([models.py](../app/src/aegis_api/models.py), [repository.py](../app/src/aegis_api/repository.py)) | Bugs in FastAPI or Pydantic themselves; pip-audit and Dependabot limit how long a known one stays |
| Repudiation | A user denies an action, or abuse can't be traced | JSON access logs with request ID, source IP and user (`sub`); CloudTrail for every control-plane call | Data-plane DynamoDB events aren't logged (CloudTrail data events cost money); the access log covers each API call |
| Information disclosure | Tokens or user data leaking into logs | Request/response data tracing off; execution logs at ERROR only; WAF logs redact the `authorization` header; errors return a generic message, never stack traces | The Lambda's own logs depend on the app never logging bodies, which is code review's job |
| Information disclosure | Browser-side issues (clickjacking, MIME sniffing, caching) | HSTS, CSP `default-src 'none'`, `nosniff`, `X-Frame-Options: DENY`, CORP and `no-store` on app responses *and* API Gateway's own errors; checked by tests, the smoke test and ZAP | none significant: this is a JSON API with no HTML |
| Denial of service | Request floods; an unbounded bill | Stage throttling (10 rps, burst 20); optional WAF per-IP rate limit and managed rules; Lambda timeout ≤ 29 s; on-demand DynamoDB; alarms on 4xx rate and throttles; budget alert | Without WAF, a distributed flood can exhaust the throttle and deny legitimate users (it can't run up much cost, though) |
| Elevation of privilege | Reading or changing another user's tasks (IDOR) | Identity comes only from verified claims in the API Gateway event, never from headers or body; every key is `USER#<sub>`; reads and updates are conditional on that key. Covered by cross-user tests ([auth.py](../app/src/aegis_api/auth.py), [test_tasks.py](../app/tests/test_tasks.py)) | none known |

### Function and data (Lambda, DynamoDB): boundaries B2 and B3

| STRIDE | Threat | Mitigation | Remaining risk |
|---|---|---|---|
| Tampering | A compromised function or dependency calls out to an attacker server, or pulls more code | No internet gateway or NAT; the security group allows only egress on 443 to the DynamoDB prefix list. Policies deny IGW, NAT and EIP creation, and Rego rejects them in plans ([network](../infra/modules/network), [network.rego](../policy/terraform/network.rego)) | Exfiltration through DynamoDB itself into the project's own table (the endpoint policy blocks other tables) |
| Information disclosure | The function's role used to read other data | Role allows only `GetItem`/`PutItem`/`UpdateItem`/`DeleteItem`/`Query` on its own table (no `Scan`), writes to its own log group, the platform key and X-Ray; capped by the permissions boundary ([service](../infra/modules/service), [boundary.tf](../infra/bootstrap/boundary.tf)) | KMS access is `Decrypt`/`GenerateDataKey` on the shared platform key (see [decisions](decisions.md)); a `kms:ViaService` condition would narrow it further once it can be tested against real AWS |
| Information disclosure | Data at rest read from storage or a backup | DynamoDB, logs, SNS, ECR, state and Lambda environment variables all encrypted with the customer-managed key, rotated yearly; Rego and Checkov fail anything unencrypted | Anyone with `kms:Decrypt` on the key *and* read access to a store can read it, which is why both are scoped |
| Tampering / DoS | Accidental or malicious deletion of data | Point-in-time recovery (35 days); deletion protection is a variable (off in dev so teardown works, on for prod) | In dev, a destroy deletes the table; PITR doesn't survive table deletion |

### Pipeline and cloud identity (GitHub, CI roles): boundaries B4 and B5

| STRIDE | Threat | Mitigation | Remaining risk |
|---|---|---|---|
| Spoofing | Stolen long-lived AWS keys | There are none: CI uses GitHub OIDC, sessions last 1–2 hours, and gitleaks scans the full history | A compromised GitHub account with write access to `main` can still deploy; branch protection and required reviews are the control |
| Spoofing | Another repo or branch assuming the CI roles | Each role trusts one exact `sub`: the plan role trusts PRs and `main`, the push role only `main`, the deploy role only the `dev` environment ([oidc.tf](../infra/bootstrap/oidc.tf)); tests fail on wildcard trusts | GitHub as the identity provider is trusted |
| Tampering | A malicious PR running code with cloud access | Fork PRs get no OIDC token and the plan job is skipped for them; `pull_request_target` is never used; the plan role is read-only and explicitly denied data and secret reads | A same-repo branch PR can run its own workflow code with the plan role's read-only access; only collaborators can open those |
| Tampering | Script injection through PR titles or branch names | Untrusted values reach scripts only through `env:`, never `${{ }}` inside `run:`; actionlint and zizmor gate every workflow change | none known |
| Elevation of privilege | The deploy role used to grant itself admin | It can create roles only under `/aegis/workload/` *with* the boundary attached; it can pass roles only to Lambda and flow logs; it is explicitly denied any change to the boundary, the CI roles and their policies; it is region-locked ([ci_deploy_policies.tf](../infra/bootstrap/ci_deploy_policies.tf)) | Within its scope (`aegis-*` resources) it can still delete or misconfigure the workload; the policy gate and plan review limit that |
| Tampering | A Terraform change that weakens security (public SG, no boundary, unencrypted logs) | Checkov and tflint on every PR; Rego policies on the real plan on PRs *and* on the exact plan before apply ([policy/](../policy)) | Policies cover the rules written so far; a new resource type needs new rules |
| Tampering | Terraform state edited or rolled back | Bucket versioning, KMS-only writes, TLS only, public access blocked; CI roles can reach only `envs/*`, never `bootstrap/` ([state.tf](../infra/bootstrap/state.tf)) | The admin who applies bootstrap can change anything, as expected for a root of trust |

### Supply chain and releases

| STRIDE | Threat | Mitigation | Remaining risk |
|---|---|---|---|
| Tampering | A hijacked action tag (as with `tj-actions/changed-files`, 2025) | Every action pinned to a full commit SHA; zizmor's online audits flag impostor commits; scanners run as pinned Docker images, not marketplace actions | A malicious commit at the pinned SHA; Dependabot bumps are reviewed PRs |
| Tampering | A malicious or vulnerable Python package | All dependencies hash-pinned (`--require-hashes`); pip-audit gate; Dependabot with a 7-day cooldown, so a freshly published bad release has time to be pulled first | Hash pinning stops substitution, not a malicious version you choose to upgrade to |
| Tampering | A changed base image or deployed image | Base image pinned by digest; Lambda deployed by digest; ECR tags immutable; Trivy scans the exact bits that get pushed; SBOM stored per release | Images aren't signed (Lambda can't verify signatures on container images), so the trust anchor is ECR plus the push role |
| Information disclosure | Vulnerable OS or library packages in the image | OS packages upgraded at build; pip and its bundled wheels removed; Trivy fails on fixable HIGH/CRITICAL; ECR scans on push | Unfixed CVEs (no patch yet) are reported to code scanning but don't block |

### Account level: boundary B6

| Threat | Mitigation | Remaining risk |
|---|---|---|
| Unnoticed changes or intrusion | CloudTrail (multi-region, log file validation, KMS); IAM Access Analyzer for external access; optional GuardDuty and Security Hub | GuardDuty is off by default (cost), so threat detection relies on alarms and CloudTrail review |
| Data exposed by a public S3 bucket | Account-wide S3 public access block plus per-bucket blocks | none significant |
| Runaway cost (also a DoS-by-billing vector) | Budget alert at 50% and 100% of actual spend and 100% of forecast; throttling; idle-cost resources behind toggles | Budgets alert but don't stop spending |

## Out of scope

- Compromise of AWS, GitHub or Cognito themselves.
- The admin's workstation and their AWS credentials (bootstrap's root of trust). Use SSO or MFA.
- Client applications. There is no front end; clients get tokens with [get-token.sh](../scripts/get-token.sh).
- Compliance frameworks (SOC 2, HIPAA). Security Hub's foundational standard can be enabled to start.

## Next steps

1. Authenticated ZAP scans with a dedicated test user, then make ZAP a gate.
2. Required MFA and Cognito threat protection (Plus tier) for anything beyond a demo.
3. Required reviewers on the GitHub environment, and a separate `prod` with its own deploy role.
4. DynamoDB data-plane events in CloudTrail, if the extra cost is acceptable.
