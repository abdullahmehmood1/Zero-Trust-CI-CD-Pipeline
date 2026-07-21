import sys
import os

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))

from app import app, add  # noqa: E402


def test_add():
    assert add(2, 3) == 5
    assert add(-1, 1) == 0


def test_index_route():
    client = app.test_client()
    response = client.get("/")
    assert response.status_code == 200
    data = response.get_json()
    assert data["message"] == "Zero-Trust CI/CD Pipeline Demo"


def test_healthz_route():
    client = app.test_client()
    response = client.get("/healthz")
    assert response.status_code == 200
    assert response.get_json()["status"] == "ok"


def test_info_route():
    client = app.test_client()
    response = client.get("/info")
    assert response.status_code == 200
    assert "python_version" in response.get_json()
