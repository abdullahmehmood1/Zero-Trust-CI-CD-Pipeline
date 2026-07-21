"""
Zero-Trust CI/CD Demo Application
A minimal Flask service used to demonstrate a secure, scanned,
zero-trust CI/CD pipeline (lint -> SAST -> SCA -> container scan -> OIDC deploy).
"""

from flask import Flask, jsonify
import os
import platform

app = Flask(__name__)

APP_VERSION = os.environ.get("APP_VERSION", "0.1.0")


@app.route("/", methods=["GET"])
def index():
    """Basic root endpoint."""
    return jsonify(
        {
            "message": "Zero-Trust CI/CD Pipeline Demo",
            "version": APP_VERSION,
        }
    )


@app.route("/healthz", methods=["GET"])
def healthz():
    """
    Health check endpoint used by the deployment/rollback step.
    Kept intentionally simple/fast: no DB calls, no external I/O.
    """
    return jsonify({"status": "ok"}), 200


@app.route("/info", methods=["GET"])
def info():
    """Non-sensitive runtime info, useful for verifying a deploy."""
    return jsonify(
        {
            "python_version": platform.python_version(),
            "hostname": platform.node(),
            "version": APP_VERSION,
        }
    )


def add(a: int, b: int) -> int:
    """Small pure function so we have something meaningful to unit test."""
    return a + b


if __name__ == "__main__":
    # Bind to 0.0.0.0 inside the container; the container itself
    # is what gets network-isolated (see Dockerfile + deployment notes).
    app.run(host="0.0.0.0", port=8080)
