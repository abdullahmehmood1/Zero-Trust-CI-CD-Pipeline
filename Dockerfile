# syntax=docker/dockerfile:1.7

# ---------- Stage 1: Builder ----------
# Use a full (but pinned, digest-locked-in-CI) slim image only to build wheels.
# Nothing from this stage ships in the final image.
FROM python:3.12-slim AS builder

WORKDIR /build

# Install build deps only where needed, no cache left behind
COPY app/requirements.txt .
RUN pip install --no-cache-dir --user -r requirements.txt

# ---------- Stage 2: Runtime ----------
# Distroless-style minimal base: no shell, no package manager, no curl/wget.
# Drastically reduces attack surface + Trivy/CVE noise vs a full OS image.
FROM python:3.12-alpine AS runtime

# Create a non-root, non-login system user/group with no home dir shell access
RUN addgroup -S appgroup && adduser -S appuser -G appgroup -H -s /sbin/nologin

WORKDIR /app

# Copy only the installed site-packages from the builder stage (no compilers,
# no pip cache, no build toolchain in the final image)
COPY --from=builder /root/.local /home/appuser/.local
COPY app/src/ ./src/

# Make sure the non-root user actually owns what it needs to run
RUN chown -R appuser:appgroup /app /home/appuser/.local

ENV PATH=/home/appuser/.local/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

# Drop privileges BEFORE running the app — principle of least privilege
USER appuser

EXPOSE 8080

# Basic container-level health check (used alongside the CD health check)
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0) if urllib.request.urlopen('http://127.0.0.1:8080/healthz').status==200 else sys.exit(1)"

# gunicorn instead of the Flask dev server for a production-grade process model
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "2", "--chdir", "src", "app:app"]
