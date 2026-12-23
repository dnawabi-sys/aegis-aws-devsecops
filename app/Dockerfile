# AWS Lambda Python 3.13 base image, pinned by digest so builds are reproducible and a
# re-pushed tag can't change what we ship. Dependabot proposes digest updates.
FROM public.ecr.aws/lambda/python:3.13@sha256:52dd585ea7dcaf2f13d7fc3c8413472c9afac1747dd56177e37bdaa94852c23a

#checkov:skip=CKV_DOCKER_2: Lambda has no container health checks; the platform manages the lifecycle
#checkov:skip=CKV_DOCKER_3: Lambda always runs the function as its own unprivileged sandbox user

# Apply OS security fixes that AWS hasn't rolled into the base image yet. The Trivy gate fails
# on fixable HIGH/CRITICAL findings, and these come from the base image, not from our code.
RUN dnf -y upgrade --refresh --releasever=latest \
    && dnf clean all \
    && rm -rf /var/cache/dnf

# Every package must match a pinned hash, so a tampered or substituted package fails the build.
# pip is removed afterwards: the function never needs it at runtime, and it bundles its own
# copies of urllib3, msgpack and pkg_resources that scanners (rightly) flag when outdated.
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir --root-user-action=ignore --require-hashes \
        --target "${LAMBDA_TASK_ROOT}" -r /tmp/requirements.txt \
    && rm /tmp/requirements.txt \
    && pip uninstall -y --root-user-action=ignore pip \
    && rm -rf /var/lang/lib/python3.13/ensurepip/_bundled

# Only the application package; tests and dev tooling never enter the image.
COPY src/aegis_api "${LAMBDA_TASK_ROOT}/aegis_api"

CMD ["aegis_api.main.handler"]
