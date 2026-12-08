from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
from uuid import uuid4
import os

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi.testclient import TestClient
from fastapi.responses import JSONResponse
import psycopg
from psycopg import sql
from psycopg.rows import dict_row
import pytest

from mola_server import commerce, identity, usage
from mola_server.api import create_app
from mola_server.commerce_apple import (
    AppleStoreCredentials, AppleStoreVerifier, VerifiedEvent, VerifiedHistoryPage, VerifiedRefundHistoryPage,
    VerifiedRenewal, VerifiedTransaction,
)
from mola_server.config import Settings
from mola_server.database import get_db
from mola_server.errors import APIError

UTC = timezone.utc
GROUP = "7001"
BUNDLE = "com.yasimola.app"
MONTH = "test.mola.plus.month"
YEAR = "test.mola.plus.year"
PACK = "test.mola.ai.pack"


class FixtureVerifier:
    def __init__(self):
        self.events = {}
        self.inbox = {}
        self.lookup = {}
        self.lookup_calls = []
        self.history = {}
        self.history_calls = []
        self.refund_pages = {}
        self.refund_calls = []

    def transaction(self, signed):
        event = self.events.get(signed)
        if event is None:
            raise APIError(422, "APPLE_SIGNED_DATA_INVALID")
        return event

    def notification(self, signed):
        event = self.inbox.get(signed)
        if event is None:
            raise APIError(422, "APPLE_SIGNED_DATA_INVALID")
        return event

    def current(self, original, kind):
        self.lookup_calls.append((original, kind))
        response = self.lookup.get(original)
        if response is None:
            raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
        return response

    def subscription_history(self, original, group, revision):
        self.history_calls.append((original, group, revision))
        response = self.history.get((original, revision), VerifiedHistoryPage((), revision or "empty-history", False))
        if isinstance(response, APIError):
            raise response
        return response

    def refund_history(self, notification_type, start, end, token):
        self.refund_calls.append((notification_type, start, end, token))
        response = self.refund_pages.get((notification_type, token), VerifiedRefundHistoryPage((), None))
        if isinstance(response, APIError):
            raise response
        return response


@pytest.fixture
def db():
    url = os.getenv("MOLA_TEST_DATABASE_URL")
    if not url:
        pytest.skip("MOLA_TEST_DATABASE_URL must point to an isolated PostgreSQL test database")
    schema = sql.Identifier("commerce_test_" + uuid4().hex)
    with psycopg.connect(url, row_factory=dict_row, autocommit=True) as db:
        db.execute(sql.SQL("CREATE SCHEMA {}").format(schema))
        try:
            db.execute(sql.SQL("SET search_path TO {}").format(schema))
            migrations = Path(__file__).resolve().parents[1] / "migrations"
            with db.transaction():
                for migration in sorted(migrations.glob("*.sql")):
                    db.execute(migration.read_text(), prepare=False)
            yield db
        finally:
            db.execute("SET search_path TO public")
            db.execute(sql.SQL("DROP SCHEMA {} CASCADE").format(schema))


@pytest.fixture
def service():
    product = commerce.CatalogProduct
    config = commerce.CommerceCatalog(
        "sandbox", BUNDLE, GROUP,
        (
            product(id=MONTH, plan="monthly", includedCredits=8, policyVersion=1),
            product(id=YEAR, plan="annual", includedCredits=8, policyVersion=1),
            product(id=PACK, plan="credits", includedCredits=12, policyVersion=1),
        ),
        terms_url="https://example.com/terms", privacy_url="https://example.com/privacy",
        selling=True, packs_selling=True,
    )
    return commerce.CommerceService(config, FixtureVerifier())


def account(db, *, session=False):
    identifier = uuid4()
    db.execute("INSERT INTO accounts (id, status) VALUES (%s, 'active')", (identifier,))
    with db.transaction():
        identity.lock_active_account(db, identifier)
        token = commerce.obtain_token(db, "sandbox", identifier)
    if not session:
        return identifier, token
    return new_session(db, identifier), token


def new_session(db, identifier):
    family = uuid4()
    authenticated = datetime.now(UTC)
    expires = authenticated + timedelta(hours=1)
    db.execute(
        """INSERT INTO sessions (id, account_id, auth_epoch, authenticated_at, expires_at)
           VALUES (%s, %s, 1, %s, %s)""",
        (family, identifier, authenticated, expires),
    )
    return identity.Session(identifier, 1, family, authenticated, 1, expires)


def fact(token, purchased, expires=None, *, product=MONTH, transaction_id=None, original=None, signed=None):
    txn = transaction_id or str(uuid4().int)
    return VerifiedTransaction(
        transaction_id=txn, original_transaction_id=original or txn, product_id=product, bundle_id=BUNDLE,
        environment="sandbox", account_token=token, purchased_at=purchased, expires_at=expires,
        signed_at=signed or purchased, revocation_at=None, upgraded=False, purchased=True, quantity=1,
        apple_type="Consumable" if product == PACK else "Auto-Renewable Subscription",
        subscription_group=None if product == PACK else GROUP,
    )


def event(transaction, *, source="client", notification_type=None, at=None, renewal=None):
    return VerifiedEvent(
        transaction=transaction, source=source, renewal=renewal, notification_type=notification_type,
        notification_id=uuid4() if source == "notification" else None, notification_signed_at=at,
    )


def apply(db, service, observation, at, owner=None):
    with db.transaction():
        if owner is not None:
            identity.lock_active_account(db, owner)
        return commerce.apply_event(db, service.catalog, observation, at, expected_account=owner)


def grants(db, owner):
    return db.execute(
        """SELECT * FROM usage_grants WHERE account_id = %s ORDER BY valid_from, id""", (owner,)
    ).fetchall()


def reserve(db, owner, units, now):
    job = {"id": uuid4(), "account_id": owner, "environment": "sandbox", "service_kind": "textAssessment", "units": units}
    params = {
        **job, "consent": uuid4(), "input": uuid4(), "attempt": uuid4(), "now": now,
        "ends": now + timedelta(hours=1),
    }
    with db.transaction():
        identity.lock_active_account(db, owner)
        db.execute(
            """INSERT INTO assessment_consents
               (id, account_id, environment, idempotency_key, request_fingerprint, attempt_id, task_kind,
                input_hash, policy_version, routing_fingerprint, recipient_id, purpose, fields, media_ids, granted_at, expires_at)
               VALUES (%(consent)s, %(account_id)s, 'sandbox', %(consent)s::text, 'digest', %(attempt)s, 'writing',
                       'hash', 1, 'routing', 'fixture', 'fixture', '[]', '[]', %(now)s, %(ends)s)""", params,
        )
        db.execute(
            """INSERT INTO assessment_inputs
               (id, account_id, environment, consent_id, idempotency_key, request_fingerprint, attempt_id,
                task_kind, input_hash, policy_version, content_id, content_version, prompt, response_text, created_at, expires_at)
               VALUES (%(input)s, %(account_id)s, 'sandbox', %(consent)s, %(input)s::text, 'digest', %(attempt)s,
                       'writing', 'hash', 1, 'topic', 1, 'Question', 'Answer', %(now)s, %(ends)s)""", params,
        )
        db.execute(
            """INSERT INTO assessment_jobs
               (id, account_id, environment, idempotency_key, request_fingerprint, input_id, consent_id, attempt_id,
                input_hash, task_kind, service_kind, units, policy_version, content_version, rubric_version, prompt_version,
                routing_fingerprint, recipient_id, provider_model, execution_state, metering_state, created_at, updated_at,
                queue_deadline)
               VALUES (%(id)s, %(account_id)s, 'sandbox', %(id)s::text, 'digest', %(input)s, %(consent)s, %(attempt)s,
                       'hash', 'writing', 'textAssessment', %(units)s, 1, 1, 1, 1, 'routing', 'fixture', 'fixture',
                       'queued', 'reserved', %(now)s, %(now)s, %(ends)s)""", params,
        )
        usage.reserve_credits(db, job, now)
    return job


def consume(db, owner, units, now):
    job = reserve(db, owner, units, now)
    with db.transaction():
        identity.lock_active_account(db, owner)
        usage.finalize_reservations(db, job, "settled", now)
        db.execute(
            "UPDATE assessment_jobs SET execution_state = 'succeeded', metering_state = 'settled' WHERE id = %s", (job["id"],)
        )


def app_client(db, service, sessions, *, sales=True):
    settings = Settings(
        os.environ["MOLA_TEST_DATABASE_URL"], Path("/tmp/mola-commerce-media-tests"),
        identity_enabled=True, assessment_enabled=True, commerce_enabled=sales, packs_enabled=True,
    )
    app = create_app(settings)

    def fixture_session(authorization: str = ""):
        return sessions[int(authorization or 0)]

    app.dependency_overrides[get_db] = lambda: db
    app.dependency_overrides[commerce.get_commerce] = lambda: service
    app.dependency_overrides[identity.require_session] = fixture_session
    return TestClient(app)


def test_annual_anchor_comes_from_original_month_and_clips_paid_end():
    start = datetime(2026, 1, 31, 19, 7, tzinfo=UTC)
    assert commerce.anniversary(start, 1) == datetime(2026, 2, 28, 19, 7, tzinfo=UTC)
    assert commerce.anniversary(start, 2) == datetime(2026, 3, 31, 19, 7, tzinfo=UTC)
    end = datetime(2026, 4, 10, 19, 7, tzinfo=UTC)
    assert commerce.service_window(start, end, "annual", datetime(2026, 4, 7, tzinfo=UTC)) == (
        datetime(2026, 3, 31, 19, 7, tzinfo=UTC), end,
    )


def test_apple_verifier_rejects_unsigned_transaction_and_notification():
    import jwt

    key = ec.generate_private_key(ec.SECP256R1()).private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption(),
    )
    verifier = AppleStoreVerifier(AppleStoreCredentials("sandbox", BUNDLE, None, (), key, "key", str(uuid4())))
    unsigned = jwt.encode({"bundleId": BUNDLE, "environment": "Sandbox"}, key="", algorithm="none")
    for call in (verifier.transaction, verifier.notification):
        with pytest.raises(APIError) as failure:
            call(unsigned)
        assert failure.value.code == "APPLE_SIGNED_DATA_INVALID"


@pytest.mark.parametrize("configuration", (
    "valid", "damaged_root", "non_ca_certificate", "missing_ca_key_usage", "wrong_key_curve",
))
def test_staging_catalog_requires_usable_apple_verification_configuration(tmp_path, monkeypatch, configuration):
    now = datetime.now(UTC)
    root_key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Mola Test CA")])
    builder = (
        x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(root_key.public_key())
        .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(days=1))
        .not_valid_after(now + timedelta(days=1))
        .add_extension(x509.BasicConstraints(ca=configuration != "non_ca_certificate", path_length=None), critical=True)
    )
    if configuration != "missing_ca_key_usage":
        builder = builder.add_extension(x509.KeyUsage(
            digital_signature=False, content_commitment=False, key_encipherment=False, data_encipherment=False,
            key_agreement=False, key_cert_sign=True, crl_sign=True, encipher_only=False, decipher_only=False,
        ), critical=True)
    root = builder.sign(root_key, hashes.SHA256())
    root_file = tmp_path / "store-root.cer"
    root_file.write_bytes(root.public_bytes(serialization.Encoding.DER))
    root_paths = str(root_file)
    if configuration == "damaged_root":
        damaged = tmp_path / "failed-certificate-download.cer"
        damaged.write_bytes(b"<html>Certificate unavailable</html>")
        root_paths += f",{damaged}"

    curve = ec.SECP384R1() if configuration == "wrong_key_curve" else ec.SECP256R1()
    signing_key = ec.generate_private_key(curve)
    signing_file = tmp_path / "store-signing-key.p8"
    signing_file.write_bytes(signing_key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption(),
    ))
    settings = Settings(
        database_url="postgresql://unused", media_root=tmp_path, environment="staging", identity_enabled=True,
        assessment_enabled=True, commerce_enabled=True, packs_enabled=True,
    )
    values = {
        "MOLA_COMMERCE_PRODUCTS": json.dumps([
            {"id": product, "plan": plan, "includedCredits": units, "policyVersion": 1}
            for product, plan, units in ((MONTH, "monthly", 8), (YEAR, "annual", 8), (PACK, "credits", 12))
        ]),
        "MOLA_COMMERCE_SUBSCRIPTION_GROUP": GROUP,
        "MOLA_COMMERCE_TERMS_URL": "https://example.com/terms",
        "MOLA_COMMERCE_PRIVACY_URL": "https://example.com/privacy",
        "MOLA_ASSESSMENT_PROVIDER": "fixture",
        "MOLA_APP_STORE_ROOT_CERTIFICATES": root_paths,
        "MOLA_APP_STORE_KEY_FILE": str(signing_file),
        "MOLA_APP_STORE_KEY_ID": "TESTKEY123",
        "MOLA_APP_STORE_ISSUER_ID": str(uuid4()),
    }
    for key, value in values.items():
        monkeypatch.setenv(key, value)
    with TestClient(create_app(settings)) as client:
        response = client.get("/v1/capabilities")
    assert response.status_code == 200
    assert response.json()["environment"] == "staging"
    assert response.json()["commerce"] is (configuration == "valid")
    assert response.json()["packs"] is (configuration == "valid")

    if configuration == "valid":
        with TestClient(create_app(replace(settings, commerce_enabled=False))) as client:
            paused = client.get("/v1/capabilities").json()
        assert paused["commerce"] is True and paused["packs"] is False


def test_apple_subscription_history_uses_verified_v2_pages_and_reports_invalid_revision(monkeypatch):
    from appstoreserverlibrary.api_client import APIError as StoreAPIError, APIException, GetTransactionHistoryVersion
    from appstoreserverlibrary.models.HistoryResponse import HistoryResponse
    from appstoreserverlibrary.models.InAppOwnershipType import InAppOwnershipType
    from appstoreserverlibrary.models.TransactionHistoryRequest import Order, ProductType

    now = datetime.now(UTC)
    target = fact(uuid4(), now - timedelta(days=1), now + timedelta(days=1))
    unrelated = fact(uuid4(), now - timedelta(days=1), now + timedelta(days=1))
    verifier = object.__new__(AppleStoreVerifier)
    observed = []

    def verify(signed):
        observed.append(signed)
        return {"target": target, "unrelated": unrelated}[signed]

    class HistoryAPI:
        def get_transaction_history(self, original, revision, request, version):
            assert original == target.original_transaction_id
            assert version == GetTransactionHistoryVersion.V2
            assert request.sort == Order.ASCENDING and request.productTypes == [ProductType.AUTO_RENEWABLE]
            assert request.subscriptionGroupIdentifiers == [GROUP] and request.inAppOwnershipType == InAppOwnershipType.PURCHASED
            if revision == "expired-revision":
                raise APIException(400, StoreAPIError.INVALID_REQUEST_REVISION)
            assert revision == "previous-page"
            return HistoryResponse(revision="next-page", hasMore=True, signedTransactions=["target", "unrelated"])

    verifier.api = HistoryAPI()
    monkeypatch.setattr(verifier, "_verify_transaction", verify)
    page = verifier.subscription_history(target.original_transaction_id, GROUP, "previous-page")
    assert page == VerifiedHistoryPage((target,), "next-page", True)
    assert observed == ["target", "unrelated"]
    with pytest.raises(APIError) as raised:
        verifier.subscription_history(target.original_transaction_id, GROUP, "expired-revision")
    assert raised.value.code == "APPLE_HISTORY_REVISION_INVALID" and raised.value.retryable


@pytest.mark.parametrize("notification_type", ["REFUND", "REFUND_REVERSED"])
def test_apple_refund_history_uses_verified_notifications_and_checks_pagination(monkeypatch, notification_type):
    from appstoreserverlibrary.api_client import APIError as StoreAPIError, APIException
    from appstoreserverlibrary.models.NotificationHistoryResponse import NotificationHistoryResponse
    from appstoreserverlibrary.models.NotificationHistoryResponseItem import NotificationHistoryResponseItem
    from appstoreserverlibrary.models.NotificationTypeV2 import NotificationTypeV2

    end = datetime(2026, 11, 17, tzinfo=UTC)
    start = end - timedelta(days=1)
    pack = fact(uuid4(), start - timedelta(days=1), product=PACK)
    archived = event(pack, source="notification", notification_type=notification_type, at=end)
    checks = []

    class HistoryAPI:
        def get_notification_history(self, token, request):
            assert request.startDate == commerce.milliseconds(start) and request.endDate == commerce.milliseconds(end)
            assert request.notificationType == NotificationTypeV2(notification_type) and request.onlyFailures is None
            if token == "expired":
                raise APIException(400, StoreAPIError.PAGINATION_TOKEN_EXPIRED)
            return NotificationHistoryResponse(
                paginationToken="next", hasMore=True,
                notificationHistory=[NotificationHistoryResponseItem(signedPayload="archived-signature")],
            )

    def verify(signed):
        checks.append(signed)
        return archived

    verifier = object.__new__(AppleStoreVerifier)
    verifier.api = HistoryAPI()
    monkeypatch.setattr(verifier, "notification", verify)
    assert verifier.refund_history(notification_type, start, end, None) == VerifiedRefundHistoryPage((archived,), "next")
    assert checks == ["archived-signature"]
    with pytest.raises(APIError) as repeated:
        verifier.refund_history(notification_type, start, end, "next")
    assert repeated.value.code == "APPLE_RECONCILE_PENDING"
    with pytest.raises(APIError) as expired:
        verifier.refund_history(notification_type, start, end, "expired")
    assert expired.value.code == "APPLE_NOTIFICATION_PAGE_INVALID" and expired.value.retryable
    other_type = "REFUND_REVERSED" if notification_type == "REFUND" else "REFUND"
    monkeypatch.setattr(verifier, "notification", lambda _: archived.model_copy(update={"notification_type": other_type}))
    with pytest.raises(APIError) as wrong_type:
        verifier.refund_history(notification_type, start, end, None)
    assert wrong_type.value.code == "APPLE_SIGNED_DATA_INVALID"


def test_catalog_delivery_receipt_replay_owner_environment_and_idempotency(db, service, monkeypatch):
    monkeypatch.setenv("MOLA_ASSESSMENT_PROVIDER", "fixture")
    member, token = account(db, session=True)
    other, _ = account(db, session=True)
    client = app_client(db, service, [member, other])
    catalog = client.get("/v1/commerce/catalog").json()
    assert catalog["enabled"] is True
    assert catalog["appAccountToken"] == str(token)
    assert all("price" not in entry for entry in catalog["products"])
    now = datetime.now(UTC)
    txn = fact(token, now - timedelta(days=1), commerce.anniversary(now, 1))
    service.verifier.events["fixture-receipt-a"] = event(txn)
    service.verifier.events["fixture-receipt-b"] = event(txn.model_copy(update={"environment": "production"}))
    arguments = {"json": {"signedTransaction": "fixture-receipt-a"}, "headers": {"Idempotency-Key": "same-request"}}
    first = client.post("/v1/commerce/transactions", **arguments)
    assert first.status_code == 200, first.text
    assert client.post("/v1/commerce/transactions", **arguments).json() == first.json()
    assert client.get("/v1/entitlements").json()["status"] == "active"

    attempted = client.post("/v1/commerce/transactions?authorization=1", **arguments)
    assert attempted.status_code == 409
    assert attempted.json()["code"] == "APPLE_PURCHASE_OWNER_MISMATCH"
    arguments["json"]["signedTransaction"] = "fixture-receipt-b"
    assert client.post("/v1/commerce/transactions", **arguments).json()["code"] == "IDEMPOTENCY_CONFLICT"
    arguments["headers"]["Idempotency-Key"] = "different-request"
    assert client.post("/v1/commerce/transactions", **arguments).json()["code"] == "APPLE_TRANSACTION_DOMAIN_MISMATCH"
    assert len(grants(db, member.account_id)) == 1
    assert not grants(db, other.account_id)


def test_pack_reply_lost_after_commit_restores_original_balance_in_new_session(db, service):
    buyer, token = account(db, session=True)
    peer = new_session(db, buyer.account_id)
    client = app_client(db, service, [buyer, peer], sales=False)
    now = datetime.now(UTC)
    transaction = fact(token, now - timedelta(minutes=1), product=PACK)
    signed = "isolated-verified-pack"
    service.verifier.events[signed] = event(transaction)
    interrupted = False

    @client.app.middleware("http")
    async def lose_committed_response(request, call_next):
        nonlocal interrupted
        response = await call_next(request)
        if request.url.path == "/v1/commerce/transactions" and not interrupted:
            assert response.status_code == 200
            interrupted = True
            return JSONResponse({"code": "SERVICE_UNAVAILABLE", "retryable": True}, status_code=503)
        return response

    submission = {"json": {"signedTransaction": signed}, "headers": {"Idempotency-Key": "lost-pack-receipt"}}
    assert buyer.session_id != peer.session_id
    assert client.post("/v1/commerce/transactions", **submission).status_code == 503
    original = grants(db, buyer.account_id)[0]
    consume(db, buyer.account_id, 4, now)
    expected = db.execute(
        "SELECT delivery_receipt FROM commerce_transactions WHERE transaction_id = %s", (transaction.transaction_id,),
    ).fetchone()["delivery_receipt"]
    # The original committed request can be resumed during a verification outage.
    del service.verifier.events[signed]
    restored = client.post("/v1/commerce/transactions?authorization=1", **submission)
    assert restored.status_code == 200 and restored.json()["committed"]
    assert restored.json()["deliveryReceipt"] == str(expected)
    balance = client.get("/v1/usage?authorization=1").json()
    assert (balance["available"], balance["reserved"], balance["used"]) == (8, 0, 4)
    final = grants(db, buyer.account_id)
    assert len(final) == 1 and final[0]["id"] == original["id"] and final[0]["expires_at"] is None


def test_sales_require_served_assessment_and_paused_store_honors_existing_orders(db, service, monkeypatch):
    member, token = account(db, session=True)
    client = app_client(db, service, [member], sales=False)
    monkeypatch.setenv("MOLA_ASSESSMENT_PROVIDER", "fixture")
    paused = client.get("/v1/commerce/catalog").json()
    assert paused["appAccountToken"] == str(token) and paused["environment"] == "sandbox"
    assert not paused["enabled"] and not paused["products"]
    assert client.get("/v1/capabilities").json()["commerce"] is True
    assert client.get("/v1/capabilities").json()["packs"] is False

    now = datetime.now(UTC)
    original = fact(token, now - timedelta(days=1), commerce.anniversary(now, 1))
    service.verifier.events["fixture-paused-purchase"] = event(original)
    settled = client.post("/v1/commerce/transactions", json={"signedTransaction": "fixture-paused-purchase"},
                          headers={"Idempotency-Key": "previously-authorized"})
    assert settled.status_code == 200 and settled.json()["committed"]
    assert client.get("/v1/entitlements").json()["status"] == "active"

    client = app_client(db, service, [member])
    monkeypatch.delenv("MOLA_ASSESSMENT_PROVIDER")
    assert client.get("/v1/commerce/catalog").json()["enabled"] is False
    assert client.get("/v1/capabilities").json()["assessment"] is False
    assert client.get("/v1/entitlements").json()["status"] == "active"


def test_annual_periods_and_overlap_do_not_double_issue(db, service):
    owner, token = account(db)
    start = datetime(2026, 1, 31, 20, tzinfo=UTC)
    annual = fact(token, start, commerce.anniversary(start, 12), product=YEAR)
    apply(db, service, event(annual), start, owner)
    assert commerce.process_due_period(db, service, commerce.anniversary(start, 1))
    assert commerce.process_due_period(db, service, commerce.anniversary(start, 2))
    assert [g["valid_from"] for g in grants(db, owner)] == [commerce.anniversary(start, index) for index in range(3)]
    overlap = start + timedelta(days=65)
    consume(db, owner, 4, overlap - timedelta(days=1))
    original = grants(db, owner)[-1]
    monthly = fact(token, overlap, commerce.anniversary(overlap, 1), original=annual.original_transaction_id)
    apply(db, service, event(monthly), overlap, owner)
    during_overlap = grants(db, owner)
    assert len(during_overlap) == 3 and during_overlap[-1]["id"] == original["id"]
    assert during_overlap[-1]["settled"] == 4
    boundary = commerce.anniversary(start, 3)
    assert commerce.process_due_period(db, service, boundary)
    apply(db, service, event(monthly, source="reconcile"), boundary, owner)
    after = grants(db, owner)
    assert len(after) == 4 and after[-1]["valid_from"] == boundary
    assert after[-1]["units"] == 8 and after[-1]["settled"] == 0


def test_concurrent_transactions_only_deliver_one_grant(db, service):
    owner, token = account(db)
    now = datetime.now(UTC)
    event_to_deliver = event(fact(token, now - timedelta(seconds=1), product=PACK))
    schema = db.execute("SELECT current_schema() AS own_schema").fetchone()["own_schema"]

    def parallel_delivery(_):
        with psycopg.connect(os.environ["MOLA_TEST_DATABASE_URL"], row_factory=dict_row, autocommit=True) as other:
            other.execute(sql.SQL("SET search_path TO {}").format(sql.Identifier(schema)))
            return apply(other, service, event_to_deliver, now, owner)

    with ThreadPoolExecutor(max_workers=4) as executor:
        receipts = list(executor.map(parallel_delivery, range(4)))
    assert len({receipt["deliveryReceipt"] for receipt in receipts}) == 1
    assert len(grants(db, owner)) == 1


def test_expiry_extension_reuses_original_grant_and_keeps_settlement(db, service):
    owner, token = account(db)
    start = datetime(2026, 1, 31, 20, tzinfo=UTC)
    end = commerce.anniversary(start, 1)
    txn = fact(token, start, end)
    apply(db, service, event(txn), start, owner)
    consume(db, owner, 3, start)
    original = grants(db, owner)[0]
    new_end = end + timedelta(days=4)
    extended = txn.model_copy(update={"expires_at": new_end, "signed_at": start + timedelta(days=12)})
    apply(db, service, event(extended, source="reconcile"), start + timedelta(days=12), owner)
    assert len(grants(db, owner)) == 1
    after = grants(db, owner)[0]
    assert after["id"] == original["id"] and after["settled"] == 3 and after["expires_at"] == new_end
    assert not commerce.process_due_period(db, service, end)


def test_notification_refund_reversal_replay_and_deleted_account(db, service):
    owner, token = account(db, session=True)
    client = app_client(db, service, [owner])
    now = datetime.now(UTC)
    txn = fact(token, now - timedelta(days=3), product=PACK)
    apply(db, service, event(txn), now, owner.account_id)
    consume(db, owner.account_id, 4, now)
    reversed_first = event(txn, source="notification", notification_type="REFUND_REVERSED", at=now - timedelta(hours=1))
    older_refund = event(txn, source="notification", notification_type="REFUND", at=now - timedelta(hours=2))
    current_refund = event(txn, source="notification", notification_type="REFUND", at=now)
    service.verifier.inbox = {
        "signed-fixture-reversed": reversed_first, "signed-fixture-older": older_refund, "signed-fixture-refund": current_refund
    }
    for name in service.verifier.inbox:
        for _ in range(2):
            assert client.post("/v1/webhooks/app-store", json={"signedPayload": name}).status_code == 202
        assert commerce.process_notification(db, service, now + timedelta(seconds=1))
    assert not commerce.process_notification(db, service, now + timedelta(seconds=1))
    revoked = grants(db, owner.account_id)[0]
    assert revoked["expires_at"] is None and revoked["settled"] == 4 and revoked["revoked_units"] == 8

    reversal = event(txn, source="notification", notification_type="REFUND_REVERSED", at=now + timedelta(seconds=2))
    apply(db, service, reversal, now + timedelta(seconds=2))
    restored = grants(db, owner.account_id)[0]
    assert restored["id"] == revoked["id"] and restored["settled"] == 4 and restored["revoked_units"] == 0
    ledger = usage.usage_summary(db, owner.account_id, "sandbox", as_of=now + timedelta(seconds=2))
    assert ledger["available"] == 8

    db.execute("UPDATE accounts SET status = 'deleted', deleted_at = %s WHERE id = %s", (now, owner.account_id))
    fresh = fact(token, now, product=PACK)
    applied = apply(db, service, event(fresh, source="notification"), now + timedelta(seconds=2))
    assert applied["committed"]
    assert len(grants(db, owner.account_id)) == 1


def test_missed_refund_reversals_resume_history_and_restore_original_pack_and_plus_grants(db, service):
    owner, token = account(db, session=True)
    now = datetime.now(UTC).replace(microsecond=0)
    pack = fact(token, now - timedelta(days=2), product=PACK)
    plus = fact(token, now - timedelta(days=1), now + timedelta(days=10))
    apply(db, service, event(pack), now - timedelta(days=2), owner.account_id)
    consume(db, owner.account_id, 4, now - timedelta(days=2) + timedelta(minutes=1))
    apply(db, service, event(plus), now - timedelta(days=1), owner.account_id)
    original_grants = {row["id"] for row in grants(db, owner.account_id)}

    def notification(transaction, kind, at):
        return event(transaction, source="notification", notification_type=kind, at=at)

    for txn in (pack, plus):
        apply(db, service, notification(txn, "REFUND", now - timedelta(hours=2)), now)
    assert usage.usage_summary(db, owner.account_id, "sandbox", as_of=now)["available"] == 0

    pack_reversal = notification(pack, "REFUND_REVERSED", now - timedelta(hours=1))
    plus_reversal = notification(plus, "REFUND_REVERSED", now - timedelta(minutes=20))
    kind = "REFUND_REVERSED"
    old_page = VerifiedRefundHistoryPage((pack_reversal,), "page-2")
    service.verifier.refund_pages[kind, None] = old_page
    assert commerce.process_refund_history(db, service, now)
    assert service.verifier.refund_calls[0][0] == "REFUND"
    assert commerce.process_refund_history(db, service, now)
    assert service.verifier.refund_calls[1][0] == kind
    _, window_start, window_end, _ = service.verifier.refund_calls[1]
    assert commerce.process_notification(db, service, now)
    assert usage.usage_summary(db, owner.account_id, "sandbox", as_of=now)["available"] == 8

    restarted = commerce.CommerceService(service.catalog, FixtureVerifier())
    restarted.verifier.refund_pages[kind, "page-2"] = APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
    assert commerce.process_refund_history(db, restarted, now + timedelta(minutes=1))
    assert not commerce.process_refund_history(db, restarted, now + timedelta(minutes=10))
    assert restarted.verifier.refund_calls == [(kind, window_start, window_end, "page-2")]

    restarted.verifier.refund_pages[kind, "page-2"] = APIError(503, "APPLE_NOTIFICATION_PAGE_INVALID", retryable=True)
    assert commerce.process_refund_history(db, restarted, now + timedelta(minutes=16))
    restarted.verifier.refund_pages[kind, None] = old_page
    assert commerce.process_refund_history(db, restarted, now + timedelta(minutes=31))
    assert not commerce.process_notification(db, service, now + timedelta(minutes=31))
    restarted.verifier.refund_pages[kind, "page-2"] = VerifiedRefundHistoryPage((plus_reversal,), None)
    assert commerce.process_refund_history(db, restarted, now + timedelta(minutes=32))
    assert restarted.verifier.refund_calls[1:] == [
        (kind, window_start, window_end, "page-2"), (kind, window_start, window_end, None),
        (kind, window_start, window_end, "page-2"),
    ]
    assert commerce.run_commerce_once(db, restarted, now + timedelta(minutes=32))
    state = db.execute(
        "SELECT * FROM commerce_refund_recovery WHERE environment='sandbox' AND notification_type=%s", (kind,),
    ).fetchone()
    assert state["checked_through"] == window_end and state["pagination_token"] is None and state["last_error"] is None
    assert state["next_poll_at"] == now + timedelta(minutes=92)

    sessions = [owner, new_session(db, owner.account_id)]
    client = app_client(db, service, sessions)
    service.verifier.inbox["duplicate-live-reversal"] = pack_reversal
    assert client.post("/v1/webhooks/app-store", json={"signedPayload": "duplicate-live-reversal"}).status_code == 202
    for index in range(len(sessions)):
        session = {"authorization": str(index)}
        restored = client.get("/v1/usage", params=session).json()
        assert restored["available"] == 16 and restored["used"] == 4
        assert client.get("/v1/entitlements", params=session).json()["status"] == "active"
    restored_grants = grants(db, owner.account_id)
    assert {row["id"] for row in restored_grants} == original_grants
    assert all(row["revoked_units"] == 0 for row in restored_grants)
    assert db.execute("SELECT count(*) AS n FROM commerce_notification_inbox").fetchone()["n"] == 2


def test_missed_pack_refund_is_recovered_while_sales_are_paused(db, service):
    owner, token = account(db, session=True)
    now = datetime.now(UTC).replace(microsecond=0)
    refunded_pack = fact(token, now - timedelta(days=3), product=PACK)
    reinstated_pack = fact(token, now - timedelta(days=2), product=PACK)
    plus = fact(token, now - timedelta(days=1), now + timedelta(days=10))
    apply(db, service, event(refunded_pack), refunded_pack.purchased_at, owner.account_id)
    consume(db, owner.account_id, 4, refunded_pack.purchased_at + timedelta(minutes=1))
    for transaction in (reinstated_pack, plus):
        apply(db, service, event(transaction), transaction.purchased_at, owner.account_id)
    initial = grants(db, owner.account_id)
    assert usage.usage_summary(db, owner.account_id, "sandbox", as_of=now)["available"] == 28

    refund_at = now - timedelta(hours=2)
    refund = event(refunded_pack.model_copy(update={"revocation_at": refund_at, "signed_at": refund_at}),
                   source="notification", notification_type="REFUND", at=refund_at)
    older_refund = refund.model_copy(update={
        "transaction": reinstated_pack.model_copy(update={"revocation_at": refund_at, "signed_at": refund_at}),
        "notification_id": uuid4(),
    })
    reversal = event(reinstated_pack, source="notification", notification_type="REFUND_REVERSED",
                     at=now - timedelta(hours=1))
    paused = commerce.CommerceService(replace(service.catalog, selling=False, packs_selling=False), service.verifier)
    paused.verifier.refund_pages["REFUND", None] = VerifiedRefundHistoryPage((refund,), "refund-page-2")
    paused.verifier.refund_pages["REFUND_REVERSED", None] = VerifiedRefundHistoryPage((reversal,), None)
    assert commerce.run_commerce_once(db, paused, now)
    assert commerce.run_commerce_once(db, paused, now + timedelta(seconds=1))
    assert [(kind, page) for kind, _, _, page in paused.verifier.refund_calls] == [
        ("REFUND", None), ("REFUND_REVERSED", None),
    ]
    assert usage.usage_summary(db, owner.account_id, "sandbox", as_of=now)["available"] == 20

    restarted = commerce.CommerceService(paused.catalog, FixtureVerifier())
    restarted.verifier.refund_pages["REFUND", "refund-page-2"] = VerifiedRefundHistoryPage((older_refund,), None)
    assert commerce.run_commerce_once(db, restarted, now + timedelta(seconds=2))
    assert restarted.verifier.refund_calls == [("REFUND", *paused.verifier.refund_calls[0][1:3], "refund-page-2")]
    assert commerce.run_commerce_once(db, restarted, now + timedelta(seconds=3))

    client = app_client(db, restarted, [owner, new_session(db, owner.account_id)], sales=False)
    restarted.verifier.inbox["late-live-refund"] = refund
    assert client.post("/v1/webhooks/app-store", json={"signedPayload": "late-live-refund"}).status_code == 202
    assert not commerce.process_notification(db, restarted, now + timedelta(seconds=4))
    for index in (0, 1):
        session = {"authorization": str(index)}
        balance = client.get("/v1/usage", params=session).json()
        assert (balance["available"], balance["used"]) == (20, 4)
        assert client.get("/v1/entitlements", params=session).json()["status"] == "active"

    updated = grants(db, owner.account_id)
    assert [row["id"] for row in updated] == [row["id"] for row in initial]
    assert [(row["settled"], row["revoked_units"]) for row in updated] == [(4, 8), (0, 0), (0, 0)]
    observations = db.execute("SELECT status FROM commerce_notification_inbox").fetchall()
    assert observations == [{"status": "processed"}] * 3


def test_pack_refund_releases_original_reservations_across_sources_without_clearing_subscription(db, service):
    owner, token = account(db)
    now = datetime.now(UTC)
    start = now - timedelta(days=1)
    monthly = fact(token, start, now + timedelta(days=10))
    pack = fact(token, start, product=PACK)
    apply(db, service, event(monthly), now, owner)
    apply(db, service, event(pack), now, owner)
    job = reserve(db, owner, 10, now)
    refund = event(pack, source="notification", notification_type="REFUND", at=now + timedelta(seconds=1))
    apply(db, service, refund, now + timedelta(seconds=1))
    job_state = db.execute("SELECT execution_state, metering_state FROM assessment_jobs WHERE id = %s", (job["id"],)).fetchone()
    assert job_state == {"execution_state": "cancelled", "metering_state": "released"}
    assert usage.usage_summary(db, owner, "sandbox", as_of=now + timedelta(seconds=2))["available"] == 8
    reversal = event(pack, source="notification", notification_type="REFUND_REVERSED", at=now + timedelta(seconds=2))
    apply(db, service, reversal, now + timedelta(seconds=2))
    assert usage.usage_summary(db, owner, "sandbox", as_of=monthly.expires_at + timedelta(days=1))["available"] == 12
    assert db.execute("SELECT execution_state FROM assessment_jobs WHERE id = %s", (job["id"],)).fetchone() == {
        "execution_state": "cancelled",
    }


def test_credit_ledger_pages_trace_each_pack_and_use_the_same_account_on_a_new_session(db, service):
    buyer, token = account(db, session=True)
    peer = new_session(db, buyer.account_id)
    outsider, _ = account(db, session=True)
    client = app_client(db, service, [buyer, peer, outsider], sales=False)
    now = datetime.now(UTC)
    first = fact(token, now - timedelta(days=2), product=PACK, transaction_id="4700000011223344")
    other = fact(token, now - timedelta(days=1), product=PACK, transaction_id="4700000099887766")
    apply(db, service, event(first), now, buyer.account_id)
    consume(db, buyer.account_id, 4, now)
    apply(db, service, event(other), now, buyer.account_id)
    apply(db, service, event(first, source="notification", notification_type="REFUND", at=now + timedelta(seconds=1)),
          now + timedelta(seconds=1))
    refunded = client.get("/v1/usage", params={"authorization": 1}).json()
    assert (refunded["available"], refunded["used"]) == (12, 4)
    apply(db, service, event(first, source="notification", notification_type="REFUND_REVERSED", at=now + timedelta(seconds=2)),
          now + timedelta(seconds=2))
    complete = client.get("/v1/usage", params={"authorization": 1}).json()
    assert (complete["available"], complete["reserved"], complete["used"]) == (20, 0, 4)
    primary = [entry for entry in complete["entries"] if entry["transactionSuffix"] == "11223344"]
    assert {entry["sourceKind"] for entry in primary} == {"purchase"}
    assert len({entry["grantID"] for entry in primary}) == 1
    assert len(primary) == 5
    assert {entry["kind"]: entry["units"] for entry in primary} == {
        "grant": 12, "reserve": 4, "settle": 4, "revoke": 8, "restore": 8,
    }
    assert [entry["kind"] for entry in complete["entries"] if entry["transactionSuffix"] == "99887766"] == ["grant"]

    first_page = client.get("/v1/usage", params={"entryLimit": 2}).json()
    cursor = first_page["nextEntryID"]
    assert cursor == first_page["entries"][-1]["entryID"]
    bad_cursor = client.get("/v1/usage", params={"authorization": 2, "beforeEntryID": cursor})
    assert bad_cursor.status_code == 409 and bad_cursor.json()["code"] == "USAGE_ENTRY_CURSOR_INVALID"
    saved_settings = client.app.state.settings
    client.app.state.settings = replace(saved_settings, environment="production")
    wrong_environment = client.get("/v1/usage", params={"beforeEntryID": cursor})
    assert wrong_environment.status_code == 409
    client.app.state.settings = saved_settings
    with db.transaction():
        identity.lock_active_account(db, buyer.account_id)
        usage.grant_credits(db, buyer.account_id, "sandbox", source_kind="starter", source_id="after-first-page",
                            units=1, valid_from=now)
    read = list(first_page["entries"])
    for _ in range(2):
        assert cursor is not None
        older = client.get("/v1/usage", params={"authorization": 1, "entryLimit": 2, "beforeEntryID": cursor}).json()
        assert older["available"] == 21
        read.extend(older["entries"])
        cursor = older["nextEntryID"]
    assert cursor is None
    assert read == complete["entries"]


def test_reconcile_uses_known_orders_updates_renewal_and_keeps_verified_access_on_failure(db, service):
    owner, token = account(db, session=True)
    now = datetime.now(UTC)
    txn = fact(token, now - timedelta(days=1), now + timedelta(days=1))
    apply(db, service, event(txn), now, owner.account_id)
    client = app_client(db, service, [owner])
    assert client.post("/v1/commerce/reconcile", json={"accountID": str(uuid4())}).status_code == 422
    submitted = client.post("/v1/commerce/reconcile")
    assert submitted.status_code == 202
    request_id = submitted.json()["reconciliationID"]
    assert client.get("/v1/commerce/reconcile").json() == {"status": "scheduled", "reconciliationID": request_id}
    assert commerce.process_reconcile(db, service, now + timedelta(seconds=1))
    assert client.get("/v1/commerce/reconcile").json() == {"status": "retrying", "reconciliationID": request_id}
    assert client.get("/v1/entitlements").json()["status"] == "active"
    assert client.get("/v1/entitlements").json()["verification"] == "temporarilyUnverified"
    assert service.verifier.lookup_calls == [(txn.original_transaction_id, "subscription")]

    auto_renew_off = VerifiedRenewal(
        original_transaction_id=txn.original_transaction_id, account_token=token,
        product_id=MONTH, signed_at=now, auto_renew=False, billing_retry=False,
    )
    chain = txn.original_transaction_id
    service.verifier.lookup[chain] = [event(txn, source="reconcile", renewal=auto_renew_off)]
    service.verifier.history[(chain, "empty-history")] = VerifiedHistoryPage((txn,), "remaining-history", True)
    assert commerce.process_reconcile(db, service, now + timedelta(minutes=16))
    assert client.get("/v1/commerce/reconcile").json()["status"] == "scheduled"
    service.verifier.history[(chain, "remaining-history")] = VerifiedHistoryPage((), "checked-history", False)
    assert commerce.process_reconcile(db, service, now + timedelta(minutes=16, seconds=1))
    assert client.get("/v1/commerce/reconcile").json() == {"status": "verified", "reconciliationID": request_id}
    current = client.get("/v1/entitlements").json()
    assert current["status"] == "active" and current["willAutoRenew"] is False
    assert current["verification"] == "verified"

    # An expired Apple revision starts a fresh history lookup without changing the verified renewal.
    service.verifier.history[(chain, "checked-history")] = APIError(503, "APPLE_HISTORY_REVISION_INVALID", retryable=True)
    check = now + timedelta(hours=13)
    assert commerce.process_reconcile(db, service, check)
    read = "SELECT history_revision, reconcile_failure FROM commerce_purchase_origins WHERE original_transaction_id = %s"
    assert db.execute(read, (chain,)).fetchone() == {"history_revision": None, "reconcile_failure": True}
    assert client.get("/v1/commerce/reconcile").json()["status"] == "verified"
    service.verifier.history[(chain, None)] = VerifiedHistoryPage((txn,), "fresh-revision", False)
    assert commerce.process_reconcile(db, service, check + timedelta(minutes=16))
    assert db.execute(read, (chain,)).fetchone() == {"history_revision": "fresh-revision", "reconcile_failure": False}
    assert len(grants(db, owner.account_id)) == 1


def test_restore_request_waits_for_an_older_worker_lease_and_is_visible_to_the_same_account(db, service, monkeypatch):
    owner, token = account(db, session=True)
    stranger, _ = account(db, session=True)
    peer = new_session(db, owner.account_id)
    now = datetime.now(UTC)
    monkeypatch.setattr(commerce, "utc_now", lambda: now)
    purchased = now - timedelta(days=2)
    pack = fact(token, purchased, product=PACK)
    apply(db, service, event(pack), purchased, owner.account_id)
    consume(db, owner.account_id, 4, purchased + timedelta(minutes=1))
    client = app_client(db, service, [owner, peer, stranger])
    path = "/v1/commerce/reconcile"
    assert client.get(path).json() == {"status": "idle"}
    submitted = []
    peer_params = {"authorization": "1"}
    service.verifier.lookup[pack.original_transaction_id] = [event(pack, source="reconcile")]
    verify = service.verifier.current

    def checkout(original, kind):
        if not submitted:
            response = client.post(path)
            assert response.status_code == 202
            submitted.append(response.json()["reconciliationID"])
            assert client.post(path, params=peer_params).json()["reconciliationID"] == submitted[0]
        return verify(original, kind)

    monkeypatch.setattr(service.verifier, "current", checkout)
    assert commerce.process_reconcile(db, service, now)
    assert client.get(path, params=peer_params).json() == {
        "status": "scheduled", "reconciliationID": submitted[0],
    }
    assert commerce.process_reconcile(db, service, now + timedelta(seconds=1))
    assert client.get(path, params=peer_params).json() == {
        "status": "verified", "reconciliationID": submitted[0],
    }
    balance = client.get("/v1/usage", params=peer_params).json()
    assert balance["available"] == 8 and balance["used"] == 4 and len(grants(db, owner.account_id)) == 1

    separate = {"authorization": "2"}
    assert client.get(path, params=separate).json() == {"status": "idle"}
    other = client.post(path, params=separate).json()["reconciliationID"]
    assert other != submitted[0]
    assert client.get(path, params=separate).json() == {"status": "noPurchases", "reconciliationID": other}


def test_history_recovers_missed_refund_on_old_renewal_across_pages_and_restarts(db, service):
    owner, token = account(db)
    start = datetime(2026, 1, 31, 20, tzinfo=UTC)
    boundary = commerce.anniversary(start, 1)
    now = boundary + timedelta(minutes=1)
    original = fact(token, start, boundary)
    apply(db, service, event(original), start, owner)
    consume(db, owner, 2, start + timedelta(minutes=1))
    job = reserve(db, owner, 3, boundary - timedelta(minutes=5))

    chain = original.original_transaction_id
    latest = fact(token, boundary, commerce.anniversary(boundary, 12), product=YEAR, original=chain)
    latest_snapshot = [event(latest, source="reconcile")]
    service.verifier.lookup[chain] = latest_snapshot
    other, other_token = account(db)
    unrelated = fact(other_token, boundary, commerce.anniversary(boundary, 1))
    apply(db, service, event(unrelated), now, other)
    refunded = original.model_copy(update={"revocation_at": now, "signed_at": now})
    other_refund = unrelated.model_copy(update={"revocation_at": now, "signed_at": now})
    history = service.verifier.history
    history[(chain, None)] = VerifiedHistoryPage((other_refund,), "first-page", True)
    history[(chain, "first-page")] = APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
    db.execute("UPDATE commerce_purchase_origins SET next_reconcile_at = %s WHERE account_id = %s",
               (now + timedelta(days=2), other))

    assert commerce.process_reconcile(db, service, now)
    before = grants(db, owner)
    assert len(before) == 2 and before[0]["reserved"] == 3
    assert commerce.process_reconcile(db, service, now + timedelta(seconds=1))
    scope = ("sandbox", chain)
    query = """SELECT history_revision, reconcile_failure, next_reconcile_at FROM commerce_purchase_origins
               WHERE environment = %s AND original_transaction_id = %s"""
    interrupted = db.execute(query, scope).fetchone()
    assert interrupted == {"history_revision": "first-page", "reconcile_failure": True,
                           "next_reconcile_at": now + timedelta(minutes=15, seconds=1)}
    assert grants(db, owner)[0]["revoked_at"] is None

    wrong_owner = latest.model_copy(update={"account_token": other_token})
    history[(chain, "first-page")] = VerifiedHistoryPage((refunded, wrong_owner), "inconsistent-page", False)
    assert commerce.process_reconcile(db, service, now + timedelta(minutes=16))
    assert grants(db, owner)[0]["reserved"] == 3
    assert db.execute(query, scope).fetchone()["history_revision"] == "first-page"

    # The old order can be reconciled even if the latest-subscription call is down.
    del service.verifier.lookup[chain]
    history[(chain, "first-page")] = VerifiedHistoryPage((refunded, refunded), "final-page", False)
    schema = db.execute("SELECT current_schema() AS schema").fetchone()["schema"]
    with psycopg.connect(os.environ["MOLA_TEST_DATABASE_URL"], row_factory=dict_row, autocommit=True) as restarted:
        restarted.execute(sql.SQL("SET search_path TO {}").format(sql.Identifier(schema)))
        assert commerce.process_reconcile(restarted, service, now + timedelta(minutes=32))
    assert [entry[2] for entry in service.verifier.history_calls] == [None, "first-page", "first-page", "first-page"]
    assert db.execute(query, scope).fetchone()["history_revision"] == "final-page"

    updated = grants(db, owner)
    assert len(updated) == 2 and [g["id"] for g in updated] == [g["id"] for g in before]
    assert (updated[0]["settled"], updated[0]["reserved"], updated[0]["revoked_units"]) == (2, 0, 6)
    assert updated[1]["revoked_at"] is None and grants(db, other)[0]["revoked_at"] is None
    assert commerce.active_transaction(db, service.catalog, owner, now)["transaction_id"] == latest.transaction_id
    assert usage.usage_summary(db, owner, "sandbox", as_of=now + timedelta(minutes=32))["available"] == 8
    status = db.execute("SELECT execution_state, metering_state FROM assessment_jobs WHERE id = %s",
                        (job["id"],)).fetchone()
    assert status == {"execution_state": "cancelled", "metering_state": "released"}
    revoked_entries = db.execute("SELECT count(*) AS n FROM usage_entries WHERE grant_id = %s AND kind = 'revoke'",
                                 (updated[0]["id"],)).fetchone()
    assert revoked_entries["n"] == 1

    # The next signed observation removes the revocation. A replay of its old revocation cannot undo it.
    reversed_at = now + timedelta(hours=13)
    service.verifier.lookup[chain] = latest_snapshot
    restored = original.model_copy(update={"signed_at": reversed_at})
    history[(chain, "final-page")] = VerifiedHistoryPage((restored,), "restored-page", False)
    assert commerce.process_reconcile(db, service, reversed_at)
    stale = refunded.model_copy(update={"signed_at": reversed_at + timedelta(hours=13)})
    history[(chain, "restored-page")] = VerifiedHistoryPage((stale,), "latest-page", False)
    assert commerce.process_reconcile(db, service, stale.signed_at)
    recovered = db.execute("SELECT state, state_revision, last_reversal_at FROM commerce_transactions WHERE transaction_id = %s",
                           (original.transaction_id,)).fetchone()
    assert recovered == {"state": "purchased", "state_revision": 3, "last_reversal_at": reversed_at}
    assert len(grants(db, owner)) == 2
    live = usage.usage_summary(db, owner, "sandbox", as_of=stale.signed_at)
    assert (live["available"], live["reserved"], live["used"]) == (8, 0, 2)
