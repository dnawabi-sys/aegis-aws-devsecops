#!/usr/bin/env bash
# Sign in to the dev user pool and print an ID token for calling the API.
#
#   export TOKEN=$(scripts/get-token.sh you@example.com)
#   curl -H "Authorization: $TOKEN" "$(terraform -chdir=infra/envs/dev output -raw api_url)/tasks"
#
# Create the user first (an admin must; self sign-up is disabled):
#   aws cognito-idp admin-create-user --user-pool-id <pool> --username you@example.com
#   aws cognito-idp admin-set-user-password --user-pool-id <pool> --username you@example.com --password '<pw>' --permanent
#
# The password comes from a prompt (or $AEGIS_PASSWORD) and reaches the AWS CLI through a
# private temp file, never as a command-line argument, so it isn't visible in shell history
# or the process list.
set -euo pipefail

username="${1:?usage: get-token.sh <email>}"
client_id="${AEGIS_CLIENT_ID:-$(terraform -chdir="$(dirname "$0")/../infra/envs/dev" output -raw user_pool_client_id)}"

if [[ -z "${AEGIS_PASSWORD:-}" ]]; then
  read -r -s -p "Password for ${username}: " AEGIS_PASSWORD
  echo >&2
fi

request_file="$(mktemp)" # created with mode 600
trap 'rm -f "$request_file"' EXIT

AEGIS_USERNAME="$username" AEGIS_PASSWORD="$AEGIS_PASSWORD" python3 -c '
import json, os
print(json.dumps({"AuthParameters": {"USERNAME": os.environ["AEGIS_USERNAME"], "PASSWORD": os.environ["AEGIS_PASSWORD"]}}))
' >"$request_file"

aws cognito-idp initiate-auth \
  --client-id "$client_id" \
  --auth-flow USER_PASSWORD_AUTH \
  --cli-input-json "file://${request_file}" \
  --query 'AuthenticationResult.IdToken' \
  --output text
