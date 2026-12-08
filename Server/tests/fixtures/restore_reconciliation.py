"""Loopback simulator fixture for a pending restore and server-delivered refunds."""

from datetime import timedelta
from hmac import compare_digest
import os
from uuid import UUID

from fastapi import Request
from fastapi.testclient import TestClient

from mola_server import commerce, identity, usage
from mola_server.api import create_app
from mola_server.config import Settings
from mola_server.database import connect
from mola_server.errors import APIError
from test_m3_m4_commerce import BUNDLE, GROUP, MONTH, PACK, FixtureVerifier, apply, consume, event, fact


settings = Settings.from_env()
subject = os.environ["MOLA_TEST_RESTORE_SUBJECT"]
test_key = os.environ["MOLA_LOCAL_TEST_KEY"]
if settings.environment != "local" or settings.commerce_enabled or not subject.startswith("restore-qa-"):
    raise RuntimeError("Use a new isolated loopback store account with purchases paused")

service = commerce.CommerceService(
    commerce.CommerceCatalog("sandbox", BUNDLE, GROUP, (
        commerce.CatalogProduct(id=MONTH, plan="monthly", includedCredits=8, policyVersion=1),
        commerce.CatalogProduct(id=PACK, plan="credits", includedCredits=12, policyVersion=1),
    )),
    FixtureVerifier(),
)
app = create_app(settings)
app.dependency_overrides[commerce.get_commerce] = lambda: service


with TestClient(app, client=("127.0.0.1", 0)) as client:
    session = client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": test_key})
    session.raise_for_status()
    owner = UUID(session.json()["accountID"])
    headers = {"Authorization": "Bearer " + session.json()["accessToken"]}
    now = commerce.utc_now()
    previous_start = now - timedelta(days=31)
    previous_end = now - timedelta(minutes=1)
    pack_start = now - timedelta(days=35)
    with connect(settings) as db:
        if db.execute("SELECT 1 FROM commerce_purchase_origins LIMIT 1").fetchone():
            raise RuntimeError("Use an empty commerce fixture database")
        with db.transaction():
            identity.lock_active_account(db, owner)
            token = commerce.obtain_token(db, "sandbox", owner)
        pack = fact(token, pack_start, product=PACK)
        apply(db, service, event(pack), pack_start, owner)
        consume(db, owner, 4, pack_start + timedelta(minutes=1))
        expired = fact(token, previous_start, previous_end)
        apply(db, service, event(expired), previous_start, owner)
    renewed = fact(token, previous_end, previous_end + timedelta(days=31),
                   original=expired.original_transaction_id, signed=now)
    service.verifier.lookup[expired.original_transaction_id] = [event(renewed, source="reconcile")]
    service.verifier.lookup[pack.original_transaction_id] = [event(pack, source="reconcile")]
    refunded = pack.model_copy(update={"signed_at": now, "revocation_at": now})
    reversed_at = now + timedelta(seconds=1)
    service.verifier.inbox["restore-fixture-refund"] = event(
        refunded, source="notification", notification_type="REFUND", at=now
    )
    service.verifier.inbox["restore-fixture-refund-reversed"] = event(
        pack, source="notification", notification_type="REFUND_REVERSED", at=reversed_at
    )
    result = client.post("/v1/commerce/reconcile", headers=headers)
    result.raise_for_status()
    assert client.get("/v1/commerce/reconcile", headers=headers).json()["status"] == "scheduled"
    assert client.get("/v1/entitlements", headers=headers).json()["status"] == "expired"


def require_fixture_key(request: Request):
    received_key = request.headers.get("X-Mola-Test-Key", "").encode()
    if not request.client or request.client.host != "127.0.0.1" or not compare_digest(received_key, test_key.encode()):
        raise APIError(404, "FIXTURE_UNAVAILABLE")


@app.post("/fixture/finish-restore")
def finish_restore(request: Request):
    require_fixture_key(request)
    with connect(settings) as db:
        for _ in range(2):
            commerce.process_reconcile(db, service, commerce.utc_now())
        rows = db.execute("SELECT reconcile_result FROM commerce_purchase_origins WHERE account_id=%s", (owner,)).fetchall()
        if len(rows) != 2 or any(row["reconcile_result"] != "verified" for row in rows):
            raise RuntimeError("The fixture orders were not both verified")
    return {"status": "verified"}


@app.post("/fixture/finish-notification")
def finish_notification(request: Request):
    require_fixture_key(request)
    with connect(settings) as db:
        if not commerce.process_notification(db, service, commerce.utc_now()):
            raise RuntimeError("Enqueue a fixture notification before processing")
        balance = usage.usage_summary(db, owner, service.catalog.environment)
    return {"available": balance["available"], "used": balance["used"]}
