#!/usr/bin/env bash
# Post-deploy smoke test. Checks what must be true of the live API without needing a user:
#   - /health answers 200 with the security headers
#   - task routes refuse requests with no token or a forged token (401)
#
#   scripts/smoke.sh https://<id>.execute-api.us-east-1.amazonaws.com/v1
#   make smoke API_URL=...
#
# Retries /health for a while first: a new API Gateway deployment takes a few seconds to answer.
set -euo pipefail

base="${1:?usage: smoke.sh <api-base-url>}"
base="${base%/}"

failures=0
body_file="$(mktemp)"
headers_file="$(mktemp)"
trap 'rm -f "$body_file" "$headers_file"' EXIT

pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

# request <method> <path> [curl args...]: sets $status; body and headers go to temp files.
request() {
  local method="$1" path="$2"
  shift 2
  status=$(curl -sS -o "$body_file" -D "$headers_file" -w '%{http_code}' --max-time 15 \
    -X "$method" "$@" "${base}${path}") || status="000"
}

expect_status() {
  local want="$1" what="$2"
  if [[ "$status" == "$want" ]]; then pass "$what -> $status"; else fail "$what -> $status (want $want)"; fi
}

# expect_header <name> <regex>: case-insensitive name, value must match the regex.
expect_header() {
  local name="$1" pattern="$2" value
  value=$(grep -i "^${name}:" "$headers_file" | head -n1 | cut -d: -f2- | sed 's/^ *//; s/\r$//') || true
  if [[ "$value" =~ $pattern ]]; then pass "  header ${name}"; else fail "  header ${name}: '${value}' (want /${pattern}/)"; fi
}

echo "Smoke test: ${base}"

for attempt in $(seq 1 12); do
  request GET /health
  [[ "$status" == "200" ]] && break
  echo "  /health -> ${status}, retrying (${attempt}/12)"
  sleep 5
done

expect_status 200 "GET /health"
if grep -q '"status": *"ok"' "$body_file"; then pass '  body has "status": "ok"'; else fail "  body: $(head -c 200 "$body_file")"; fi
expect_header Strict-Transport-Security 'max-age=[0-9]+'
expect_header X-Content-Type-Options '^nosniff$'
expect_header X-Frame-Options '^DENY$'
expect_header Content-Security-Policy "default-src 'none'"
expect_header Cache-Control 'no-store'
expect_header Cross-Origin-Resource-Policy '^same-origin$'

request GET /tasks
expect_status 401 "GET /tasks without a token"
expect_header X-Content-Type-Options '^nosniff$'
expect_header Strict-Transport-Security 'max-age=[0-9]+'
expect_header Cross-Origin-Resource-Policy '^same-origin$'

# Well-formed but unsigned JWT (alg "none", sub "attacker"): must be rejected, not decoded and
# trusted. Built at runtime so the test input is readable (and isn't mistaken for a leaked token).
b64url() { printf '%s' "$1" | base64 | tr '+/' '-_' | tr -d '=\n'; }
forged="$(b64url '{"alg":"none","typ":"JWT"}').$(b64url '{"sub":"attacker","token_use":"id"}')."
request GET /tasks -H "Authorization: ${forged}"
expect_status 401 "GET /tasks with a forged token"

request POST /tasks -H 'Content-Type: application/json' --data '{"title":"smoke"}'
expect_status 401 "POST /tasks without a token"

request DELETE "/tasks/$(printf '%032d' 0)"
expect_status 401 "DELETE /tasks/{id} without a token"

if ((failures > 0)); then
  echo "Smoke test failed: ${failures} check(s)."
  exit 1
fi
echo "Smoke test passed."
