# Local entry points. Every tool runs in a version-pinned Docker image, so the only
# requirements are Docker and make. CI runs the same images and versions.
#
# CI (.github/workflows/ci.yml) calls these same targets, so a green `make all` locally
# means the same checks pass in the pipeline.

SHELL := /bin/bash
.DEFAULT_GOAL := help

# ---- Pinned tool versions (keep in sync with .github/workflows) ----
PYTHON_IMAGE    := python:3.13-slim
TERRAFORM_IMAGE := hashicorp/terraform:1.17.3
TFLINT_IMAGE    := ghcr.io/terraform-linters/tflint:v0.66.0
CHECKOV_IMAGE   := bridgecrew/checkov:3.4.15
TRIVY_IMAGE     := aquasec/trivy:0.77.0
GITLEAKS_IMAGE  := zricethezav/gitleaks:v8.30.1
SYFT_IMAGE      := anchore/syft:v1.58.0
CONFTEST_IMAGE  := openpolicyagent/conftest:v0.71.1
HADOLINT_IMAGE  := hadolint/hadolint:v2.17.0
ZAP_IMAGE       := ghcr.io/zaproxy/zaproxy:2.17.1
ACTIONLINT_IMAGE := rhysd/actionlint:1.7.12
ZIZMOR_IMAGE     := ghcr.io/zizmorcore/zizmor:1.33.1

# ---- Project settings ----
IMAGE_NAME := aegis-api:local
TF_ROOTS   := infra/bootstrap infra/envs/dev
REPORTS    := reports

# Run containers as the current user so generated files aren't owned by root.
DOCKER_RUN := docker run --rm -u $(shell id -u):$(shell id -g) -e HOME=/tmp -v "$(CURDIR):/work" -w /work

# Terraform: one shared provider cache instead of a ~780 MB AWS provider copy in every
# stack and module folder.
TF_CACHE  := $(HOME)/.cache/terraform-plugins
TF_RUN    := docker run --rm -u $(shell id -u):$(shell id -g) -e HOME=/tmp -e TF_PLUGIN_CACHE_DIR=/tf-cache \
	-v "$(TF_CACHE):/tf-cache" -v "$(CURDIR):/work" -w /work
TF_TEST_DIRS := infra/bootstrap infra/envs/dev $(wildcard infra/modules/*)

.PHONY: help
help: ## List targets
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

$(REPORTS):
	@mkdir -p $(REPORTS)

# ---------------- App ----------------
# pip installs into $HOME (/tmp) because the container runs as a non-root user.
PY_RUN := $(DOCKER_RUN) -e PYTHONDONTWRITEBYTECODE=1 -e PIP_DISABLE_PIP_VERSION_CHECK=1 -w /work/app $(PYTHON_IMAGE) sh -c

.PHONY: test
test: ## Run app tests with coverage gate (python 3.13)
	$(PY_RUN) "pip install -q --no-warn-script-location --user -r requirements-dev.txt && python -m pytest -p no:cacheprovider"

.PHONY: lint
lint: ## Lint app: ruff, bandit, pip-audit
	$(PY_RUN) "pip install -q --no-warn-script-location --user -r requirements-dev.txt \
		&& python -m ruff check . \
		&& python -m ruff format --check . \
		&& python -m bandit -q -r src \
		&& python -m pip_audit -r requirements.txt --disable-pip --require-hashes"

.PHONY: lock
lock: ## Re-pin app dependencies with hashes (edit the .in files, then run this)
	$(PY_RUN) "pip install -q --no-warn-script-location --user pip-tools \
		&& python -m piptools compile -q --generate-hashes --allow-unsafe --strip-extras -o requirements.txt requirements.in \
		&& python -m piptools compile -q --generate-hashes --allow-unsafe --strip-extras -o requirements-dev.txt requirements-dev.in"

.PHONY: openapi
openapi: | $(REPORTS) ## Export the OpenAPI schema to reports/openapi.json (for ZAP)
	$(PY_RUN) "pip install -q --no-warn-script-location --user -r requirements-dev.txt && python scripts/export_openapi.py ../$(REPORTS)/openapi.json"

.PHONY: build
# Lambda runs x86_64 and rejects image indexes. BuildKit (buildx, as on GitHub runners) adds a
# provenance attestation that turns the image into an index, so turn it off there; the legacy
# builder never adds one and doesn't know the flag.
BUILD_FLAGS := --platform linux/amd64 $(shell docker buildx version >/dev/null 2>&1 && echo --provenance=false)

build: ## Build the Lambda container image (linux/amd64, single manifest)
	docker build $(BUILD_FLAGS) -t $(IMAGE_NAME) app

# ---------------- Terraform ----------------
.PHONY: fmt
fmt: ## Format all Terraform files
	$(TF_RUN) $(TERRAFORM_IMAGE) fmt -recursive infra

.PHONY: validate
validate: ## terraform fmt -check, then init (no backend) and validate each root
	@mkdir -p $(TF_CACHE)
	$(TF_RUN) $(TERRAFORM_IMAGE) fmt -check -recursive infra
	@for root in $(TF_ROOTS); do \
		echo "==> $$root"; \
		$(TF_RUN) -w /work/$$root $(TERRAFORM_IMAGE) init -backend=false -input=false >/dev/null || exit 1; \
		$(TF_RUN) -w /work/$$root $(TERRAFORM_IMAGE) validate || exit 1; \
	done

.PHONY: tflint
tflint: ## Lint Terraform with tflint (rules in infra/.tflint.hcl)
	$(DOCKER_RUN) -w /work/infra --entrypoint sh $(TFLINT_IMAGE) -c \
		"tflint --init --config /work/infra/.tflint.hcl >/dev/null && tflint --recursive --config /work/infra/.tflint.hcl --format compact"

.PHONY: tftest
tftest: ## Run Terraform native tests for stacks and modules (offline, no AWS)
	@mkdir -p $(TF_CACHE)
	@for root in $(TF_TEST_DIRS); do \
		[ -d "$$root/tests" ] || continue; \
		echo "==> $$root"; \
		$(TF_RUN) -w /work/$$root $(TERRAFORM_IMAGE) init -backend=false -input=false >/dev/null || exit 1; \
		$(TF_RUN) -w /work/$$root $(TERRAFORM_IMAGE) test || exit 1; \
	done

# ---------------- Security scans ----------------
.PHONY: secrets
secrets: ## Scan git history for secrets (gitleaks)
	$(DOCKER_RUN) $(GITLEAKS_IMAGE) git --redact --no-banner /work

.PHONY: checkov
checkov: | $(REPORTS) ## Scan Terraform and Dockerfile with Checkov (also writes reports/checkov.sarif)
	$(DOCKER_RUN) $(CHECKOV_IMAGE) -d /work --framework terraform dockerfile --compact --quiet \
		-o cli -o sarif --output-file-path console,/work/$(REPORTS)/checkov.sarif

.PHONY: hadolint
hadolint: ## Lint the Dockerfile
	docker run --rm -i $(HADOLINT_IMAGE) hadolint --failure-threshold warning - < app/Dockerfile

.PHONY: trivy
# Trivy talks to the Docker daemon as the current user, via the socket's group.
TRIVY_RUN := docker run --rm -u $(shell id -u):$(shell id -g) --group-add $(shell stat -c %g /var/run/docker.sock 2>/dev/null || echo 0) \
	-v /var/run/docker.sock:/var/run/docker.sock -v "$(HOME)/.cache/trivy:/tmp/trivy-cache" -v "$(CURDIR):/work" -w /work \
	$(TRIVY_IMAGE) image --cache-dir /tmp/trivy-cache

trivy: build ## Scan the built image: fail on fixable HIGH/CRITICAL
	@mkdir -p "$(HOME)/.cache/trivy"
	$(TRIVY_RUN) --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 $(IMAGE_NAME)

.PHONY: trivy-sarif
trivy-sarif: | $(REPORTS) ## Write MEDIUM+ image findings to reports/trivy.sarif (report only; run after build)
	@mkdir -p "$(HOME)/.cache/trivy"
	$(TRIVY_RUN) --format sarif --output /work/$(REPORTS)/trivy.sarif --severity MEDIUM,HIGH,CRITICAL --exit-code 0 $(IMAGE_NAME)

.PHONY: sbom
sbom: build | $(REPORTS) ## Generate a CycloneDX SBOM for the image
	docker run --rm -v /var/run/docker.sock:/var/run/docker.sock $(SYFT_IMAGE) $(IMAGE_NAME) -o cyclonedx-json > $(REPORTS)/sbom.cdx.json
	@echo "SBOM written to $(REPORTS)/sbom.cdx.json"

.PHONY: scan
scan: secrets checkov hadolint trivy ## Run all security scans

# ---------------- Workflows ----------------
# zizmor's online audits (impostor commits, known-vulnerable actions) need a GitHub token;
# without GH_TOKEN it runs the offline audits only.
.PHONY: workflow-lint
workflow-lint: ## Lint GitHub Actions workflows (actionlint + zizmor)
	$(DOCKER_RUN) $(ACTIONLINT_IMAGE) -color
	$(DOCKER_RUN) $(if $(GH_TOKEN),-e GH_TOKEN,) $(ZIZMOR_IMAGE) $(if $(GH_TOKEN),,--offline) .github

# ---------------- Live API checks (after deploy) ----------------
# Both need API_URL, the stage URL: terraform -chdir=infra/envs/dev output -raw api_url
.PHONY: smoke
smoke: ## Smoke-test a deployed API: make smoke API_URL=https://...
	@test -n "$(API_URL)" || { echo "API_URL is required"; exit 1; }
	scripts/smoke.sh "$(API_URL)"

# ZAP API scan driven by the exported OpenAPI schema. Report-only: findings (exit 1/2) don't
# fail the target, but a broken scan (exit 3+) does. The ZAP image runs as its own user, so
# the reports folder must be writable by it.
.PHONY: zap
zap: | $(REPORTS) ## OWASP ZAP API scan (report only): make openapi zap API_URL=https://...
	@test -n "$(API_URL)" || { echo "API_URL is required"; exit 1; }
	@test -f $(REPORTS)/openapi.json || { echo "run 'make openapi' first"; exit 1; }
	chmod a+w $(REPORTS)
	@rc=0; docker run --rm --network host -v "$(CURDIR)/$(REPORTS):/zap/wrk:rw" $(ZAP_IMAGE) \
		zap-api-scan.py -t openapi.json -f openapi -O "$(API_URL)" -I \
		-r zap-report.html -J zap-report.json || rc=$$?; \
	if [ $$rc -ge 3 ]; then echo "ZAP scan error (exit $$rc)"; exit $$rc; fi; \
	echo "ZAP report: $(REPORTS)/zap-report.html (exit $$rc; report only)"

# ---------------- Policy as code ----------------
.PHONY: policy-test
CONFTEST := $(DOCKER_RUN) $(CONFTEST_IMAGE)
POLICY_PACKAGES := iam dynamodb lambda logs tags network

policy-test: ## Rego fmt + unit tests; dev fixture must pass, insecure fixture must fail every package
	$(CONFTEST) fmt --check policy
	$(CONFTEST) verify --policy policy
	$(CONFTEST) test --all-namespaces --policy policy policy/fixtures/dev-plan.json
	@out=$$($(CONFTEST) test --all-namespaces --policy policy --no-color policy/fixtures/insecure-plan.json); \
	for ns in $(POLICY_PACKAGES); do \
		echo "$$out" | grep -q "terraform.$$ns " || { echo "insecure-plan.json: no failure from terraform.$$ns (rule broken?)"; exit 1; }; \
	done; \
	echo "insecure-plan.json rejected by every policy package ($(POLICY_PACKAGES))"

.PHONY: policy-check
policy-check: ## Check a real plan: terraform show -json tfplan > reports/plan.json first
	$(CONFTEST) test --all-namespaces --policy policy reports/plan.json

# ---------------- Everything ----------------
.PHONY: all
all: lint test validate tflint tftest policy-test workflow-lint scan ## Run every local check
