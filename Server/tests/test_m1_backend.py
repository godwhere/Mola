from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from datetime import timedelta
from hashlib import sha256
from io import BytesIO
import os
from threading import Event
from urllib.parse import parse_qs
from uuid import UUID, uuid4
import wave

from cryptography.fernet import Fernet
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from fastapi.testclient import TestClient
import httpx
import jwt
import psycopg
from psycopg import sql
from psycopg.conninfo import make_conninfo
import pytest

from mola_server.api import create_app
from mola_server.config import Settings
from mola_server.database import connect
from mola_server.identity import (
    APPLE_ISSUER, AppleAdapter, canonical_bytes, cleanup_identity, lock_active_account, now, run_account_deletions,
)
from mola_server.media import run_media_cleanup
from mola_server.migrate import migrate
from mola_server.sync import Operation, apply_operation, lock_sync_head

LOCAL_KEY = "local-fixture-auth-key-for-integration-tests"


@pytest.fixture
def backend(tmp_path, monkeypatch):
    source = os.getenv("MOLA_TEST_DATABASE_URL")
    if not source:
        pytest.skip("MOLA_TEST_DATABASE_URL must identify an isolated PostgreSQL instance")
    schema_name = f"m1_{uuid4().hex}"
    schema = sql.Identifier(schema_name)
    with psycopg.connect(source, autocommit=True) as admin:
        admin.execute(sql.SQL("CREATE SCHEMA {}").format(schema))
        try:
            settings = Settings(
                database_url=make_conninfo(source, options=f"-csearch_path={schema_name}"),
                media_root=tmp_path / "objects",
                identity_enabled=True, sync_enabled=True, media_enabled=True,
            )
            monkeypatch.setenv("MOLA_SIGNING_KEY", "persistent-signing-fixture-1234567890abcdef")
            monkeypatch.setenv("MOLA_LOCAL_TEST_KEY", LOCAL_KEY)
            migrate(settings)
            app = create_app(settings)
            with TestClient(app, client=("127.0.0.1", 5000)) as client:
                yield client, settings, app
        finally:
            admin.execute(sql.SQL("DROP SCHEMA {} CASCADE").format(schema))


def login(client, subject="student"):
    response = client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": LOCAL_KEY})
    assert response.status_code == 200, response.json()
    return response.json()


def auth(session):
    return {"Authorization": "Bearer " + session["accessToken"]}


def push(client, session, *operations):
    response = client.post(
        "/v1/sync/push",
        json={"protocolVersion": 1, "expectedAccountID": session["accountID"],
              "clientInstanceID": str(uuid4()), "operations": operations},
        headers=auth(session),
    )
    assert response.status_code == 200, response.json()
    return response.json()["results"]


def command(entity_type, **overrides):
    entity_id = str(uuid4())
    defaults = {"opID": str(uuid4()), "entityType": entity_type, "entityID": entity_id,
                "command": "append", "schemaVersion": 1,
                "payload": {"recordKind": entity_type, "value": {"id": entity_id, "title": "dry run"}}}
    return {**defaults, **overrides}


def pcm_audio():
    audio = BytesIO()
    with wave.open(audio, "wb") as output:
        output.setparams((1, 2, 16_000, 0, "NONE", "PCM"))
        output.writeframes(b"\x00\x01" * 2_000)
    return audio.getvalue()


def test_local_identity_is_loopback_only_and_refresh_replay_revokes_one_family(backend):
    client, settings, _ = backend
    with TestClient(create_app(replace(settings, environment="production")), client=("127.0.0.1", 5000)) as production:
        hidden = production.post("/v1/auth/local", json={"subject": "student"}, headers={"X-Mola-Test-Key": LOCAL_KEY})
        assert hidden.status_code == 404
    with TestClient(create_app(settings), client=("192.0.2.123", 5000)) as outside:
        forbidden = outside.post("/v1/auth/local", json={"subject": "student"}, headers={"X-Mola-Test-Key": LOCAL_KEY})
        assert forbidden.status_code == 404
    assert client.post("/v1/auth/local", json={"subject": "student"}, headers={"X-Mola-Test-Key": "wrong"}).status_code == 401
    one, two, other = login(client), login(client), login(client, "other")
    assert one["accountID"] == two["accountID"] != other["accountID"]
    assert one["sessionID"] != two["sessionID"]
    old = {"refreshToken": one["refreshToken"], "expectedAccountID": one["accountID"]}
    rotated_response = client.post("/v1/auth/refresh", json=old)
    assert rotated_response.status_code == 200
    rotated = rotated_response.json()
    assert client.get("/v1/me", headers=auth(one)).status_code == 401
    replay = client.post("/v1/auth/refresh", json=old)
    assert replay.status_code == 401 and replay.json()["code"] == "REFRESH_REPLAY"
    assert client.get("/v1/me", headers=auth(rotated)).status_code == 401
    assert client.get("/v1/me", headers=auth(two)).status_code == 200


def test_logout_with_a_stored_refresh_revokes_its_family_without_issuing_credentials(backend):
    client, settings, _ = backend
    first, peer, separate = login(client), login(client), login(client, "logout-separate")
    proof = {"expectedAccountID": first["accountID"], "refreshToken": first["refreshToken"]}
    rotated = client.post("/v1/auth/refresh", json=proof)
    assert rotated.status_code == 200
    live = rotated.json()
    session_id = UUID(first["sessionID"])
    with connect(settings) as db:
        db.execute("UPDATE session_tokens SET expires_at=now()-interval '1 second' WHERE session_id=%s AND kind='access'",
                   (session_id,))
    assert client.get("/v1/me", headers=auth(live)).status_code == 401
    wrong_owner = {**proof, "expectedAccountID": separate["accountID"]}
    assert client.post("/v1/auth/logout", json=wrong_owner).status_code == 403
    with connect(settings) as db:
        assert db.execute("SELECT revoked_at FROM sessions WHERE id=%s", (session_id,)).fetchone()["revoked_at"] is None
    current = {**proof, "refreshToken": live["refreshToken"]}
    for stored in (proof, current):
        assert client.post("/v1/auth/logout", json=stored).status_code == 204
    assert client.post("/v1/auth/refresh", json=current).status_code == 401
    with connect(settings) as db:
        status = db.execute("SELECT revoked_at, generation FROM sessions WHERE id=%s", (session_id,)).fetchone()
        assert status["revoked_at"] is not None and status["generation"] == 2
        assert db.execute("SELECT count(*) AS n FROM session_tokens WHERE session_id=%s", (session_id,)).fetchone()["n"] == 4
    assert client.get("/v1/me", headers=auth(peer)).status_code == 200
    assert client.post("/v1/auth/logout", headers=auth(peer)).status_code == 204
    assert client.get("/v1/me", headers=auth(separate)).status_code == 200


def test_pausing_registration_and_uploads_preserves_existing_access_and_export(backend, monkeypatch):
    client, _, _ = backend
    owner = login(client, "existing-student")
    record = command("resource")
    assert push(client, owner, record)[0]["status"] == "applied"
    monkeypatch.setenv("MOLA_REGISTRATION_ENABLED", "false")
    monkeypatch.setenv("MOLA_SYNC_WRITES_ENABLED", "false")
    monkeypatch.setenv("MOLA_APPLE_CLIENT_ID", "com.yasimola.app")
    monkeypatch.delenv("MOLA_APPLE_PRIVATE_KEY_FILE", raising=False)

    capabilities = client.get("/v1/capabilities").json()
    assert capabilities["identity"] and capabilities["sync"] and capabilities["media"]
    assert not capabilities["registration"] and not capabilities["syncWrites"] and not capabilities["appleSignIn"]
    assert login(client, "existing-student")["accountID"] == owner["accountID"]
    registration = client.post("/v1/auth/local", json={"subject": "new-student"}, headers={"X-Mola-Test-Key": LOCAL_KEY})
    assert registration.status_code == 503 and registration.json()["code"] == "REGISTRATION_PAUSED"

    blocked = client.post("/v1/sync/push", headers=auth(owner), json={
        "protocolVersion": 1, "expectedAccountID": owner["accountID"], "clientInstanceID": str(uuid4()),
        "operations": [command("resource")],
    })
    assert blocked.status_code == 403 and blocked.json()["code"] == "SYNC_UPLOAD_DISABLED"
    result = client.get("/v1/sync/pull", headers=auth(owner)).json()
    assert [change["entityID"] for change in result["changes"]] == [record["entityID"]]
    export = client.post("/v1/me/export", headers=auth(owner)).json()
    assert client.get(f"/v1/sync/snapshots/{export['snapshotID']}", headers=auth(owner)).json()["records"] == result["changes"]


def test_explicit_cloud_deletion_works_while_sync_is_off_and_redacts_only_matching_history(backend):
    client, settings, _ = backend
    owner, peer, outsider = login(client), login(client), login(client, "separate-owner")
    first = command("resource")
    retained = command("resource")
    assert [item["status"] for item in push(client, owner, first, retained)] == ["applied", "applied"]
    assert push(client, outsider, first)[0]["status"] == "applied"
    snapshot_id = client.post("/v1/sync/snapshots", headers=auth(owner)).json()["snapshotID"]
    before = client.get("/v1/sync/pull", headers=auth(peer), params={"limit": 1}).json()
    history_path = f"/v1/sync/snapshots/{snapshot_id}"
    path = "/v1/me/cloud-records"
    delete = f"{path}/resource/{first['entityID']}"
    body = {"confirm": True, "expectedAccountID": owner["accountID"]}
    with TestClient(create_app(replace(settings, sync_enabled=False))) as paused:
        flags = paused.get("/v1/capabilities").json()
        assert flags["cloudRecordRemoval"] and not flags["sync"] and not flags["syncWrites"]
        first_page = paused.get(path, params={"limit": 1}, headers=auth(owner)).json()
        assert [row["entityID"] for row in first_page["records"]] == [retained["entityID"]]
        cursor = {"cursor": first_page["nextCursor"], "limit": 1}
        assert paused.get(path, params=cursor, headers=auth(outsider)).status_code == 422
        second_page = paused.get(path, params=cursor, headers=auth(peer)).json()
        assert [row["entityID"] for row in second_page["records"]] == [first["entityID"]]
        assert second_page["nextCursor"] is None
        assert paused.request("DELETE", delete, json=body, headers=auth(outsider)).status_code == 403
        assert paused.request("DELETE", delete, json={**body, "confirm": False}, headers=auth(owner)).status_code == 422
        missing = f"{path}/resource/{uuid4()}"
        assert paused.request("DELETE", missing, json=body, headers=auth(owner)).status_code == 404
        for session in (owner, peer):
            assert paused.request("DELETE", delete, json=body, headers=auth(session)).status_code == 204
        assert [row["entityID"] for row in paused.get(path, headers=auth(owner)).json()["records"]] == [retained["entityID"]]
        assert [row["entityID"] for row in paused.get(path, headers=auth(outsider)).json()["records"]] == [first["entityID"]]

    rows = client.get(history_path, headers=auth(peer)).json()["records"]
    assert [(row["seq"], row["kind"]) for row in rows] == [(1, "delete"), (2, "upsert")]
    assert set(rows[0]["payload"]) == {"deletedAt"}
    replay = client.get("/v1/sync/pull", headers=auth(peer)).json()
    assert [(row["seq"], row["kind"]) for row in replay["changes"]] == [(1, "delete"), (2, "upsert"), (3, "delete")]
    assert replay["changes"][0]["payload"] == rows[0]["payload"] == replay["changes"][2]["payload"]
    paging = client.get("/v1/sync/pull", params={"cursor": before["nextCursor"]}, headers=auth(peer)).json()
    assert paging["highWatermark"] == before["highWatermark"] == 2 and paging["changes"] == [rows[1]]
    after = client.get("/v1/sync/pull", params={"cursor": paging["nextCursor"]}, headers=auth(peer)).json()
    assert after["changes"] == [replay["changes"][2]]
    assert push(client, peer, {**first, "opID": str(uuid4())})[0]["code"] == "ENTITY_DELETED"


def test_apple_verifies_fixed_keys_nonce_state_and_one_time_exchange(backend):
    client, settings, app = backend
    apple_key = rsa.generate_private_key(public_exponent=65_537, key_size=2_048)
    secret_key = ec.generate_private_key(ec.SECP256R1())
    jwk = jwt.algorithms.RSAAlgorithm.to_jwk(apple_key.public_key(), as_dict=True)
    jwk.update({"kid": "fixture-apple", "use": "sig", "alg": "RS256"})
    issued_codes = {}
    calls = []

    def identity_token(nonce, *, audience="com.example.mola", subject="apple-user"):
        return jwt.encode(
            {"iss": APPLE_ISSUER, "aud": audience, "iat": now(), "exp": now() + timedelta(minutes=5),
             "nonce": nonce, "sub": subject},
            apple_key, algorithm="RS256", headers={"kid": "fixture-apple"},
        )

    def upstream(request):
        assert request.url.host == "appleid.apple.com"
        if request.url.path == "/auth/keys":
            return httpx.Response(200, json={"keys": [jwk]})
        assert request.url.path == "/auth/token"
        form = parse_qs(request.content.decode())
        assert set(form) == {"client_id", "client_secret", "grant_type", "code"}
        token = jwt.decode(form["client_secret"][0], secret_key.public_key(), algorithms=["ES256"], audience=APPLE_ISSUER)
        assert token["sub"] == "com.example.mola"
        code = form["code"][0]
        calls.append(code)
        return httpx.Response(200, json={"id_token": issued_codes[code], "refresh_token": "apple-refresh-fixture"})

    signing_key = secret_key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption(),
    )
    app.state.apple_adapter = AppleAdapter(
        "com.example.mola", "TESTTEAM", "TESTKEY", signing_key, Fernet(Fernet.generate_key()),
        client=httpx.Client(transport=httpx.MockTransport(upstream)),
    )

    def fresh():
        return client.post("/v1/auth/challenges", json={"purpose": "signIn"}).json()

    def exchange(challenge, *, state=None, nonce=None, audience="com.example.mola", code="one-time-code"):
        signed = identity_token(nonce or challenge["nonce"], audience=audience)
        issued_codes[code] = signed
        return client.post("/v1/auth/apple", json={
            "challengeID": challenge["challengeID"], "state": state or challenge["state"],
            "identityToken": signed, "authorizationCode": code,
        })

    first = fresh()
    assert exchange(first, state="x" * 43).json()["code"] == "APPLE_STATE_MISMATCH"
    assert exchange(first, nonce="z" * 43).json()["code"] == "APPLE_NONCE_MISMATCH"
    assert exchange(first).json()["code"] == "APPLE_CHALLENGE_INVALID"
    assert exchange(fresh(), audience="other-app").json()["code"] == "APPLE_TOKEN_INVALID"
    assert not calls
    successful = exchange(fresh())
    assert successful.status_code == 200
    assert successful.json()["accessToken"] != "apple-refresh-fixture"
    assert exchange(fresh()).json()["code"] == "APPLE_CODE_REPLAY"
    assert calls == ["one-time-code"]
    with connect(settings) as db:
        encrypted = db.execute("SELECT encrypted_grant FROM external_identities WHERE provider='apple'").fetchone()["encrypted_grant"]
        assert b"apple-refresh-fixture" not in encrypted

    first_session = successful.json()
    archive_check = {"ticket": first_session["archiveStatusTicket"], "expectedAccountID": first_session["accountID"]}
    assert client.post("/v1/auth/archive-status", json=archive_check).json() == {"status": "active", "sessionActive": True}
    revoked_at = int(now().timestamp())
    notification = jwt.encode(
        {"iss": APPLE_ISSUER, "aud": "com.example.mola", "iat": revoked_at, "jti": str(uuid4()),
         "events": {"type": "consent-revoked", "sub": "apple-user", "event_time": revoked_at}},
        apple_key, algorithm="RS256", headers={"kid": "fixture-apple"},
    )
    assert client.post("/v1/auth/apple/notifications", json={"payload": notification}).status_code == 204
    assert client.get("/v1/me", headers=auth(first_session)).status_code == 401
    assert client.post("/v1/auth/archive-status", json=archive_check).json() == {"status": "active", "sessionActive": False}

    reopened = exchange(fresh(), code="another-apple-code").json()
    assert reopened["accountID"] == first_session["accountID"]
    new_check = {**archive_check, "ticket": reopened["archiveStatusTicket"]}
    assert client.post("/v1/auth/apple/notifications", json={"payload": notification}).status_code == 204
    assert client.post("/v1/auth/archive-status", json=new_check).json() == {"status": "active", "sessionActive": True}
    assert client.post("/v1/auth/archive-status", json=archive_check).json() == {"status": "active", "sessionActive": False}


def test_two_devices_keep_draft_branches_and_replays_and_deletes_are_stable(backend):
    client, _, _ = backend
    a, b, outside = login(client), login(client), login(client, "outside")
    draft = str(uuid4())
    parent = str(uuid4())

    def edit(text, revision, base, ancestor=None):
        payload = {"recordKind": "writing.drafts", "value": {"text": text}, "revisionID": revision, "text": text}
        if ancestor:
            payload["parentRevisionID"] = ancestor
        return command("writingDraft", entityID=draft, command="appendRevision", baseRevision=base, payload=payload)

    initial = edit("initial", parent, 0)
    assert push(client, a, initial)[0]["status"] == "applied"
    one = edit("one device essay", str(uuid4()), 1, parent)
    two = edit("second device essay", str(uuid4()), 1, parent)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = [call.result(timeout=5)[0] for call in (pool.submit(push, client, a, one), pool.submit(push, client, b, two))]
    assert {item["status"] for item in results} == {"applied", "conflict"}
    pull = client.get("/v1/sync/pull", headers=auth(b)).json()
    state = pull["changes"][-1]["payload"]
    assert {state["text"], state["branches"][0]["text"]} == {"one device essay", "second device essay"}
    assert push(client, a, initial)[0]["status"] == "duplicate"
    reused = {**initial, "payload": {**initial["payload"], "text": "different"}}
    assert push(client, a, reused)[0]["code"] == "OP_ID_REUSED"
    assert client.get("/v1/sync/pull", params={"cursor": pull["nextCursor"]}, headers=auth(outside)).status_code == 403
    replacement = edit("combined", str(uuid4()), 3, state["headRevisionID"])
    replacement["command"] = "resolveConflict"
    replacement["payload"]["resolvesRevisionIDs"] = [state["branches"][0]["revisionID"]]
    assert push(client, b, replacement)[0]["status"] == "applied"
    delete = command("writingDraft", entityID=draft, command="delete", payload={})
    assert push(client, a, delete)[0]["status"] == "applied"
    assert push(client, b, edit("stale device edit", str(uuid4()), 3, parent))[0]["code"] == "ENTITY_DELETED"
    snap = client.post("/v1/sync/snapshots", headers=auth(b)).json()
    rows = client.get(f"/v1/sync/snapshots/{snap['snapshotID']}", headers=auth(b)).json()["records"]
    assert len(rows) == 1 and rows[0]["kind"] == "delete"
    assert client.get(f"/v1/sync/snapshots/{snap['snapshotID']}", headers=auth(outside)).status_code == 404


def test_snapshot_and_pull_hold_watermarks_through_reversed_commit_attempts(backend):
    client, settings, _ = backend
    a, account = login(client), None
    account = UUID(a["accountID"])
    first = command("attempt")
    second = command("attempt")
    staged = Event()
    attempted = Event()
    release = Event()

    def writer():
        with connect(settings) as db, db.transaction():
            lock_active_account(db, account)
            head = lock_sync_head(db, account)
            apply_operation(db, head, Operation.model_validate(first))
            staged.set()
            assert release.wait(5)

    def later_writer():
        assert staged.wait(5)
        with connect(settings) as db, db.transaction():
            attempted.set()
            lock_active_account(db, account)
            head = lock_sync_head(db, account)
            apply_operation(db, head, Operation.model_validate(second))

    with ThreadPoolExecutor(max_workers=2) as pool:
        pending = pool.submit(writer)
        later = pool.submit(later_writer)
        assert attempted.wait(5)
        assert not later.done()
        release.set()
        pending.result(timeout=5)
        later.result(timeout=5)
    first_page = client.get("/v1/sync/pull", params={"limit": 1}, headers=auth(a)).json()
    assert first_page["highWatermark"] == 2 and first_page["changes"][0]["entityID"] == first["entityID"]
    assert first_page["hasMore"]
    snap = client.post("/v1/me/export", headers=auth(a)).json()
    third = command("attempt")
    push(client, a, third)
    second_page = client.get("/v1/sync/pull", params={"cursor": first_page["nextCursor"]}, headers=auth(a)).json()
    assert not second_page["hasMore"] and second_page["changes"][0]["entityID"] == second["entityID"]
    third_page = client.get("/v1/sync/pull", params={"cursor": second_page["nextCursor"]}, headers=auth(a)).json()
    assert third_page["changes"][0]["entityID"] == third["entityID"]
    saved = client.get(f"/v1/sync/snapshots/{snap['snapshotID']}", headers=auth(a)).json()
    assert [row["seq"] for row in saved["records"]] == [1, 2]
    with connect(settings) as db:
        db.execute("UPDATE sync_heads SET retention_floor=2 WHERE account_id=%s", (account,))
    expired = client.get("/v1/sync/pull", params={"cursor": first_page["nextCursor"]}, headers=auth(a))
    assert expired.status_code == 410 and expired.json()["code"] == "CURSOR_EXPIRED"


def test_profile_import_resumes_and_rolls_back_bad_immutable_collision(backend):
    client, _, _ = backend
    one, two = login(client), login(client, "second-account")
    first, second = command("attempt"), command("attempt")

    def create(*chunks):
        import_id = str(uuid4())
        manifest = {"migrationID": import_id, "expectedAccountID": one["accountID"],
                    "sourceProfileID": str(uuid4()), "localSequence": 12,
                    "chunkHashes": [sha256(chunk).hexdigest() for chunk in chunks]}
        response = client.post("/v1/profile-imports", json=manifest, headers=auth(one))
        assert response.status_code == 200
        return "/v1/profile-imports/" + import_id

    def upload(path, index, chunk):
        return client.put(f"{path}/chunks/{index}", content=chunk, headers={
            **auth(one), "Content-Type": "application/json", "X-Chunk-SHA256": sha256(chunk).hexdigest(),
        })

    left, right = canonical_bytes([first]), canonical_bytes([second])
    path = create(left, right)
    assert upload(path, 1, right).json()["receivedChunks"] == [1]
    assert client.get(path, headers=auth(two)).status_code == 404
    assert client.post(path + "/commit", headers=auth(one)).json()["code"] == "IMPORT_CHUNKS_INCOMPLETE"
    assert upload(path, 0, left).json()["receivedChunks"] == [0, 1]
    committed = client.post(path + "/commit", headers=auth(one)).json()
    assert committed["status"] == "committed" and committed["receipt"]["itemCount"] == 2
    assert client.post(path + "/commit", headers=auth(one)).json() == committed
    new = command("attempt")
    changed = {**first, "opID": str(uuid4()), "payload": {
        "recordKind": "attempt", "value": {"id": first["entityID"], "title": "altered"},
    }}
    chunk = canonical_bytes([new, changed])
    conflict = create(chunk)
    assert upload(conflict, 0, chunk).status_code == 200
    assert client.post(conflict + "/commit", headers=auth(one)).json()["code"] == "IMPORT_COMMAND_CONFLICT"
    assert len(client.get("/v1/sync/pull", headers=auth(one)).json()["changes"]) == 2


def test_import_receipt_keeps_the_draft_base_when_another_device_updates_it(backend):
    client, _, _ = backend
    first_device, peer = login(client), login(client)
    draft_id, imported_revision = str(uuid4()), str(uuid4())

    def revision(text, rev, base, parent=None):
        payload = {"recordKind": "writing.drafts", "value": {"text": text}, "revisionID": rev, "text": text}
        if parent:
            payload["parentRevisionID"] = parent
        return command("writingDraft", entityID=draft_id, command="appendRevision", baseRevision=base, payload=payload)

    operation = revision("frozen draft", imported_revision, 0)
    chunk = canonical_bytes([operation])
    chunk_hash = sha256(chunk).hexdigest()
    migration_id = str(uuid4())
    assert client.post("/v1/profile-imports", headers=auth(first_device), json={
        "migrationID": migration_id, "expectedAccountID": first_device["accountID"],
        "sourceProfileID": str(uuid4()), "localSequence": 4, "chunkHashes": [chunk_hash],
    }).status_code == 200
    path = "/v1/profile-imports/" + migration_id
    assert client.put(f"{path}/chunks/0", content=chunk, headers={
        **auth(first_device), "Content-Type": "application/json", "X-Chunk-SHA256": chunk_hash,
    }).status_code == 200
    committed_reply = client.post(path + "/commit", headers=auth(first_device))
    assert committed_reply.status_code == 200, committed_reply.json()
    committed = committed_reply.json()
    anchor = committed["receipt"]["recordBases"][0]
    assert anchor == {"opID": operation["opID"], "serverRevision": 1, "draftRevisionID": imported_revision}

    assert push(client, peer, revision("peer edits", str(uuid4()), 1, imported_revision))[0]["status"] == "applied"
    assert client.get(path, headers=auth(first_device)).json() == committed
    recovered = revision("post-cutoff local edits", str(uuid4()), anchor["serverRevision"], anchor["draftRevisionID"])
    assert push(client, first_device, recovered)[0]["code"] == "DRAFT_BRANCH_RETAINED"
    after = client.get("/v1/sync/pull", headers=auth(peer)).json()["changes"][-1]["payload"]
    assert after["text"] == "peer edits"
    assert [branch["text"] for branch in after["branches"]] == ["post-cutoff local edits"]


def test_lesson_reward_waits_for_owned_answers_and_is_never_directly_writable(backend):
    client, _, _ = backend
    one, two = login(client), login(client, "other")
    account = one["accountID"]
    lesson_id = "academic.listening.denial"

    def completed_run():
        run = str(uuid4())
        attempts = {}
        answers = []
        for question in ("denial-parcel-place", "denial-pool-place"):
            reply = str(uuid4())
            attempts[question] = reply
            answers.append(command("attempt", entityID=reply, payload={
                "recordKind": "learningAttempts",
                "value": {"id": reply, "origin": "microLesson", "profileID": account,
                          "runID": run, "question": {"id": question}},
            }))
        progress = command("lessonRun", entityID=run, command="upsert", payload={
            "recordKind": "learningAdditionalLessonRuns",
            "slot": lesson_id,
            "value": {"id": run, "version": 1, "step": 5, "completedAt": now().isoformat(),
                      "lessonID": lesson_id, "attemptIDs": attempts},
        })
        complete = command("completionEvent", entityID=run, payload={
            "recordKind": "learningCompletions",
            "value": {"id": run, "profileID": account, "lessonID": lesson_id, "lessonVersion": 1},
        })
        return complete, progress, answers

    event, run, answers = completed_run()
    assert push(client, one, event)[0]["code"] == "LESSON_RUN_INCOMPLETE"
    assert push(client, one, run, event)[1]["code"] == "LESSON_ATTEMPT_MISSING"
    assert push(client, two, answers[0])[0]["status"] == "applied"
    assert push(client, one, event)[0]["code"] == "LESSON_ATTEMPT_MISSING"
    assert push(client, one, *answers, event)[-1]["status"] == "applied"
    repeat, again, more_answers = completed_run()
    assert push(client, one, again, *more_answers, repeat)[-1]["status"] == "applied"
    assert push(client, one, command("lessonReward"))[0]["code"] == "ENTITY_TYPE_NOT_WRITABLE"
    history = client.get("/v1/sync/pull", headers=auth(one)).json()
    rewards = [row for row in history["changes"] if row["entityType"] == "lessonReward"]
    assert len(rewards) == 1 and rewards[0]["payload"]["value"]["experience"] == 10


def test_media_confirmation_ownership_and_account_deletion(backend, monkeypatch):
    client, settings, _ = backend
    a, b, outsider = login(client), login(client), login(client, "outsider")
    owner = UUID(a["accountID"])
    source = pcm_audio()
    asset, attempt_id = str(uuid4()), str(uuid4())
    fingerprint = sha256(source).hexdigest()
    attempt = command(
        "attempt", entityID=attempt_id,
        payload={"recordKind": "speaking.attempts", "value": {"id": attempt_id, "sha256": fingerprint}},
    )
    assert push(client, a, attempt)[0]["status"] == "applied"
    prep = {"mediaID": asset, "attemptID": attempt_id, "contentType": "audio/wav",
            "byteCount": len(source), "sha256": fingerprint}
    assert client.post("/v1/media/uploads", headers=auth(outsider), json=prep).status_code == 409
    pending = client.post("/v1/media/uploads", headers=auth(a), json=prep).json()
    assert pending["status"] == "uploadPending"
    assert client.get(f"/v1/media/{asset}/download", headers=auth(b)).status_code == 409
    upload_headers = {"Content-Type": "audio/wav"}
    assert client.put(pending["uploadPath"], content=b"X" * len(source), headers=upload_headers).status_code == 422
    assert client.put(pending["uploadPath"], content=source, headers=upload_headers).status_code == 204
    assert client.get(f"/v1/media/{asset}", headers=auth(a)).json()["status"] == "uploadedUnverified"
    confirmed = client.post(f"/v1/media/{asset}/complete", headers=auth(a))
    assert confirmed.status_code == 200 and confirmed.json()["status"] == "ready"
    assert client.post(f"/v1/media/{asset}/complete", headers=auth(b)).json() == confirmed.json()
    assert client.get(f"/v1/media/{asset}/download", headers=auth(outsider)).status_code == 404
    monkeypatch.setenv("MOLA_SYNC_WRITES_ENABLED", "false")
    blocked = client.post("/v1/media/uploads", headers=auth(a), json={**prep, "mediaID": str(uuid4())})
    assert blocked.status_code == 403 and blocked.json()["code"] == "SYNC_UPLOAD_DISABLED"
    ticket = client.get(f"/v1/media/{asset}/download", headers=auth(b)).json()
    assert client.get(ticket["downloadPath"]).content == source
    physical = settings.media_root / "accounts" / str(owner)
    assert physical.is_dir() and list(physical.iterdir())

    key = {**auth(a), "Idempotency-Key": str(uuid4())}
    body = {"confirm": True, "expectedAccountID": str(owner)}
    accepted = client.request("DELETE", "/v1/me", json=body, headers=key)
    assert accepted.status_code == 202, accepted.json()
    receipt = accepted.json()["receipt"]
    assert client.request("DELETE", "/v1/me", json=body, headers=key).json()["receipt"] == receipt
    assert client.get(ticket["downloadPath"]).status_code == 410
    assert client.put(pending["uploadPath"], content=source, headers=upload_headers).status_code == 410
    assert client.post(f"/v1/media/{asset}/complete", headers=auth(b)).status_code == 410
    with connect(settings) as db:
        assert run_account_deletions(db, settings)
        assert db.execute("SELECT status FROM accounts WHERE id=%s", (owner,)).fetchone()["status"] == "deleted"
        assert not db.execute("SELECT 1 FROM sync_snapshots WHERE account_id=%s", (owner,)).fetchone()
        assert not db.execute("SELECT 1 FROM media_assets WHERE account_id=%s", (owner,)).fetchone()
        assert not run_media_cleanup(db, settings)
    assert not physical.exists()
    assert client.get(f"/v1/account-deletions/{receipt}").json()["status"] == "completed"
    assert client.get("/v1/me", headers=auth(outsider)).status_code == 200
    recreate = client.post("/v1/auth/local", json={"subject": "student"}, headers={"X-Mola-Test-Key": LOCAL_KEY})
    assert recreate.status_code == 410


def test_archive_status_survives_session_cleanup_and_recovers_only_the_original_receipt(backend):
    client, settings, _ = backend
    old, peer, outsider = login(client), login(client), login(client, "unrelated")
    owner, deletion_key = old["accountID"], str(uuid4())
    check = {"expectedAccountID": owner, "ticket": old["archiveStatusTicket"]}
    assert client.post("/v1/auth/archive-status", json=check).json() == {"status": "active", "sessionActive": True}
    assert client.get("/v1/me", headers=auth(old)).json()["archiveStatusTicket"] == check["ticket"]
    assert client.get("/v1/me", headers={"Authorization": "Bearer " + check["ticket"]}).status_code == 401
    assert client.post("/v1/auth/archive-status", json={**check, "ticket": check["ticket"] + "a"}).status_code == 404

    accepted = client.request("DELETE", "/v1/me", json={"expectedAccountID": owner, "confirm": True},
                              headers={**auth(peer), "Idempotency-Key": deletion_key})
    assert accepted.status_code == 202
    receipt = accepted.json()["receipt"]
    assert client.post("/v1/auth/archive-status", json=check).json() == {"status": "deleting"}
    assert client.post("/v1/auth/archive-status", json={**check, "ticket": receipt}).status_code == 404

    with connect(settings) as db:
        assert run_account_deletions(db, settings)
        db.execute("UPDATE sessions SET expires_at=now()-interval '1 day' WHERE account_id=%s", (owner,))
        cleanup_identity(db)
        assert not db.execute("SELECT 1 FROM sessions WHERE account_id=%s", (owner,)).fetchone()

    assert client.get("/v1/me", headers=auth(old)).status_code == 401
    assert client.post("/v1/auth/archive-status", json=check).json() == {"status": "deleted"}
    assert client.post("/v1/auth/archive-status", json={**check, "deletionKey": str(uuid4())}).json() == {"status": "deleted"}
    wrong_owner = {**check, "ticket": outsider["archiveStatusTicket"], "deletionKey": deletion_key}
    assert client.post("/v1/auth/archive-status", json=wrong_owner).status_code == 404
    recovered = client.post("/v1/auth/archive-status", json={**check, "deletionKey": deletion_key})
    assert recovered.json() == {"status": "deleted", "deletion": {"receipt": receipt, "status": "completed"}}
    with connect(settings) as db:
        db.execute("UPDATE deletion_jobs SET receipt_expires_at=now()-interval '1 day' WHERE account_id=%s", (owner,))
    assert client.post("/v1/auth/archive-status", json={**check, "deletionKey": deletion_key}).json() == {"status": "deleted"}
    assert client.get("/v1/me", headers=auth(outsider)).status_code == 200


def test_resource_media_requires_exact_metadata_and_deletes_both_parts(backend):
    client, settings, _ = backend
    first, second, outsider = login(client), login(client), login(client, "unrelated")
    resource_id, audio_id, transcript_id = (str(uuid4()) for _ in range(3))
    waveform = pcm_audio()
    transcript = "A private audio transcript. 中文稿件。".encode()

    def metadata(name, data):
        return {"filename": name, "byteCount": len(data), "sha256": sha256(data).hexdigest()}

    original = metadata("original.wav", waveform)
    attachment = metadata("transcript.txt", transcript)
    resource = command("resource", entityID=resource_id, payload={
        "recordKind": "resourcesItems",
        "value": {"id": resource_id, "kind": "audio", "original": original, "transcriptOriginal": attachment},
    })
    assert push(client, first, resource)[0]["status"] == "applied"
    audio_request = {"mediaID": audio_id, "resourceID": resource_id, "resourcePart": "original",
                     "contentType": "audio/wav", **original}
    txt_request = {"mediaID": transcript_id, "resourceID": resource_id, "resourcePart": "transcript",
                   "contentType": "text/plain", **attachment}
    assert client.post("/v1/media/uploads", json=audio_request, headers=auth(outsider)).status_code == 409
    both = {**audio_request, "attemptID": str(uuid4())}
    assert client.post("/v1/media/uploads", json=both, headers=auth(first)).status_code == 422
    wrong_metadata = {**audio_request, "byteCount": len(waveform) + 1}
    rejected = client.post("/v1/media/uploads", json=wrong_metadata, headers=auth(first))
    assert rejected.json()["code"] == "MEDIA_RESOURCE_METADATA_MISMATCH"
    wrong_filename = {**audio_request, "filename": "transcript.txt", "contentType": "text/plain"}
    assert client.post("/v1/media/uploads", json=wrong_filename, headers=auth(first)).status_code == 422

    tickets = []
    downloads = []
    for contents, registration in ((waveform, audio_request), (transcript, txt_request)):
        ticket = client.post("/v1/media/uploads", json=registration, headers=auth(first)).json()["uploadPath"]
        tickets.append(ticket)
        headers = {"Content-Type": registration["contentType"]}
        assert client.put(ticket, content=contents, headers=headers).status_code == 204
        media_id = registration["mediaID"]
        verified = client.post(f"/v1/media/{media_id}/complete", headers=auth(first)).json()
        assert verified["status"] == "ready" and verified["resourceID"] == resource_id
        assert verified["resourcePart"] == registration["resourcePart"] and verified["filename"] == registration["filename"]
        assert "attemptID" not in verified
        download = client.get(f"/v1/media/{media_id}/download", headers=auth(second)).json()["downloadPath"]
        downloads.append(download)
        assert client.get(download).content == contents

    owner = first["accountID"]
    object_folder = settings.media_root / "accounts" / owner
    assert len(list(object_folder.iterdir())) == 2
    removal = command("resource", entityID=resource_id, command="delete", payload={})
    assert push(client, second, removal)[0]["status"] == "applied"
    for path in downloads:
        assert client.get(path).status_code == 410
    assert client.put(tickets[0], content=waveform, headers={"Content-Type": "audio/wav"}).status_code == 410
    assert client.post("/v1/media/uploads", json=audio_request, headers=auth(first)).json()["code"] == "MEDIA_RESOURCE_DELETED"
    changes = client.get("/v1/sync/pull", headers=auth(first)).json()["changes"]
    assert {change["entityID"] for change in changes if change["kind"] == "delete"} == {resource_id, audio_id, transcript_id}
    with connect(settings) as db:
        assert run_media_cleanup(db, settings) and run_media_cleanup(db, settings)
        assert not run_media_cleanup(db, settings)
    assert not list(object_folder.iterdir())


def test_private_text_upload_rejects_wrong_encoding_and_accepts_json(backend):
    client, _, _ = backend
    session = login(client)
    fixtures = [
        ("text", "original.txt", "text/plain", b"a\xffb", 422),
        ("studyPackage", "original.json", "application/json", '{"title":"中文样题"}'.encode(), 204),
        ("studyPackage", "original.json", "application/json", b'{"title":}', 422),
    ]
    for kind, name, content_type, data, expected_status in fixtures:
        resource_id, media_id = str(uuid4()), str(uuid4())
        metadata = {"filename": name, "byteCount": len(data), "sha256": sha256(data).hexdigest()}
        source = command("resource", entityID=resource_id, payload={
            "recordKind": "resourcesItems", "value": {"id": resource_id, "kind": kind, "original": metadata},
        })
        assert push(client, session, source)[0]["status"] == "applied"
        registration = {"mediaID": media_id, "resourceID": resource_id, "resourcePart": "original",
                        "contentType": content_type, **metadata}
        ticket = client.post("/v1/media/uploads", headers=auth(session), json=registration).json()["uploadPath"]
        upload = client.put(ticket, content=data, headers={"content-type": content_type})
        assert upload.status_code == expected_status, upload.content
        if expected_status == 422:
            assert upload.json()["code"] == "MEDIA_FORMAT_MISMATCH"
