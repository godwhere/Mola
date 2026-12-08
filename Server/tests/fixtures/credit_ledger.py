"""Loopback simulator fixture with refunded and restored credit-pack history."""

from datetime import UTC, datetime, timedelta
import os
from uuid import UUID

from fastapi.testclient import TestClient

from mola_server import commerce, identity, usage
from mola_server.api import create_app
from mola_server.config import Settings
from mola_server.database import connect
from test_m3_m4_commerce import BUNDLE, GROUP, PACK, FixtureVerifier, apply, consume, event, fact


settings = Settings.from_env()
test_key = os.environ["MOLA_LOCAL_TEST_KEY"]
subject = os.environ["MOLA_TEST_LEDGER_SUBJECT"]
if settings.environment != "local" or settings.commerce_enabled or not subject.startswith("ledger-qa-"):
    raise RuntimeError("Use an isolated local account with sales paused")

app = create_app(settings)
service = commerce.CommerceService(
    commerce.CommerceCatalog("sandbox", BUNDLE, GROUP, (
        commerce.CatalogProduct(id=PACK, plan="credits", includedCredits=12, policyVersion=1),
    )),
    FixtureVerifier(),
)
with TestClient(app, client=("127.0.0.1", 0)) as client:
    login = client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": test_key})
    login.raise_for_status()
    owner = UUID(login.json()["accountID"])

with connect(settings) as db:
    if db.execute("SELECT 1 FROM usage_grants WHERE account_id=%s LIMIT 1", (owner,)).fetchone():
        raise RuntimeError("Use a fresh account for the credit ledger fixture")
    with db.transaction():
        identity.lock_active_account(db, owner)
        token = commerce.obtain_token(db, "sandbox", owner)
    now = datetime.now(UTC)
    original = fact(token, now - timedelta(days=2), product=PACK, transaction_id="4700000011223344")
    another = fact(token, now - timedelta(days=1), product=PACK, transaction_id="4700000099887766")
    apply(db, service, event(original), now, owner)
    consume(db, owner, 4, now)
    apply(db, service, event(another), now, owner)
    apply(db, service, event(original, source="notification", notification_type="REFUND", at=now + timedelta(seconds=1)),
          now + timedelta(seconds=1))
    apply(db, service, event(original, source="notification", notification_type="REFUND_REVERSED", at=now + timedelta(seconds=2)),
          now + timedelta(seconds=2))
    with db.transaction():
        identity.lock_active_account(db, owner)
        for index in range(26):
            usage.grant_credits(db, owner, "sandbox", source_kind="starter", source_id=f"ledger-fixture-{index}",
                                units=1, valid_from=now)
