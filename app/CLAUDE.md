# App: Aegis tasks API

Python 3.13, FastAPI, Mangum (Lambda adapter, `lifespan="off"`). Lambda handler: `aegis_api.main.handler`.

## Layout

```
src/aegis_api/  main.py (app, routes, middleware, handler)  auth.py  models.py  repository.py  config.py
tests/          conftest.py (moto table, auth helper)  test_health.py  test_tasks.py  test_handler.py
Dockerfile  pyproject.toml  requirements.in  requirements.txt  requirements-dev.txt
```

## Routes

| Method | Path | Auth |
|---|---|---|
| GET | `/health` | public |
| GET, POST | `/tasks` | Cognito |
| GET, PATCH, DELETE | `/tasks/{task_id}` | Cognito |

## Rules

- **Identity comes only from API Gateway.** The user id is the Cognito `sub` from
  `request.scope["aws.event"]["requestContext"]["authorizer"]["claims"]`. Never read identity from
  headers, body or query. Missing claims → 401, even though API Gateway already enforces auth
  (defense in depth). No local auth-bypass flags or env vars.
- **Tenant isolation.** One table: `pk = USER#<sub>`, `sk = TASK#<id>`. Every read and write is
  keyed by the caller's own `pk`, so one user can never reach another user's items. Another
  user's task returns 404, not 403 (don't leak existence).
- Task ids are uuid4 hex; validate the path parameter with a regex. Use conditional writes
  (`attribute_not_exists` on create, `attribute_exists` on update and delete).
- Validation with Pydantic v2: `extra="forbid"`, whitespace stripped, length limits on all strings.
- Every response carries security headers (HSTS, `nosniff`, `X-Frame-Options: DENY`, CSP
  `default-src 'none'`, `Referrer-Policy: no-referrer`, `Cross-Origin-Resource-Policy: same-origin`,
  `Cache-Control: no-store`). API Gateway's 4xx/5xx gateway responses (`modules/api`) set the
  same headers except CSP; `scripts/smoke.sh` checks both after each deploy. Keep all three in sync.
- Errors never include stack traces or internal detail.
- `docs_url`, `redoc_url` and `openapi_url` are disabled in the deployed app. A script exports the
  OpenAPI schema at build time for the ZAP scan.
- Logging: stdlib `logging` only. Lambda's JSON log format adds structure. Never log tokens,
  request bodies or other PII.

## Dependencies

- Runtime deps go in `requirements.in`, compiled to `requirements.txt` with
  `pip-compile --generate-hashes`. The Dockerfile installs with `--require-hashes`.
- Dev deps (pytest, moto, httpx2, ruff, bandit, pip-audit, pytest-cov) go in `requirements-dev.in`,
  compiled to `requirements-dev.txt` (also hashed, and includes the runtime deps). `httpx2`, not
  `httpx`: Starlette 1.x's test client deprecated httpx.
- `make lock` uses `--allow-unsafe` because pip-audit depends on pip, and a hashed file must pin it.
- pip-audit runs as `pip-audit -r requirements.txt --disable-pip --require-hashes`.
- Regenerate pins inside `python:3.13-slim`, not with local Python 3.14.

## Tests

- pytest + moto (`mock_aws`). Clear cached settings and repository between tests.
- Tests use the **real** auth dependency: a small test ASGI wrapper puts a fake `aws.event` with
  claims into the scope. Don't use `dependency_overrides` for auth.
- At least one test goes through the Mangum `handler` with a realistic API Gateway REST proxy event.
- Must cover: cross-user isolation, 401 without claims, validation 422s, 404s, security headers.
- Coverage gate: 90%.
- Run in Docker: `docker run --rm -v "$PWD/app:/app" -w /app python:3.13-slim sh -c "pip install -r requirements-dev.txt && pytest"`
  (or `make test`).

## Lint

`ruff check`, `ruff format --check`, `bandit -r src`, `pip-audit -r requirements.txt`.

## Dockerfile

- Base `public.ecr.aws/lambda/python:3.13`, pinned by digest.
- Copy only `requirements.txt` and `src/aegis_api`, with no tests or dev deps in the image.
  `.dockerignore` is an allow-list.
- `dnf -y upgrade --releasever=latest` at build time: even the newest AWS base image carries
  fixable glibc/krb5/sqlite CVEs that fail the Trivy gate.
- pip is uninstalled (and `ensurepip/_bundled` deleted) after installing deps: it bundles old
  urllib3/msgpack/pkg_resources that Trivy flags, and the function never needs it.
- The image has no `find`; keep RUN steps to basic coreutils.
- Smoke-test locally with the Lambda Runtime Interface Emulator built into the base image:
  `docker run -p 127.0.0.1:9000:8080 -e TABLE_NAME=x aegis-api:local`, then POST an API Gateway
  event to `http://127.0.0.1:9000/2015-03-31/functions/function/invocations`.
- No `USER` or `HEALTHCHECK`: Lambda runs its own sandbox user and has no health checks. Skip those
  Checkov checks inline with that reason.
