# Deploying to your own AWS account

This runbook takes the project from a fresh AWS account to a running API, and back to zero.
Plan on about an hour, most of it waiting on the first apply.

You apply the **bootstrap** stack once from your machine. After that, GitHub Actions deploys
everything else; you never run `terraform apply` on the dev stack yourself.

## 0. Prerequisites

- An AWS account with MFA on the root user, and an admin identity for daily use. IAM Identity
  Center (SSO) is best: its credentials are short-lived.
- Locally: Docker, `make`, [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html),
  `jq`, and optionally the [GitHub CLI](https://cli.github.com/) (`gh`).
- The repository on GitHub, forked or pushed. If it isn't `dnawabi-sys/aegis-aws-devsecops`,
  set `github_repository` in step 1: the CI roles trust only that repository.

Terraform runs in Docker, with short-lived credentials exported from your AWS CLI session:

```bash
aws sso login --profile aegis-admin        # or however you sign in
eval "$(aws configure export-credentials --profile aegis-admin --format env)"

tf() {
  docker run --rm -i -u "$(id -u):$(id -g)" -e HOME=/tmp \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_REGION=us-east-1 \
    -v "$PWD:/work" -w /work hashicorp/terraform:1.17.3 "$@"
}
```

Run every command below from the repository root.

## 1. Apply bootstrap

```bash
cp infra/bootstrap/terraform.tfvars.example infra/bootstrap/terraform.tfvars
# edit it: alert_email, allowed_account_id (your 12-digit ID), github_repository if forked.
# The file is gitignored; never commit it.

tf -chdir=infra/bootstrap init
tf -chdir=infra/bootstrap plan -out=tfplan     # read it before applying
tf -chdir=infra/bootstrap apply tfplan
```

If the account already has a GitHub OIDC provider, set `create_github_oidc_provider = false`.

## 2. Move bootstrap state into the bucket it just created

```bash
tf -chdir=infra/bootstrap output -raw bootstrap_backend_config > infra/bootstrap/backend.hcl
# uncomment the backend "s3" block in infra/bootstrap/versions.tf (it holds no account IDs), then:
tf -chdir=infra/bootstrap init -migrate-state -backend-config=backend.hcl
rm infra/bootstrap/terraform.tfstate*          # optional cleanup, once init confirms the migration
```

Commit the uncommented backend block. `backend.hcl` stays gitignored.

## 3. Configure the GitHub repository

**Variables** (Settings → Secrets and variables → Actions → Variables). None of them is secret:

```bash
tf -chdir=infra/bootstrap output -json github_actions_variables \
  | jq -r 'to_entries[] | "\(.key)\t\(.value)"' \
  | while IFS=$'\t' read -r name value; do gh variable set "$name" --body "$value"; done
```

**Optional secret** for alarm emails. It's a secret only so it stays out of the public logs:

```bash
gh secret set ALERT_EMAIL        # prompts for the value
```

**Environment:** Settings → Environments → New environment `dev`.
- Deployment branches and tags: **Selected branches** → `main`.
- Optional: add yourself as a **required reviewer**, so every deploy and destroy waits for a click.

**Branch protection:** Settings → Rules → New branch ruleset for `main`: require a pull request,
and require the CI status checks (they appear in the list after the first PR runs).

## 4. First deploy

Merge anything to `main`, or run **Actions → Deploy → Run workflow**. The run goes:

1. CI gates (about 10 minutes the first time, while tool images download)
2. `build-push`: build, Trivy, push `aegis-api:<sha>`, read the digest back from ECR
3. `deploy`: plan, policy gate, apply (the first apply takes a few minutes)
4. `verify`: smoke test and ZAP scan; the ZAP report is a run artifact

The API URL is in the run summary and on the `dev` environment page. If you set `ALERT_EMAIL`,
confirm the SNS subscription email AWS sends, or alarms won't reach you.

From now on, PRs get a plan comment and every merge to `main` deploys.

## 5. Call the API

Read the dev stack's outputs. Your admin credentials can read the state; this doesn't change
anything:

```bash
tf -chdir=infra/bootstrap output -raw dev_backend_config > infra/envs/dev/backend.hcl
tf -chdir=infra/envs/dev init -backend-config=backend.hcl
API_URL=$(tf -chdir=infra/envs/dev output -raw api_url)
POOL_ID=$(tf -chdir=infra/envs/dev output -raw user_pool_id)
export AEGIS_CLIENT_ID=$(tf -chdir=infra/envs/dev output -raw user_pool_client_id)
```

Create a user. Sign-up is admin-only. The password goes through a private temp file, never the
command line:

```bash
USERNAME=you@example.com
aws cognito-idp admin-create-user --user-pool-id "$POOL_ID" --username "$USERNAME" \
  --user-attributes Name=email,Value="$USERNAME" Name=email_verified,Value=true --message-action SUPPRESS

read -rsp 'Password (14+ characters, upper, lower, digit, symbol): ' AEGIS_PASSWORD; echo
export AEGIS_PASSWORD POOL_ID USERNAME
req=$(mktemp)
python3 -c 'import json,os; print(json.dumps({"UserPoolId": os.environ["POOL_ID"], "Username": os.environ["USERNAME"], "Password": os.environ["AEGIS_PASSWORD"], "Permanent": True}))' > "$req"
aws cognito-idp admin-set-user-password --cli-input-json "file://$req"; rm -f "$req"
```

Get a token and use it:

```bash
TOKEN=$(scripts/get-token.sh "$USERNAME")       # uses AEGIS_PASSWORD and AEGIS_CLIENT_ID
curl -s -X POST "$API_URL/tasks" -H "Authorization: $TOKEN" -H 'Content-Type: application/json' \
  -d '{"title": "first task"}'
curl -s "$API_URL/tasks" -H "Authorization: $TOKEN"
unset AEGIS_PASSWORD TOKEN
```

Requests with no token or a bad one get `401`; another user's task IDs get `404`.

## 6. Optional features

Each costs money while it exists; see the cost table in the [README](../README.md#cost).

- **WAF:** set the `enable_waf` default to `true` in `infra/envs/dev/variables.tf` and merge.
  CI doesn't read tfvars files, so the change goes through a PR and shows in the plan comment.
- **GuardDuty / Security Hub:** set `enable_guardduty` / `enable_securityhub` in
  `infra/bootstrap/terraform.tfvars` and re-apply bootstrap (step 1's plan and apply).

## 7. Tear down

**The workload (stops almost all cost):** Actions → Destroy → Run workflow → type `dev`. VPC
Lambda network interfaces can take 20–40 minutes to release; the job allows 90.

**Bootstrap (retiring the project):** about $1–3/month remains, mostly the KMS key. Bootstrap is
deliberately hard to delete:

1. Set `ecr_force_delete = true` in `terraform.tfvars` and apply.
2. Move state back to local: comment out the backend block, then
   `tf -chdir=infra/bootstrap init -migrate-state`.
3. Remove `prevent_destroy` from the state bucket in `state.tf` (it guards against exactly this).
4. `tf -chdir=infra/bootstrap destroy`. If the versioned state bucket still holds objects, empty
   it in the console first. The KMS key waits 7 days before it is deleted (no charge while pending).

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | Repository name, branch or environment doesn't match the role's trust (`github_repository`, `main`, `dev`) |
| `AccessDenied` on `iam:CreateRole` during deploy | A new role in `envs/` is missing `path = "/aegis/workload/"` or the permissions boundary |
| `AccessDenied` for a new resource type | The deploy role's policy in bootstrap needs that service; update `ci_deploy_policies.tf` and re-apply bootstrap |
| State write fails with `AccessDenied` | Backend config is missing `kms_key_id`; the bucket rejects non-KMS writes |
| Lambda: `image manifest ... not supported` | The image was built with a provenance attestation; build with `make build` |
| API returns `403 Missing Authentication Token` | Wrong path or method; routes are `/health`, `/tasks`, `/tasks/{id}` under the stage URL |
| `plan` and deploy jobs are skipped | The repository variables from step 3 aren't set |
