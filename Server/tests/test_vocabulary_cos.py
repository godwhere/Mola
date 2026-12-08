import hashlib
import json
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

from fastapi.testclient import TestClient

from mola_server.api import create_app
from mola_server.config import Settings
from mola_server.errors import APIError
from mola_server.identity import require_session
from mola_server import vocabulary_scf
from mola_server.vocabulary_cos_signing import release_objects


def test_vocabulary_pilot_only_signs_approved_objects_for_the_pilot_account(monkeypatch, tmp_path):
    index = Path(__file__).resolve().parents[2] / "Mola/Resources/VocabularyRemotePilot.json"
    account = uuid4()
    for key, value in {
        "INDEX": str(index),
        "BUCKET": "mola-fixture-123456789",
        "REGION": "ap-shanghai",
        "SECRET_ID": "inert-fixture-id",
        "SECRET_KEY": "inert-fixture-key",
        "TOKEN": "inert-fixture-token-with-+/=",
        "ACCOUNT_ID": str(account),
    }.items():
        monkeypatch.setenv(f"MOLA_VOCAB_COS_{key}", value)

    app = create_app(Settings(database_url="unused", media_root=tmp_path))
    version = "kokoro-v1-personal-content-v2-pilot1"
    object_name = "packs/ielts-foundation-01.zip"
    endpoint = "/v1/vocabulary/media-links"
    allowed = {"version": version, "objects": [object_name]}

    def unauthenticated():
        raise APIError(401, "SESSION_INVALID")

    with TestClient(app) as client:
        app.dependency_overrides[require_session] = unauthenticated
        assert client.post(endpoint, json=allowed).status_code == 401
        app.dependency_overrides[require_session] = lambda: SimpleNamespace(account_id=uuid4())
        assert client.post(endpoint, json=allowed).status_code == 403
        app.dependency_overrides[require_session] = lambda: SimpleNamespace(account_id=account)
        assert client.post(endpoint, json={**allowed, "objects": ["packs/missing.zip"]}).status_code == 404
        assert client.post(endpoint, json={**allowed, "version": "old-version"}).status_code == 404
        response = client.post(endpoint, json=allowed)
        assert response.status_code == 200
        assert response.headers["cache-control"] == "no-store"
        result = response.json()
        assert result["version"] == version
        url = urlsplit(result["links"][object_name])
        assert (url.scheme, url.hostname, url.path) == (
            "https", "mola-fixture-123456789.cos.ap-shanghai.myqcloud.com", f"/vocab/{version}/{object_name}",
        )
        query = parse_qs(url.query)
        assert query["x-cos-security-token"] == ["inert-fixture-token-with-+/="]
        assert query["q-header-list"] == ["host"]
        assert len(query["q-signature"][0]) == 40


def test_scf_signs_only_indexed_full_objects_for_provisioned_devices(monkeypatch):
    index = Path(__file__).resolve().parents[2] / "Mola/Resources/VocabularyRemoteIndex.json"
    release = release_objects(index)
    version, allowed = release
    monkeypatch.setattr(vocabulary_scf, "published_release", lambda: release)
    access = "a" * 43
    for name, value in {
        "MOLA_VOCAB_ACCESS_DIGEST": hashlib.sha256(access.encode()).hexdigest(),
        "MOLA_VOCAB_COS_BUCKET": "mola-fixture-123456789",
        "MOLA_VOCAB_COS_REGION": "ap-shanghai",
        "TENCENTCLOUD_SECRETID": "inert-role-key-id",
        "TENCENTCLOUD_SECRETKEY": "inert-role-key-secret",
        "TENCENTCLOUD_SESSIONTOKEN": "inert-role-session-token",
    }.items():
        monkeypatch.setenv(name, value)
    pack = next(name for name in sorted(allowed) if name.startswith("packs/"))
    valid = {"version": version, "objects": [pack]}
    request = {"path": vocabulary_scf.ROUTE, "httpMethod": "POST", "body": json.dumps(valid)}

    def status(**fields):
        return vocabulary_scf.main_handler({**request, **fields}, None)["statusCode"]

    assert status() == 401
    assert status(headers={"authorization": "Bearer " + "b" * 43}) == 401
    request["headers"] = {"Authorization": "Bearer " + access}
    assert status(path="/v1/auth/local") == 404
    assert status(httpMethod="GET") == 405
    assert status(body=json.dumps({**valid, "version": "kokoro-v1-personal-content-v2-pilot1"})) == 404
    assert status(body=json.dumps({**valid, "objects": ["packs/unknown.zip"]})) == 404
    assert status(body=json.dumps({**valid, "objects": [pack] * 65})) == 400
    assert status(body=json.dumps({"version": version, "objects": [None]})) == 400
    result = vocabulary_scf.main_handler(request, None)
    assert result["statusCode"] == 200 and result["headers"]["Cache-Control"] == "no-store"
    assert set(json.loads(result["body"])["links"]) == {pack}
    url = urlsplit(json.loads(result["body"])["links"][pack])
    assert (url.scheme, url.hostname, url.path) == (
        "https", "mola-fixture-123456789.cos.ap-shanghai.myqcloud.com", f"/vocab/{version}/{pack}",
    )
    assert parse_qs(url.query)["x-cos-security-token"] == ["inert-role-session-token"]
    monkeypatch.delenv("TENCENTCLOUD_SESSIONTOKEN")
    assert status() == 503
