# Zero-Trust CI/CD Pipeline with Security Scanning

A portfolio-grade, end-to-end DevSecOps pipeline: **GitHub Actions → SAST → SCA/container scan → GHCR → OIDC-based CD → AWS EC2**, with automated rollback and no long-lived credentials anywhere in the chain.

## Architecture

```
Pull Request
    │
    ▼
[Lint + Unit Test] ──► [CodeQL SAST] ──► [SonarCloud SAST]
    │                                          │
    └──────────────────┬───────────────────────┘
                        ▼
              [Build Docker Image]
                        │
                        ▼
              [Trivy Scan: fail on CRITICAL/HIGH]
                        │
                        ▼
        [Push to GHCR using ephemeral GITHUB_TOKEN]
                        │
                        ▼ (on merge to main only)
     [GitHub OIDC → assume AWS IAM role (no static keys)]
                        │
                        ▼
        [AWS SSM Send-Command → EC2 instance]
                        │
                        ▼
     [Pull image from GHCR using Secrets-Manager-scoped PAT]
                        │
                        ▼
              [Deploy container, run as non-root,
               read-only FS, all capabilities dropped]
                        │
                        ▼
              [Health check] ──fail──► [Automated rollback]
```

## Repo layout

```
.
├── app/
│   ├── src/app.py              # Flask app (index, /healthz, /info)
│   ├── tests/test_app.py       # pytest unit tests
│   ├── requirements.txt
│   ├── requirements-dev.txt
│   └── .flake8
├── Dockerfile                   # multi-stage, non-root, alpine runtime
├── .dockerignore
├── .github/workflows/devsecops.yml
├── sonar-project.properties
├── deploy/
│   ├── deploy.sh                # runs ON the EC2 host via SSM
│   ├── rollback.sh               # runs ON the EC2 host via SSM
│   ├── setup-aws-oidc.sh         # one-time: GitHub OIDC trust + IAM role
│   └── setup-ec2-instance-role.sh# one-time: EC2 instance role for Secrets Manager
└── k8s/deployment.yaml           # optional Minikube/EKS alternative target
```

---

## Phase 1: Local app + Docker

**Run locally:**
```bash
cd app
python -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
flake8 src tests --config=.flake8
black --check src tests
pytest tests --cov=src
python src/app.py   # http://localhost:8080/healthz
```

**Build and run the container:**
```bash
docker build -t zero-trust-app:local .
docker run --rm -p 8080:8080 --read-only --tmpfs /tmp --cap-drop ALL zero-trust-app:local
curl http://localhost:8080/healthz
```

**Zero-Trust / best-practice controls in the Dockerfile:**
- Multi-stage build — build tools and pip cache never reach the final image, shrinking both attack surface and Trivy findings.
- `python:3.12-alpine` runtime — no shell utilities, package manager, or curl/wget beyond what's needed.
- Dedicated non-root, non-login user (`appuser`, `-H -s /sbin/nologin`) — a container escape doesn't hand the attacker root.
- `--cap-drop ALL` and `--read-only` at run time — the container can't write outside `/tmp`, can't bind low ports, can't call most privileged syscalls.
- `HEALTHCHECK` baked into the image itself, independent of the CD pipeline's own health check.

---

## Phase 2: Code Quality & SAST

Workflow file: `.github/workflows/devsecops.yml`, jobs `lint-and-test`, `sast-codeql`, `sast-sonarcloud`.

**Setup steps:**
1. **CodeQL** needs zero external setup — it's a native GitHub Action. The workflow already requests `security-events: write` only for that one job (least privilege — every other job stays `contents: read` only).
2. **SonarCloud** (free for public repos):
   - Sign up at sonarcloud.io, import the GitHub repo.
   - Create an organization + project; copy the generated token.
   - In GitHub: **Settings → Secrets and variables → Actions → New repository secret** → name it `SONAR_TOKEN`.
   - Edit `sonar-project.properties` and replace `YOUR_GITHUB_USERNAME` / `YOUR_SONARCLOUD_ORG`.

**Why this is zero-trust:**
- Top-level `permissions: contents: read` means every job starts with the least possible access; jobs elevate only the specific permission they need (`security-events: write` for CodeQL, `packages: write` only in the build job, `id-token: write` only in the deploy job).
- Secrets (`SONAR_TOKEN`) are encrypted at rest, injected only as environment variables at runtime, never printed to logs, and scoped to one repo — not stored in code, not in a `.env` file, not shared across projects.
- Two independent SAST engines (CodeQL + SonarCloud) catch different vulnerability classes and coding-standard violations before a single line reaches a container image.

---

## Phase 3: Secure Container Build & SCA

Job: `build-scan-push`.

**How it works:**
1. Buildx builds the image locally (`load: true`) but does **not** push yet.
2. **Trivy** scans that local image for OS and library vulnerabilities. `severity: CRITICAL,HIGH` + `exit-code: 1` means the job — and therefore the whole pipeline — fails hard if anything severe is found. `ignore-unfixed: true` avoids failing builds over CVEs with no available patch yet (a common, defensible tuning choice).
3. Trivy results are also uploaded as SARIF to GitHub's **Security** tab, so findings are tracked over time, not just printed to a log.
4. Only *after* a clean scan does the workflow log in to GHCR — using `docker/login-action` with `password: ${{ secrets.GITHUB_TOKEN }}`. This token is minted automatically per workflow run, scoped only to this repository's packages, and expires when the job finishes. No PAT, no long-lived password, nothing to rotate or leak.

**Why this is zero-trust:**
- Nothing unscanned is ever pushed — the registry only ever holds verified artifacts.
- The registry credential is ephemeral and repo-scoped by design, unlike a personal access token which is broad and long-lived by default.

---

## Phase 4: Zero-Trust Continuous Deployment

Job: `deploy`. Supporting scripts: `deploy/setup-aws-oidc.sh`, `deploy/setup-ec2-instance-role.sh`, `deploy/deploy.sh`, `deploy/rollback.sh`.

**One-time setup (run once, manually, from your own machine with admin AWS creds):**
```bash
# 1. Trust relationship: only YOUR repo's main branch can assume this role
bash deploy/setup-aws-oidc.sh

# 2. Give the EC2 instance itself just enough permission to read one secret
bash deploy/setup-ec2-instance-role.sh

# 3. Launch a t2.micro (free tier), attach the instance profile, install Docker + SSM agent
#    (Amazon Linux 2023 AMIs ship with the SSM agent pre-installed)

# 4. Copy deploy/deploy.sh and deploy/rollback.sh onto the instance at /opt/deploy/
```

**Add GitHub repo secrets:**
| Secret | Value |
|---|---|
| `AWS_ACCOUNT_ID` | your 12-digit AWS account ID |
| `EC2_INSTANCE_ID` | e.g. `i-0abcd1234efgh5678` |

**Why OIDC + SSM instead of IAM keys or SSH:**
- **No static AWS credentials in GitHub at all.** `permissions: id-token: write` lets the job request a short-lived, cryptographically-signed OIDC token from GitHub, which AWS STS exchanges for temporary credentials — scoped to exactly one IAM role, for exactly one job run.
- The IAM trust policy is further locked to `repo:<org>/<repo>:ref:refs/heads/main` — a workflow run from a fork or a feature branch **cannot** assume this role, even with a valid token.
- **No SSH keys, no open port 22, no bastion host.** SSM Send-Command reaches the instance over an outbound-only agent connection; there's no inbound network path to compromise.
- The EC2 instance's own IAM role is separately scoped to read exactly one Secrets Manager entry — the GHCR pull token — and nothing else (no S3, no EC2 API, no other secrets).
- The GHCR credential used on the box is a **fine-grained PAT scoped to `read:packages` only**, so even if that specific secret leaked, it can't push images or touch any other repo.
- The deployed container itself is further hardened at runtime: `--read-only`, `--tmpfs /tmp`, `--cap-drop ALL`, `--security-opt no-new-privileges` — defense in depth even after deployment.

**Automated rollback:**
`deploy.sh` records the previously running tag before switching over. The workflow's `health` step polls `/healthz` through SSM; if it doesn't return success, the workflow automatically invokes `rollback.sh`, which redeploys the last known-good image — no manual intervention needed.

---

## Phase 5: Verification & Resume Impact

### How to verify the whole thing end-to-end
1. **Open a PR** against `main` with a trivial change (e.g. edit a comment in `app.py`). Confirm `lint-and-test`, `sast-codeql`, and `sast-sonarcloud` all run and pass in the PR checks.
2. **Intentionally break something**: add a deliberately unused import or a bad indentation to see `flake8`/`black` fail the PR — proves the gate is real, not decorative.
3. **Intentionally add a vulnerable dependency** (e.g. pin an old `flask` version with a known CVE) and confirm the Trivy step fails the build and blocks the push to GHCR.
4. **Merge to `main`** and watch the `build-scan-push` job push a new tag to GHCR — check the **Packages** tab of your repo to confirm the image and its digest.
5. **Watch the `deploy` job** assume the IAM role (visible in the AWS CloudTrail event history as `AssumeRoleWithWebIdentity`), send the SSM command, and confirm in the job log that the health check passed.
6. **SSH-free verification on AWS**: from the AWS Console, use *Systems Manager → Session Manager* (still no open SSH port) to `curl localhost:8080/healthz` and `docker ps` directly on the instance.
7. **Prove the rollback works**: temporarily point `deploy.sh` at a tag that doesn't exist, push to `main`, and confirm the pipeline detects the failed health check and automatically restores the previous container.

### Resume bullet points

- **Architected a zero-trust CI/CD pipeline** (GitHub Actions, GHCR, AWS OIDC/SSM) that eliminated 100% of static/long-lived credentials from the deployment path, replacing SSH keys and IAM access keys with short-lived, repo-scoped OIDC tokens.
- **Implemented a multi-layer security gate** (CodeQL + SonarCloud SAST, Trivy container SCA) that automatically blocks merges and image pushes on any CRITICAL/HIGH vulnerability, reducing manual security review time on every PR.
- **Designed and shipped an automated deploy-and-rollback system** using AWS SSM Send-Command and health-check-triggered rollback, cutting mean-time-to-recovery for a failed release from a manual process to under 60 seconds with zero human intervention.

---

## Notes / things to customize before you push this to your own GitHub

- Replace every `YOUR_GITHUB_USERNAME` / `YOUR_SONARCLOUD_ORG` placeholder (in `sonar-project.properties`, `deploy/*.sh`, `k8s/deployment.yaml`).
- Replace `123456789012` in `setup-aws-oidc.sh` with your real AWS account ID.
- Add `AWS_ACCOUNT_ID` and `EC2_INSTANCE_ID` as GitHub Actions repo secrets.
- The GHCR PAT used by `deploy.sh` must be a **fine-grained token scoped only to `read:packages`** on this one repo — generate it under GitHub Settings → Developer settings → Fine-grained tokens, and store it in AWS Secrets Manager (never in GitHub) as shown in `setup-ec2-instance-role.sh`.
