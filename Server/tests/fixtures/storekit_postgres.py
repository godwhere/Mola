"""Connect the Xcode test store to an isolated PostgreSQL commerce service."""

from hmac import compare_digest
import os

from appstoreserverlibrary.models.Environment import Environment
from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier
from fastapi import Request
from fastapi.responses import JSONResponse

from mola_server import commerce
from mola_server.api import create_app
from mola_server.commerce_apple import AppleStoreVerifier
from mola_server.config import Settings
from mola_server.database import connect
from mola_server.errors import APIError
from test_m3_m4_commerce import BUNDLE, GROUP, MONTH, PACK, YEAR, FixtureVerifier


settings = Settings.from_env()
test_key = os.environ["MOLA_LOCAL_TEST_KEY"].encode()
if settings.environment != "local" or not settings.commerce_enabled or len(test_key) < 16:
    raise RuntimeError("Use an isolated local StoreKit test service")
with connect(settings) as db:
    if db.execute("SELECT 1 FROM commerce_transactions LIMIT 1").fetchone():
        raise RuntimeError("Use a fresh commerce test database")


class XcodeTransactionDecoder:
    def __init__(self):
        self.decoder = SignedDataVerifier([], False, Environment.XCODE, BUNDLE)

    def verify_and_decode_signed_transaction(self, signed):
        decoded = self.decoder.verify_and_decode_signed_transaction(signed)
        # Xcode issues local transactions. Feed those facts into the isolated test ledger.
        decoded.environment = Environment.SANDBOX
        return decoded


class XcodeFixtureVerifier(FixtureVerifier):
    def __init__(self):
        super().__init__()
        self.transaction_adapter = object.__new__(AppleStoreVerifier)
        self.transaction_adapter.verifier = XcodeTransactionDecoder()

    def transaction(self, signed):
        event = self.transaction_adapter.transaction(signed)
        self.lookup[event.transaction.original_transaction_id] = [event.model_copy(update={"source": "reconcile"})]
        return event


service = commerce.CommerceService(
    commerce.CommerceCatalog(
        "sandbox", BUNDLE, GROUP,
        (
            commerce.CatalogProduct(id=MONTH, plan="monthly", includedCredits=8, policyVersion=1),
            commerce.CatalogProduct(id=YEAR, plan="annual", includedCredits=8, policyVersion=1),
            commerce.CatalogProduct(id=PACK, plan="credits", includedCredits=12, policyVersion=1),
        ),
        terms_url="https://example.com/terms", privacy_url="https://example.com/privacy",
        selling=True, packs_selling=True,
    ),
    XcodeFixtureVerifier(),
)
app = create_app(settings)
app.dependency_overrides[commerce.get_commerce] = lambda: service
confirmed_delivery_keys = []


@app.middleware("http")
async def drop_first_delivery_receipt(request: Request, call_next):
    if not request.client or request.client.host != "127.0.0.1":
        return JSONResponse({"code": "FIXTURE_UNAVAILABLE"}, status_code=404)
    response = await call_next(request)
    if request.method == "POST" and request.url.path == "/v1/commerce/transactions" and response.status_code == 200:
        confirmed_delivery_keys.append(request.headers["Idempotency-Key"])
        if len(confirmed_delivery_keys) == 1:
            return JSONResponse({"code": "SERVICE_UNAVAILABLE", "retryable": True}, status_code=503)
    return response


@app.post("/fixture/finish-reconciliation")
def finish_reconciliation(request: Request):
    received_key = request.headers.get("X-Mola-Test-Key", "").encode()
    if not compare_digest(received_key, test_key):
        raise APIError(404, "FIXTURE_UNAVAILABLE")
    with connect(settings) as db:
        for _ in range(4):
            if not commerce.process_reconcile(db, service, commerce.utc_now()):
                break
    return {"deliveryKeys": confirmed_delivery_keys}
