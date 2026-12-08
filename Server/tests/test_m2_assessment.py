import asyncio
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from decimal import Decimal
from hashlib import sha256
import json
import os
import sys
from uuid import UUID, uuid4

from fastapi import FastAPI, Request
from fastapi.testclient import TestClient
import httpx
import psycopg
from psycopg import sql
from psycopg.conninfo import make_conninfo
import pytest

from mola_server import assessment, identity, sync, usage, worker
from mola_server.api import create_app, error_response
from mola_server.assessment import metrics
from mola_server.assessment.models import input_hash
from mola_server.assessment.provider import Outcome, assess, openai_assess
from mola_server.config import Settings
from mola_server.database import connect
from mola_server.errors import APIError
from mola_server.migrate import migrate


@pytest.fixture
def m2(tmp_path, monkeypatch):
    database_url = os.environ.get("MOLA_TEST_DATABASE_URL")
    if not database_url:
        pytest.skip("MOLA_TEST_DATABASE_URL is required for PostgreSQL integration tests")
    schema_name = f"mola_m2_{uuid4().hex}"
    schema = sql.Identifier(schema_name)
    with psycopg.connect(database_url, autocommit=True) as admin:
        admin.execute(sql.SQL("CREATE SCHEMA {}").format(schema))
        try:
            settings = Settings(
                database_url=make_conninfo(database_url, options=f"-c search_path={schema_name}"),
                media_root=tmp_path, identity_enabled=True, assessment_enabled=True,
            )
            migrate(settings)
            monkeypatch.setenv("MOLA_LOCAL_TEST_KEY", "mola-local-m2-fixture")
            monkeypatch.setenv("MOLA_SIGNING_KEY", "private-local-m2-fixture-signing-key-ignored-outside-tests")
            monkeypatch.setenv("MOLA_ASSESSMENT_PROVIDER", "fixture")
            monkeypatch.setenv("MOLA_ASSESSMENT_POLICY_VERSION", "1")
            monkeypatch.setenv("MOLA_ASSESSMENT_DAILY_REQUEST_LIMIT", "100")
            app = FastAPI()
            app.state.settings = settings
            for module in (identity, assessment, usage):
                app.include_router(module.router)

            @app.exception_handler(APIError)
            async def business_error(request: Request, error: APIError):
                return error_response(request, error.status, error.code, error.retryable, error.details)

            with TestClient(app, client=("127.0.0.1", 1234)) as client:
                yield settings, client
        finally:
            admin.execute(sql.SQL("DROP SCHEMA {} CASCADE").format(schema))


def login(client, subject="m2-student"):
    result = client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": "mola-local-m2-fixture"})
    assert result.status_code == 200, result.text
    account = result.json()
    return UUID(account["accountID"]), {"Authorization": f"Bearer {account['accessToken']}"}


def credit(settings, account, *, units=1, source_kind="starter", source_id="test-credit", expires_at=None):
    with connect(settings) as db, db.transaction():
        identity.lock_active_account(db, account)
        return usage.grant_credits(db, account, "sandbox", source_kind=source_kind, source_id=source_id,
                                   units=units, valid_from=datetime.now(UTC) - timedelta(days=1), expires_at=expires_at)


def assessment_option(client, auth, kind="writing"):
    response = client.get("/v1/assessment-options", headers=auth)
    assert response.status_code == 200
    return next(option for option in response.json()["options"] if option["taskKind"] == kind)


def upload(client, auth, *, kind="writing", text="  I kept a journal each day. 我很喜欢。\n"):
    attempt = str(uuid4())
    revision = str(uuid4())
    prompt = "Describe a routine that helped you learn."
    digest = input_hash(task_kind=kind, attempt_id=attempt, content_id="m2.sample", content_version=1,
                        revision_id=revision, prompt=prompt, text=text)
    option = assessment_option(client, auth, kind)
    base = {"attemptID": attempt, "taskKind": kind, "inputHash": digest, "policyVersion": option["policyVersion"]}
    consent_body = {
        **base, "recipientID": option["recipientID"], "purpose": option["purpose"], "fields": ["prompt", "text"],
        "mediaIDs": [], "routingFingerprint": option["routingFingerprint"],
    }
    consent = post(client, auth, "/v1/consents", consent_body)
    assert consent.status_code == 201, consent.text
    consent_id = consent.json()["consentID"]
    input_body = {
        **base, "consentID": consent_id, "contentID": "m2.sample", "contentVersion": 1,
        "revisionID": revision, "prompt": prompt, "text": text, "mediaIDs": [],
    }
    submitted = post(client, auth, "/v1/assessment-inputs", input_body)
    assert submitted.status_code == 201, submitted.text
    return {**base, "consentID": consent_id, "inputID": submitted.json()["inputID"]}


def post(client, auth, path, body, *, key=None):
    return client.post(path, json=body, headers={**auth, "Idempotency-Key": key or uuid4().hex})


def enqueue(client, auth, body, *, key=None):
    return post(client, auth, "/v1/assessment-jobs", body, key=key)


def usage_at(client, auth):
    response = client.get("/v1/usage", headers=auth)
    assert response.status_code == 200, response.text
    return response.json()


def get_job(client, auth, job_id):
    response = client.get(f"/v1/assessment-jobs/{job_id}", headers=auth)
    assert response.status_code == 200, response.text
    return response.json()


def history_at(client, auth, body):
    params = {key: body[key] for key in ("attemptID", "inputHash")}
    response = client.get("/v1/assessment-jobs", headers=auth, params=params)
    assert response.status_code == 200, response.text
    return response.json()


def start_dispatch(settings, *, now=None):
    clock = now or datetime.now(UTC)
    with connect(settings) as db:
        claim = worker.claim_job(db, "sandbox", clock)
        assert claim is not None
        work = worker.prepare_dispatch(db, claim, clock)
        assert work is not None and worker.start_dispatch(db, work, clock)
        return work


def test_disclosure_single_input_and_job_settle_once(m2):
    settings, client = m2
    account, auth = login(client)
    stranger, stranger_auth = login(client, "separate-student")
    assert account != stranger
    options = client.get("/v1/assessment-options", headers=auth).json()
    assert options["available"] and {option["taskKind"] for option in options["options"]} == {"writing", "speaking"}
    assert all(option["mediaKinds"] == [] and option["mode"] == "textOnly" for option in options["options"])
    credit(settings, account)
    body = upload(client, auth, kind="speaking")
    assert usage_at(client, auth)["reserved"] == 0
    first = enqueue(client, auth, body, key="same-attempt")
    assert first.status_code == 202 and first.json()["executionState"] == "queued"
    job_id = first.json()["jobID"]
    assert enqueue(client, auth, body, key="same-attempt").json()["jobID"] == job_id
    different = enqueue(client, auth, {**body, "attemptID": str(uuid4())}, key="same-attempt")
    assert different.status_code == 409 and different.json()["code"] == "request_conflict"
    different_key = enqueue(client, auth, body)
    assert different_key.status_code == 409 and different_key.json()["code"] == "request_conflict"
    assert client.get(f"/v1/assessment-jobs/{job_id}", headers=stranger_auth).status_code == 404
    assert not client.get("/v1/assessment-jobs", headers=stranger_auth).json()["items"]
    assert usage_at(client, auth)["reserved"] == 1
    with connect(settings) as db:
        assert worker.run_once(db, "sandbox")
        assert not worker.run_once(db, "sandbox")
    status = get_job(client, auth, job_id)
    assert (status["executionState"], status["meteringState"]) == ("succeeded", "settled")
    assert status["report"]["provenance"]["inputHash"] == body["inputHash"]
    assert status["report"]["coverage"]["notEvaluated"] == ["pronunciation"]
    assert "我很喜欢" in status["report"]["notes"][0]["evidence"]
    assert client.post(f"/v1/assessment-jobs/{job_id}/cancel", headers=auth).json()["executionState"] == "succeeded"
    assert history_at(client, auth, body)["revocableConsents"][0]["jobID"] == job_id
    withdrawn = client.post(f"/v1/consents/{body['consentID']}/revoke", headers=auth)
    assert withdrawn.status_code == 200 and withdrawn.json()["job"] == status
    assert history_at(client, auth, body) == {"items": [status], "revocableConsents": []}
    balance = usage_at(client, auth)
    assert (balance["available"], balance["reserved"], balance["used"]) == (0, 0, 1)
    assert [entry["kind"] for entry in balance["entries"]].count("settle") == 1


def test_account_export_includes_owned_completed_reports_with_sync_and_new_assessments_disabled(m2):
    settings, client = m2
    owner, auth = login(client)
    stranger, stranger_auth = login(client, "export-separate-student")
    credit(settings, owner, units=3)
    credit(settings, stranger)
    writing = upload(client, auth, kind="writing")
    writing_id = enqueue(client, auth, writing).json()["jobID"]
    with connect(settings) as db:
        assert worker.run_once(db, "sandbox")
    speaking_id = enqueue(client, auth, upload(client, auth, kind="speaking")).json()["jobID"]
    stranger_id = enqueue(client, stranger_auth, upload(client, stranger_auth)).json()["jobID"]
    with connect(settings) as db:
        for _ in range(2):
            assert worker.run_once(db, "sandbox")
    assert client.post(f"/v1/consents/{writing['consentID']}/revoke", headers=auth).status_code == 200
    later_id = enqueue(client, auth, upload(client, auth)).json()["jobID"]

    paused = replace(settings, assessment_enabled=False)
    with TestClient(create_app(paused)) as exports:
        capabilities = exports.get("/v1/capabilities").json()
        assert not capabilities["sync"] and not capabilities["assessment"]
        response = exports.post("/v1/me/export", headers=auth)
        assert response.status_code == 200
        captured = response.json()
        assert captured["accountID"] == str(owner) and captured["assessmentReportCount"] == 2
        snapshot = f"/v1/sync/snapshots/{captured['snapshotID']}"
        reports = f"/v1/me/export/{captured['snapshotID']}/assessment-reports"
        assert exports.get(snapshot, headers=auth).json()["records"] == []
        assert exports.get(reports, headers=stranger_auth).status_code == 404
        assert exports.get(reports, headers=auth, params={"offset": 3}).status_code == 422
        first = exports.get(reports, headers=auth, params={"limit": 1}).json()
        assert [report["jobID"] for report in first["reports"]] == [speaking_id]
        assert first["nextOffset"] == 1

        with connect(settings) as db:
            assert worker.run_once(db, "sandbox")
        second = exports.get(reports, headers=auth, params={"offset": 1, "limit": 1}).json()
        saved = get_job(client, auth, writing_id)
        assert second == {"reports": [{
            "jobID": writing_id, "attemptID": writing["attemptID"], "taskKind": "writing",
            "createdAt": saved["createdAt"], "report": saved["report"],
        }], "nextOffset": None}
        other_export = exports.post("/v1/me/export", headers=stranger_auth).json()
        other_page = exports.get(f"/v1/me/export/{other_export['snapshotID']}/assessment-reports", headers=stranger_auth)
        assert [report["jobID"] for report in other_page.json()["reports"]] == [stranger_id]

        with TestClient(create_app(replace(paused, environment="production"))) as production:
            assert production.post("/v1/me/export", headers=auth).json()["assessmentReportCount"] == 0
            assert production.get(reports, headers=auth).status_code == 404

        cloud = "/v1/me/cloud-records"
        listed = {row["entityID"]: row for row in exports.get(cloud, headers=auth).json()["records"]}
        assert listed[writing["attemptID"]]["taskKind"] == "writing"
        delete = f"{cloud}/attempt/{writing['attemptID']}"
        assert exports.request("DELETE", delete, headers=stranger_auth,
                               json={"confirm": True, "expectedAccountID": str(stranger)}).status_code == 404
        response = exports.request("DELETE", delete, headers=auth,
                                   json={"confirm": True, "expectedAccountID": str(owner)})
        assert response.status_code == 204
        assert writing["attemptID"] not in {row["entityID"] for row in exports.get(cloud, headers=auth).json()["records"]}
        assert get_job(client, auth, writing_id)["report"] is None
        assert exports.get(snapshot, headers=auth).status_code == 404
        assert exports.get(reports, headers=auth).status_code == 404
        replacement = exports.post("/v1/me/export", headers=auth).json()
        page = exports.get(f"/v1/me/export/{replacement['snapshotID']}/assessment-reports", headers=auth).json()
        assert [report["jobID"] for report in page["reports"]] == [later_id, speaking_id]


def test_paused_assessment_preserves_scoped_feedback_and_existing_receipts(m2, monkeypatch):
    settings, client = m2
    account, auth = login(client)
    _, stranger = login(client, "no-assessment-history")
    credit(settings, account, units=2)
    body = upload(client, auth)
    accepted = enqueue(client, auth, body, key="accepted-before-pause").json()
    with connect(settings) as db:
        assert worker.run_once(db, "sandbox")
    monkeypatch.delenv("MOLA_ASSESSMENT_PROVIDER")

    assert client.get("/v1/assessment-options", headers=auth).json() == {"available": False, "hasHistory": True, "options": []}
    assert client.get("/v1/assessment-options", headers=stranger).json()["hasHistory"] is False
    report = get_job(client, auth, accepted["jobID"])
    assert report["report"] and report["meteringState"] == "settled"
    assert enqueue(client, auth, body, key="accepted-before-pause").json() == report
    rejected = enqueue(client, auth, body)
    assert rejected.status_code == 503 and rejected.json()["code"] == "service_unavailable"
    assert usage_at(client, auth)["available"] == 1


def test_concurrent_admission_and_no_charge_when_quota_is_gone(m2):
    settings, client = m2
    account, auth = login(client)
    peer_account, peer_auth = login(client)
    assert peer_account == account and peer_auth != auth
    credit(settings, account)
    requests = [(credentials, upload(client, credentials)) for credentials in (auth, peer_auth)]
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda request: enqueue(client, *request), requests))
    assert sorted(result.status_code for result in results) == [202, 409]
    remaining_auth, remaining = requests[next(index for index, result in enumerate(results) if result.status_code == 409)]
    with connect(settings) as db:
        assert worker.run_once(db, "sandbox")
    quota = enqueue(client, remaining_auth, remaining)
    assert quota.status_code == 409 and quota.json()["code"] == "quota_exhausted"
    assert usage_at(client, auth)["used"] == 1
    assert history_at(client, auth, remaining) == {"items": [], "revocableConsents": []}
    with connect(settings) as db:
        assert db.execute("SELECT count(*) AS n FROM assessment_jobs").fetchone()["n"] == 1
        assert db.execute("SELECT admitted FROM assessment_daily_admissions").fetchone()["admitted"] == 1
        unused = db.execute(
            """SELECT prompt, response_text, purged_at FROM assessment_inputs WHERE id = %s""", (remaining["inputID"],),
        ).fetchone()
        assert unused["prompt"] is None and unused["response_text"] is None and unused["purged_at"] is not None
    assert enqueue(client, auth, remaining).json()["code"] == "consent_required"


def test_withdraw_abandoned_input_without_a_job_while_admission_is_paused(m2, monkeypatch):
    settings, client = m2
    _, auth = login(client)
    _, stranger = login(client, "not-the-owner")
    abandoned = upload(client, auth)
    other = upload(client, auth)
    original_routing = assessment_option(client, auth)["routingFingerprint"]
    monkeypatch.delenv("MOLA_ASSESSMENT_PROVIDER")

    assert client.get("/v1/assessment-options", headers=auth).json()["hasHistory"]
    assert history_at(client, auth, {**abandoned, "inputHash": other["inputHash"]})["revocableConsents"] == []
    assert history_at(client, stranger, abandoned) == {"items": [], "revocableConsents": []}
    assert history_at(client, auth, abandoned) == {"items": [], "revocableConsents": [{
        "consentID": abandoned["consentID"], "jobID": None, "policyVersion": 1, "recipientID": "mola-fixture",
        "routingFingerprint": original_routing,
    }]}

    path = f"/v1/consents/{abandoned['consentID']}/revoke"
    assert client.post(path, headers=stranger).status_code == 404
    for _ in range(2):
        revoked = client.post(path, headers=auth)
        assert revoked.status_code == 200
        assert revoked.json() == {"consentID": abandoned["consentID"], "revoked": True, "job": None}
    assert history_at(client, auth, abandoned) == {"items": [], "revocableConsents": []}
    assert history_at(client, auth, other)["revocableConsents"][0]["consentID"] == other["consentID"]
    assert not usage_at(client, auth)["entries"]
    with connect(settings) as db:
        saved = db.execute("SELECT prompt, response_text, purged_at FROM assessment_inputs WHERE id = %s",
                           (abandoned["inputID"],)).fetchone()
        assert saved["prompt"] is None and saved["response_text"] is None and saved["purged_at"] is not None


def test_cancel_and_consent_revocation_win_over_late_provider_reply(m2):
    settings, client = m2
    account, auth = login(client)
    credit(settings, account)
    body = upload(client, auth)
    job = enqueue(client, auth, body).json()
    work = start_dispatch(settings)
    response = client.post(f"/v1/consents/{body['consentID']}/revoke", headers=auth)
    assert response.status_code == 200 and response.json()["job"]["errorCode"] == "consent_revoked"
    with connect(settings) as db:
        measured = replace(assess(work), input_tokens=50, output_tokens=20)
        worker.complete_dispatch(db, work, measured, datetime.now(UTC))
        observed = metrics.job_status(db, "sandbox", work.job_id)
        assert (observed["input_tokens"], observed["output_tokens"], observed["metering_state"]) == (50, 20, "released")
        saved = db.execute("SELECT prompt, response_text, purged_at FROM assessment_inputs").fetchone()
        assert saved["prompt"] is None and saved["response_text"] is None and saved["purged_at"] is not None
    cancelled = client.post(f"/v1/assessment-jobs/{job['jobID']}/cancel", headers=auth).json()
    assert cancelled["executionState"] == "cancelled" and cancelled["report"] is None
    balance = usage_at(client, auth)
    assert balance["available"] == 1 and not balance["used"]
    assert [entry["kind"] for entry in balance["entries"]].count("release") == 1


def test_leases_reclaim_only_before_dispatch_and_unknown_has_expiration(m2):
    settings, client = m2
    account, auth = login(client)
    credit(settings, account)
    job_id = enqueue(client, auth, upload(client, auth)).json()["jobID"]
    clock = datetime.now(UTC) + timedelta(seconds=1)
    with connect(settings) as db:
        claimed = worker.claim_job(db, "sandbox", clock)
        assert claimed is not None
        redelivery_clock = clock + worker.LEASE + timedelta(seconds=1)
        redelivery = worker.claim_job(db, "sandbox", redelivery_clock)
        assert redelivery is not None and redelivery.lease_epoch > claimed.lease_epoch
        assert worker.prepare_dispatch(db, claimed, redelivery_clock) is None
        work = worker.prepare_dispatch(db, redelivery, redelivery_clock)
        assert work is not None and worker.start_dispatch(db, work, redelivery_clock)
        after_lease = redelivery_clock + worker.LEASE + timedelta(seconds=1)
        worker.sweep_jobs(db, "sandbox", after_lease)
        assert worker.claim_job(db, "sandbox", after_lease) is None
    unknown = get_job(client, auth, job_id)
    assert (unknown["executionState"], unknown["meteringState"]) == ("outcomeUnknown", "held")
    assert unknown["nextReviewAt"] and unknown["resolutionDeadline"]
    other = enqueue(client, auth, upload(client, auth))
    assert other.status_code == 409 and other.json()["code"] == "assessment_in_progress"
    assert usage_at(client, auth)["reserved"] == 1
    cutoff = redelivery_clock + worker.MAX_UNKNOWN_LIFETIME + timedelta(seconds=1)
    with connect(settings) as db:
        worker.sweep_jobs(db, "sandbox", cutoff)
        measured = replace(assess(work), input_tokens=72, output_tokens=30)
        worker.complete_dispatch(db, work, measured, cutoff)
        assert db.execute("SELECT count(*) AS n FROM assessment_provider_attempts").fetchone()["n"] == 1
        observed = metrics.job_status(db, "sandbox", work.job_id)
        assert (observed["input_tokens"], observed["output_tokens"], observed["delivery_error"]) == (72, 30, "outcome_unknown")
        worker.purge_expired_inputs(db, "sandbox", cutoff + timedelta(days=2))
        assert db.execute("SELECT count(*) AS n FROM assessment_inputs WHERE prompt IS NOT NULL").fetchone()["n"] == 0
    expired = get_job(client, auth, job_id)
    assert (expired["executionState"], expired["meteringState"], expired["report"]) == ("expired", "released", None)
    assert usage_at(client, auth)["available"] == 1 and usage_at(client, auth)["used"] == 0


def test_across_period_settle_refund_and_restore_preserve_original_buckets(m2):
    settings, client = m2
    account, auth = login(client)
    cutoff = datetime.now(UTC) + timedelta(seconds=30)
    period = credit(settings, account, source_kind="subscription", source_id="verified-period-1", expires_at=cutoff)
    assert period == credit(settings, account, units=4, source_kind="subscription",
                            source_id="verified-period-1", expires_at=cutoff)
    purchase = credit(settings, account, units=2, source_kind="purchase", source_id="verified-transaction-1")
    settled_job = enqueue(client, auth, upload(client, auth)).json()["jobID"]
    future = cutoff + timedelta(seconds=1)
    work = start_dispatch(settings, now=future)
    with connect(settings) as db:
        worker.complete_dispatch(db, work, assess(work), future)
        allocation = db.execute("SELECT grant_id FROM usage_reservations WHERE job_id = %s", (settled_job,)).fetchone()
        assert allocation["grant_id"] == period
        assert usage.usage_summary(db, account, "sandbox", as_of=future)["available"] == 2
        with db.transaction():
            identity.lock_active_account(db, account)
            assert usage.change_subscription_expiry(db, account, "sandbox", source_id="verified-period-1",
                                                    expires_at=cutoff, effect_key="verified-boundary")
    flight = enqueue(client, auth, upload(client, auth)).json()["jobID"]
    in_flight = start_dispatch(settings)
    source = {"source_kind": "purchase", "source_id": "verified-transaction-1"}
    with connect(settings) as db, db.transaction():
        identity.lock_active_account(db, account)
        assert usage.revoke_credits(db, account, "sandbox", **source, effect_key="refund-v2")
        assert not usage.revoke_credits(db, account, "sandbox", **source, effect_key="refund-v2")
        held = db.execute("SELECT units, reserved, settled, revoked_units FROM usage_grants WHERE id = %s", (purchase,)).fetchone()
        assert held == {"units": 2, "reserved": 0, "settled": 0, "revoked_units": 2}
    with connect(settings) as db:
        measured = replace(assess(in_flight), input_tokens=32, output_tokens=11)
        worker.complete_dispatch(db, in_flight, measured, datetime.now(UTC))
        observed = metrics.job_status(db, "sandbox", in_flight.job_id)
        assert (observed["input_tokens"], observed["output_tokens"], observed["delivery_error"]) == (32, 11, "entitlements_revoked")
        with db.transaction():
            identity.lock_active_account(db, account)
            assert usage.restore_credits(db, account, "sandbox", **source, effect_key="refund-reversed-v3")
            assert not usage.restore_credits(db, account, "sandbox", **source, effect_key="refund-reversed-v3")
    assert get_job(client, auth, flight)["errorCode"] == "entitlements_revoked"
    assert get_job(client, auth, settled_job)["executionState"] == "succeeded"
    balance = usage_at(client, auth)
    assert (balance["available"], balance["reserved"], balance["used"]) == (2, 0, 1)


def test_policy_and_scope_checks_one_use_consent_and_cross_account_purchase(m2, monkeypatch):
    settings, client = m2
    account, auth = login(client)
    stranger, stranger_auth = login(client, "foreign-m2")
    credit(settings, account, source_kind="purchase", source_id="same-verified-transaction")
    with pytest.raises(APIError, match="owner_mismatch"):
        credit(settings, stranger, source_kind="purchase", source_id="same-verified-transaction")
    body = upload(client, auth)
    misplaced = enqueue(client, stranger_auth, body)
    assert misplaced.status_code == 409 and misplaced.json()["code"] == "consent_required"
    changed = enqueue(client, auth, {**body, "inputHash": "0" * 64})
    assert changed.status_code == 409 and changed.json()["code"] == "consent_required"
    monkeypatch.setenv("MOLA_ASSESSMENT_POLICY_VERSION", "2")
    stale = enqueue(client, auth, body)
    assert stale.status_code == 409 and stale.json()["code"] == "consent_required"
    assert usage_at(client, auth)["available"] == 1 and usage_at(client, auth)["reserved"] == 0


@pytest.mark.parametrize(("setting", "changed"), (
    ("MOLA_OPENAI_MODEL", "updated-fixture-model"),
    ("MOLA_OPENAI_RETENTION", "Updated retention used only in this test"),
))
def test_new_consent_matches_the_disclosure_seen_before_confirmation(m2, monkeypatch, setting, changed):
    settings, client = m2
    account, auth = login(client)
    credit(settings, account)
    monkeypatch.setenv("MOLA_ASSESSMENT_PROVIDER", "openai")
    monkeypatch.setenv("MOLA_OPENAI_API_KEY", "not-used-by-this-test")
    monkeypatch.setenv("MOLA_OPENAI_MODEL", "original-fixture-model")
    monkeypatch.setenv("MOLA_OPENAI_RETENTION", "Original retention used only in this test")
    original = assessment_option(client, auth)
    body = {"attemptID": str(uuid4()), "taskKind": "writing", "inputHash": "a" * 64,
            "policyVersion": original["policyVersion"], "recipientID": original["recipientID"],
            "purpose": original["purpose"], "fields": original["fields"], "mediaIDs": [],
            "routingFingerprint": original["routingFingerprint"]}

    monkeypatch.setenv(setting, changed)
    current = assessment_option(client, auth)
    assert (current["policyVersion"], current["recipientID"]) == (original["policyVersion"], original["recipientID"])
    assert current["routingFingerprint"] != original["routingFingerprint"]
    denied = post(client, auth, "/v1/consents", body)
    assert denied.status_code == 409 and denied.json()["code"] == "consent_required"
    assert history_at(client, auth, body) == {"items": [], "revocableConsents": []}
    assert usage_at(client, auth)["available"] == 1 and usage_at(client, auth)["reserved"] == 0

    consent = post(client, auth, "/v1/consents", {**body, "routingFingerprint": current["routingFingerprint"]})
    assert consent.status_code == 201
    assert history_at(client, auth, body)["revocableConsents"][0]["routingFingerprint"] == current["routingFingerprint"]


def test_legacy_consent_receipt_replays_without_authorizing_a_new_request(m2):
    settings, client = m2
    account, auth = login(client)
    option = assessment_option(client, auth)
    legacy = {"attemptID": str(uuid4()), "taskKind": "writing", "inputHash": "c" * 64,
              "policyVersion": option["policyVersion"], "recipientID": option["recipientID"],
              "purpose": option["purpose"], "fields": option["fields"], "mediaIDs": []}
    rejected = post(client, auth, "/v1/consents", legacy)
    assert rejected.status_code == 409 and rejected.json()["code"] == "consent_required"

    receipt = post(client, auth, "/v1/consents", {**legacy, "routingFingerprint": option["routingFingerprint"]}, key="old-consent")
    assert receipt.status_code == 201
    digest = sha256(json.dumps(legacy, sort_keys=True, separators=(",", ":")).encode("ascii")).hexdigest()
    with connect(settings) as db, db.transaction():
        changed = db.execute("UPDATE assessment_consents SET request_fingerprint=%s WHERE id=%s AND account_id=%s",
                             (digest, receipt.json()["consentID"], account))
        assert changed.rowcount == 1
    replay = post(client, auth, "/v1/consents", legacy, key="old-consent")
    assert replay.status_code == 201 and replay.json() == receipt.json()


def test_invalid_report_and_changed_input_release_without_charging(m2):
    settings, client = m2
    account, auth = login(client)
    credit(settings, account)
    job_id = enqueue(client, auth, upload(client, auth)).json()["jobID"]
    with connect(settings) as db:
        assert worker.run_once(db, "sandbox", provider=lambda _: Outcome("succeeded", payload={"schemaVersion": 1, "notes": []}))
    invalid = get_job(client, auth, job_id)
    assert invalid["errorCode"] == "invalid_provider_response" and invalid["meteringState"] == "released"

    changed = upload(client, auth)
    changed_job_id = enqueue(client, auth, changed).json()["jobID"]
    calls = []
    with connect(settings) as db:
        db.execute("UPDATE assessment_inputs SET response_text = %s WHERE id = %s",
                   ("changed outside the permitted workflow", changed["inputID"]))
        assert worker.run_once(db, "sandbox", provider=lambda work: calls.append(work))
    failed = get_job(client, auth, changed_job_id)
    assert failed["errorCode"] == "input_not_ready" and failed["meteringState"] == "released"
    assert calls == []
    balance = usage_at(client, auth)
    assert (balance["available"], balance["reserved"], balance["used"]) == (1, 0, 0)


def test_platform_budget_and_deletion_remove_delivery_even_if_result_arrives(m2, monkeypatch):
    settings, client = m2
    owner, auth = login(client, "deleted-owner")
    next_owner, next_auth = login(client, "different-owner")
    credit(settings, owner)
    credit(settings, next_owner)
    monkeypatch.setenv("MOLA_ASSESSMENT_DAILY_REQUEST_LIMIT", "1")
    job = enqueue(client, auth, upload(client, auth)).json()
    blocked = enqueue(client, next_auth, upload(client, next_auth))
    assert blocked.status_code == 503 and blocked.json()["details"]["reason"] == "daily_assessment_budget"
    assert usage_at(client, next_auth)["available"] == 1
    work = start_dispatch(settings)
    deleted = client.request("DELETE", "/v1/me", headers={**auth, "Idempotency-Key": str(uuid4())},
                             json={"confirm": True, "expectedAccountID": str(owner)})
    assert deleted.status_code == 202, deleted.text
    with connect(settings) as db:
        assert identity.run_account_deletions(db, settings)
        assert db.execute("SELECT status FROM accounts WHERE id = %s", (owner,)).fetchone()["status"] == "deleted"
        measured = replace(assess(work), provider_request_id="req_late_account_delete", input_tokens=32,
                           output_tokens=16, cached_input_tokens=4)
        now = datetime.now(UTC)
        worker.complete_dispatch(db, work, measured, now, elapsed_ms=92)
        worker.complete_dispatch(db, work, measured, now + timedelta(seconds=1), elapsed_ms=101)
        observed = metrics.job_status(db, "sandbox", work.job_id)
        assert (observed["input_tokens"], observed["output_tokens"], observed["cached_input_tokens"]) == (32, 16, 4)
        assert observed["observed_at"] == now and observed["elapsed_ms"] == 92
        assert observed["provider_outcome"] == "succeeded" and observed["delivery_error"] == "account_deleted"
        row = db.execute("SELECT execution_state, report FROM assessment_jobs WHERE id = %s", (job["jobID"],)).fetchone()
        assert row == {"execution_state": "cancelled", "report": None}
        assert db.execute("SELECT count(*) AS n FROM assessment_inputs WHERE account_id = %s AND prompt IS NOT NULL",
                          (owner,)).fetchone()["n"] == 0


@pytest.mark.parametrize("withdraw_before_recovery", (False, True))
def test_recovery_uses_the_saved_provider_result_after_failed_report_transaction(m2, monkeypatch, withdraw_before_recovery):
    settings, client = m2
    monkeypatch.setenv("MOLA_ASSESSMENT_PROVIDER", "openai")
    monkeypatch.setenv("MOLA_OPENAI_API_KEY", "unused-local-response-fixture")
    monkeypatch.setenv("MOLA_OPENAI_MODEL", "fixture-completion-model")
    monkeypatch.setenv("MOLA_OPENAI_RETENTION", "本次测试使用独立响应样本。")
    account, auth = login(client)
    credit(settings, account)
    uploaded = upload(client, auth)
    job_id = enqueue(client, auth, uploaded).json()["jobID"]
    work = start_dispatch(settings)
    now = datetime.now(UTC)
    notes = [
        {"dimension": dimension, "evidence": "I kept a journal each day.",
         "observation": "这句话交代了学习习惯。", "nextAction": "补充一次具体的记录经历。"}
        for dimension in ("taskResponse", "coherence")
    ]
    calls = []

    def reply(request):
        calls.append(request.headers["X-Client-Request-Id"])
        messages = json.loads(request.content)["messages"]
        assert json.loads(messages[-1]["content"]) == {"prompt": work.prompt, "text": work.text}
        return httpx.Response(200, headers={"x-request-id": "req_after_failed_save"}, json={
            "choices": [{"finish_reason": "stop", "message": {"content": json.dumps({"schemaVersion": 1, "notes": notes})}}],
            "usage": {"prompt_tokens": 45, "completion_tokens": 18},
        })

    measured = asyncio.run(openai_assess(work, "unused-local-response-fixture", transport=httpx.MockTransport(reply)))
    assert measured.state == "succeeded" and calls == [work.upstream_key]

    def fail_to_save_report(*args, **kwargs):
        raise RuntimeError("fixture report write failure")

    with monkeypatch.context() as patch, connect(settings) as db:
        patch.setattr(worker, "finish_job", fail_to_save_report)
        with pytest.raises(RuntimeError, match="fixture report write failure"):
            worker.complete_dispatch(db, work, measured, now, elapsed_ms=143)
        observed = metrics.job_status(db, "sandbox", work.job_id)
        assert (observed["input_tokens"], observed["output_tokens"], observed["elapsed_ms"]) == (45, 18, 143)
        assert observed["provider_outcome"] == "succeeded" and observed["execution_state"] == "running"
        pending = db.execute("SELECT pending_result FROM assessment_jobs WHERE id = %s", (job_id,)).fetchone()
        assert pending["pending_result"] == {"state": "succeeded", "notes": notes}
    balance = usage_at(client, auth)
    assert (balance["available"], balance["reserved"], balance["used"]) == (0, 1, 0)
    assert get_job(client, auth, job_id)["report"] is None

    if withdraw_before_recovery:
        withdrawn = client.post(f"/v1/consents/{uploaded['consentID']}/revoke", headers=auth)
        assert withdrawn.status_code == 200

    clock = now + worker.LEASE + timedelta(seconds=1)
    with connect(settings) as db:
        for _ in range(2):
            worker.run_once(db, "sandbox", clock=lambda: clock, provider=lambda _: pytest.fail("Repeated provider request"))
        saved = db.execute("SELECT pending_result FROM assessment_jobs WHERE id = %s", (job_id,)).fetchone()
        assert saved["pending_result"] is None
        if withdraw_before_recovery:
            source = db.execute("SELECT prompt, response_text FROM assessment_inputs WHERE id = %s", (uploaded["inputID"],)).fetchone()
            assert source == {"prompt": None, "response_text": None}

    recovered = get_job(client, auth, job_id)
    balance = usage_at(client, auth)
    assert calls == [work.upstream_key]
    if withdraw_before_recovery:
        assert (recovered["executionState"], recovered["errorCode"], recovered["report"]) == ("cancelled", "consent_revoked", None)
        assert (balance["available"], balance["reserved"], balance["used"]) == (1, 0, 0)
    else:
        assert recovered["executionState"] == "succeeded"
        assert recovered["report"]["notes"] == notes
        assert recovered["report"]["provenance"]["inputHash"] == uploaded["inputHash"]
        assert (balance["available"], balance["reserved"], balance["used"]) == (0, 0, 1)
        assert [item["kind"] for item in balance["entries"]].count("settle") == 1


def test_metrics_cli_reports_partial_costs_and_job_status_without_work_content(m2, monkeypatch, capsys):
    settings, client = m2
    account, auth = login(client)
    credit(settings, account, units=2)
    text = "Private diagnostic essay content should be absent."
    earliest = datetime.now(UTC).date()
    outcomes = [
        lambda work: replace(assess(work), input_tokens=100, output_tokens=20, cached_input_tokens=20),
        lambda _: Outcome("failed", "invalid_provider_response", input_tokens=200, output_tokens=30, cached_input_tokens=40),
        lambda _: Outcome("outcomeUnknown", "outcome_unknown", provider_request_id="req_timeout_fixture"),
    ]
    for provider in outcomes:
        job = enqueue(client, auth, upload(client, auth, text=text)).json()
        with connect(settings) as db:
            assert worker.run_once(db, "sandbox", provider=provider)
    until = datetime.now(UTC).date() + timedelta(days=1)
    monkeypatch.setenv("MOLA_DATABASE_URL", settings.database_url)
    monkeypatch.setenv("MOLA_ENV", "local")
    rates = ["--currency", "USD", "--input-rate", "2", "--output-rate", "5", "--cached-input-rate", "1"]
    args = ["metrics", "summary", "--start", earliest.isoformat(), "--end", until.isoformat()]
    with connect(settings) as db:
        model = db.execute("SELECT provider_model FROM assessment_jobs LIMIT 1").fetchone()["provider_model"]
        assert metrics.job_status(db, "production", UUID(job["jobID"])) is None
    monkeypatch.setattr(sys, "argv", args)
    metrics.main()
    [unpriced] = json.loads(capsys.readouterr().out)["routes"]
    assert unpriced["estimated_provider_cost"] is None and unpriced["observed_input_tokens"] == 300
    monkeypatch.setattr(sys, "argv", [*args, *rates, "--provider", "mola-fixture", "--model", model])
    metrics.main()
    raw = capsys.readouterr().out
    assert text not in raw and str(account) not in raw and "req_timeout_fixture" not in raw
    summary = json.loads(raw)
    assert summary["environment"] == "sandbox" and summary["currency"] == "USD"
    [route] = summary["routes"]
    assert (route["jobs"], route["delivered"], route["failed"], route["awaiting_review"], route["reserved_units"]) == (3, 1, 1, 1, 1)
    assert (route["metered_attempts"], route["metered_undelivered_attempts"], route["started_attempts_without_usage"]) == (2, 1, 1)
    assert (route["observed_input_tokens"], route["observed_output_tokens"], route["observed_cached_tokens"]) == (300, 50, 60)
    assert route["priced_attempts"] == 2 and Decimal(route["estimated_provider_cost"]) == Decimal("0.000790")
    assert Decimal(route["estimated_provider_cost_per_delivered_report"]) == Decimal("0.000790")
    assert Decimal(route["priced_attempt_p95"]) == Decimal("0.000510")
    assert Decimal(route["valid_report_rate"]) == Decimal("0.5")

    monkeypatch.setattr(sys, "argv", ["metrics", "job", job["jobID"]])
    metrics.main()
    raw = capsys.readouterr().out
    assert text not in raw and str(account) not in raw and "input_hash" not in raw
    decoded = json.loads(raw)["job"]
    assert decoded["provider_request_id"] == "req_timeout_fixture"
    assert decoded["provider_outcome"] == "outcomeUnknown" and decoded["metering_state"] == "held"


def test_sync_tombstone_revokes_matching_input_and_releases_original_reservation(m2):
    settings, client = m2
    owner, auth = login(client, "delete-one-attempt")
    credit(settings, owner)
    selected = upload(client, auth)
    unrelated = upload(client, auth)
    job = enqueue(client, auth, selected).json()
    work = start_dispatch(settings)
    with connect(settings) as db, db.transaction():
        identity.lock_active_account(db, owner)
        head = sync.lock_sync_head(db, owner)
        op = sync.Operation(opID=uuid4(), entityType="attempt", entityID=selected["attemptID"],
                            command="delete", baseRevision=0, schemaVersion=1, payload={})
        assert sync.apply_operation(db, head, op)["status"] == "applied"
    with connect(settings) as db:
        worker.complete_dispatch(db, work, assess(work), datetime.now(UTC))
        assert db.execute("SELECT prompt FROM assessment_inputs WHERE id = %s", (selected["inputID"],)).fetchone()["prompt"] is None
        assert db.execute("SELECT prompt FROM assessment_inputs WHERE id = %s", (unrelated["inputID"],)).fetchone()["prompt"]
    assert get_job(client, auth, job["jobID"])["executionState"] == "cancelled"
    assert usage_at(client, auth)["available"] == 1
    assert enqueue(client, auth, selected).json()["code"] == "attempt_deleted"
