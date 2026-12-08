from calendar import monthrange
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from functools import lru_cache
import hashlib
import json
import logging
import os
from typing import Annotated, Literal
from urllib.parse import urlsplit
from uuid import UUID, uuid4

from cryptography.exceptions import UnsupportedAlgorithm
from fastapi import APIRouter, Depends, Header, Request
from psycopg import Connection
from psycopg.types.json import Jsonb
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from . import usage
from .assessment.models import configured_policy
from .commerce_apple import (
    AppleStoreCredentials, AppleStoreVerifier, StoreVerification, VerifiedEvent, VerifiedHistoryPage, VerifiedTransaction,
)
from .config import Settings
from .database import connect, get_db
from .errors import APIError
from .identity import lock_active_account, lock_session_account, require_session

router = APIRouter()
SERVICE = "textAssessment"
SETTLED_STATES = {"refunded", "revoked", "upgraded"}
REFUND_EVENTS = {"REFUND": "refunded", "REVOKE": "revoked", "REFUND_REVERSED": "purchased"}
LOG = logging.getLogger(__name__)


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def milliseconds(value: datetime | None) -> int | None:
    return round(value.timestamp() * 1000) if value is not None else None


class CatalogProduct(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    id: str = Field(pattern=r"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,149}$")
    plan: Literal["monthly", "annual", "credits"]
    included_credits: int = Field(alias="includedCredits", ge=1, le=10_000)
    policy_version: int = Field(alias="policyVersion", ge=1, le=1_000_000)
    for_sale: bool = Field(alias="forSale", default=True)

    @property
    def kind(self) -> str:
        return "purchase" if self.plan == "credits" else "subscription"


@dataclass(frozen=True, slots=True)
class CommerceCatalog:
    environment: Literal["sandbox", "production"]
    bundle_id: str
    subscription_group: str
    products: tuple[CatalogProduct, ...]
    terms_url: str | None = None
    privacy_url: str | None = None
    selling: bool = False
    packs_selling: bool = False

    @classmethod
    def from_env(cls, settings: Settings):
        raw = os.getenv("MOLA_COMMERCE_PRODUCTS", "")
        if not raw:
            return None
        products = tuple(CatalogProduct.model_validate(item) for item in json.loads(raw))
        group = os.getenv("MOLA_COMMERCE_SUBSCRIPTION_GROUP", "")
        active = [p for p in products if p.kind == "subscription" and p.for_sale]
        if not group.isascii() or not group.isdigit() or len(group) > 150 or len({p.id for p in products}) != len(products):
            raise ValueError("Invalid Plus group or duplicate product ID")
        offers_plus_pair = (
            len(active) == 2 and {p.plan for p in active} == {"monthly", "annual"}
            and len({(p.included_credits, p.policy_version) for p in active}) == 1
        )
        terms = policy_url(os.getenv("MOLA_COMMERCE_TERMS_URL"))
        privacy = policy_url(os.getenv("MOLA_COMMERCE_PRIVACY_URL"))
        return cls(
            environment=usage.ledger_environment(settings.environment),
            bundle_id=os.getenv("MOLA_APP_STORE_BUNDLE_ID", "com.yasimola.app"),
            subscription_group=group, products=products, terms_url=terms, privacy_url=privacy,
            selling=offers_plus_pair and bool(terms and privacy),
            packs_selling=settings.packs_enabled,
        )

    def sale_products(self) -> list[dict]:
        if not self.selling:
            return []
        return [
            {**item.model_dump(by_alias=True, exclude={"for_sale"}),
             "subscriptionGroup": self.subscription_group if item.kind == "subscription" else None}
            for item in self.products if item.for_sale and (item.kind == "subscription" or self.packs_selling)
        ]


def policy_url(value: str | None) -> str | None:
    if not value:
        return None
    parsed = urlsplit(value)
    if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password:
        raise ValueError("Commerce policy URLs must use HTTPS")
    return value


@dataclass(frozen=True, slots=True)
class CommerceService:
    catalog: CommerceCatalog
    verifier: StoreVerification

    @classmethod
    def from_settings(cls, settings: Settings):
        catalog = CommerceCatalog.from_env(settings)
        if catalog is None:
            return None
        credentials = AppleStoreCredentials.from_env(catalog.environment, catalog.bundle_id)
        if credentials is None:
            return None
        return cls(catalog, AppleStoreVerifier(credentials))


@lru_cache(maxsize=8)
def cached_service(settings: Settings) -> CommerceService | None:
    try:
        return CommerceService.from_settings(settings)
    except (OSError, TypeError, ValueError, UnsupportedAlgorithm):
        LOG.warning("App Store configuration is unavailable; check the local commerce settings")
        return None


def get_commerce(request: Request) -> CommerceService | None:
    return cached_service(request.app.state.settings)


def required_commerce(service: CommerceService | None) -> CommerceService:
    if service is None:
        raise APIError(503, "COMMERCE_UNAVAILABLE", retryable=True)
    return service


def available_products(service: CommerceService | None, settings: Settings) -> list[dict]:
    if service is None or not settings.commerce_enabled or configured_policy(settings) is None:
        return []
    return service.catalog.sale_products()


class TransactionBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    signed_transaction: str = Field(alias="signedTransaction", min_length=12, max_length=65_536)


class NotificationBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    signed_payload: str = Field(alias="signedPayload", min_length=12, max_length=131_072)


class ReconcileBody(BaseModel):
    model_config = ConfigDict(extra="forbid")


@router.get("/v1/commerce/catalog")
def catalog(
    request: Request, session=Depends(require_session), db: Connection = Depends(get_db),
    service: CommerceService | None = Depends(get_commerce),
):
    if service is None:
        return {"enabled": False, "products": [], "appAccountToken": None, "environment": None,
                "termsURL": None, "privacyURL": None}
    options = available_products(service, request.app.state.settings)
    with db.transaction():
        lock_session_account(db, session)
        token = obtain_token(db, service.catalog.environment, session.account_id)
    return {"enabled": bool(options), "products": options, "appAccountToken": token,
            "environment": service.catalog.environment, "termsURL": service.catalog.terms_url,
            "privacyURL": service.catalog.privacy_url}


@router.post("/v1/commerce/transactions")
def ingest(
    body: TransactionBody,
    request_key: Annotated[str, Header(alias="Idempotency-Key", pattern=r"^[a-zA-Z0-9._:-]{1,180}$")],
    session=Depends(require_session), db: Connection = Depends(get_db),
    service: CommerceService | None = Depends(get_commerce),
):
    service = required_commerce(service)
    environment = service.catalog.environment
    digest = hashlib.sha256(body.signed_transaction.encode("utf-8")).hexdigest()
    with db.transaction():
        lock_session_account(db, session)
        previous = request_receipt(db, environment, session.account_id, request_key, digest)
        if previous is not None:
            return previous
    event = service.verifier.transaction(body.signed_transaction)
    with db.transaction():
        lock_session_account(db, session)
        if (previous := request_receipt(db, environment, session.account_id, request_key, digest)) is not None:
            return previous
        result = apply_event(db, service.catalog, event, utc_now(), expected_account=session.account_id)
        db.execute(
            """INSERT INTO commerce_transaction_requests
               (environment, account_id, request_key, request_digest, transaction_id) VALUES (%s, %s, %s, %s, %s)""",
            (environment, session.account_id, request_key, digest, result["transactionID"]),
        )
    return result


@router.get("/v1/entitlements")
def entitlements(
    session=Depends(require_session), db: Connection = Depends(get_db),
    service: CommerceService | None = Depends(get_commerce),
):
    if service is None:
        return entitlement_payload(None, "unavailable", None, None, None)
    current = utc_now()
    environment = service.catalog.environment
    with db.transaction():
        lock_session_account(db, session)
        refresh_period(db, service.catalog, session.account_id, current)
        active = active_transaction(db, service.catalog, session.account_id, current)
        last = active or db.execute(
            """SELECT t.*, o.last_verified_at, o.reconcile_failure, o.will_auto_renew, o.billing_retry
               FROM commerce_transactions t JOIN commerce_purchase_origins o USING (environment, original_transaction_id, account_id)
               WHERE t.environment = %s AND t.account_id = %s AND t.kind = 'subscription'
                 AND t.purchased_at <= %s
               ORDER BY t.purchased_at DESC, t.expires_at DESC, t.transaction_id DESC LIMIT 1""",
            (environment, session.account_id, current),
        ).fetchone()
    if last is None:
        return entitlement_payload(environment, "none", None, None, None)
    if active:
        status = "active"
    elif last["state"] in {"refunded", "revoked"}:
        status = last["state"]
    elif last["billing_retry"]:
        status = "billingRetry"
    else:
        status = "expired"
    checked = max(last["observed_at"], last["last_verified_at"] or last["observed_at"])
    verification = "temporarilyUnverified" if last["reconcile_failure"] else "verified"
    return entitlement_payload(environment, status, last, verification, checked)


def entitlement_payload(environment, status, row, verification, checked) -> dict:
    return {
        "environment": environment, "status": status,
        "verification": verification, "verifiedAt": milliseconds(checked),
        "productID": row["product_id"] if row is not None else None,
        "expiresAt": milliseconds(row["expires_at"]) if row is not None else None,
        "willAutoRenew": row["will_auto_renew"] if row is not None else None,
        "policyVersion": row["policy_version"] if row is not None else None,
    }


@router.post("/v1/commerce/reconcile", status_code=202)
def reconcile(
    _body: ReconcileBody | None = None,
    session=Depends(require_session), db: Connection = Depends(get_db),
    service: CommerceService | None = Depends(get_commerce),
):
    service = required_commerce(service)
    environment = service.catalog.environment
    now = utc_now()
    with db.transaction():
        lock_session_account(db, session)
        obtain_token(db, environment, session.account_id)
        account = db.execute(
            """SELECT reconcile_requested_at, reconcile_request_id FROM commerce_accounts
               WHERE environment = %s AND account_id = %s FOR UPDATE""",
            (environment, session.account_id),
        ).fetchone()
        request_id = account["reconcile_request_id"]
        previous = account["reconcile_requested_at"]
        if request_id is None or previous is None or previous <= now - timedelta(seconds=30):
            request_id = uuid4()
            db.execute(
                """UPDATE commerce_accounts SET reconcile_requested_at = %s, reconcile_request_id = %s
                   WHERE environment = %s AND account_id = %s""", (now, request_id, environment, session.account_id),
            )
        # An in-flight check keeps its lease. The worker schedules another pass if its request changed.
        db.execute(
            """UPDATE commerce_purchase_origins SET reconcile_request_id = %s, reconcile_result = 'pending',
                  next_reconcile_at = CASE WHEN reconcile_lease IS NULL THEN %s ELSE next_reconcile_at END
               WHERE environment = %s AND account_id = %s AND reconcile_request_id IS DISTINCT FROM %s""",
            (request_id, now, environment, session.account_id, request_id),
        )
    return {"status": "scheduled", "reconciliationID": request_id}


@router.get("/v1/commerce/reconcile")
def reconciliation_status(
    session=Depends(require_session), db: Connection = Depends(get_db),
    service: CommerceService | None = Depends(get_commerce),
):
    environment = required_commerce(service).catalog.environment
    with db.transaction():
        lock_session_account(db, session)
        account = db.execute(
            """SELECT reconcile_request_id FROM commerce_accounts WHERE environment=%s AND account_id=%s""",
            (environment, session.account_id),
        ).fetchone()
        if not account or account["reconcile_request_id"] is None:
            return {"status": "idle"}
        request_id = account["reconcile_request_id"]
        progress = db.execute(
            """SELECT count(*) AS orders, bool_or(reconcile_result='pending') AS pending,
                      bool_or(reconcile_result='retrying') AS retrying
               FROM commerce_purchase_origins WHERE environment=%s AND account_id=%s AND reconcile_request_id=%s""",
            (environment, session.account_id, request_id),
        ).fetchone()
    if not progress["orders"]:
        status = "noPurchases"
    elif progress["retrying"]:
        status = "retrying"
    elif progress["pending"]:
        status = "scheduled"
    else:
        status = "verified"
    return {"status": status, "reconciliationID": request_id}


@router.post("/v1/webhooks/app-store", status_code=202)
def receive_notification(
    body: NotificationBody, db: Connection = Depends(get_db),
    service: CommerceService | None = Depends(get_commerce),
):
    service = required_commerce(service)
    event = service.verifier.notification(body.signed_payload)
    store_notification(db, service.catalog, event, utc_now())
    return {"status": "accepted"}


def store_notification(db, config, event, now):
    if (event.notification_id is None or event.notification_signed_at is None
            or event.notification_signed_at > now + timedelta(minutes=5)):
        raise APIError(422, "APPLE_SIGNED_DATA_INVALID")
    if event.transaction is not None:
        require_domain(config, event.transaction, now)
    db.execute(
        """INSERT INTO commerce_notification_inbox (environment, notification_id, event, status, received_at, next_attempt_at)
           VALUES (%s, %s, %s, 'pending', %s, %s) ON CONFLICT DO NOTHING""",
        (config.environment, event.notification_id, Jsonb(event.model_dump(mode="json")), now, now),
    )


def obtain_token(db: Connection, environment: str, account_id: UUID) -> UUID:
    db.execute(
        """INSERT INTO commerce_accounts (environment, account_id, app_account_token)
           VALUES (%s, %s, %s) ON CONFLICT (environment, account_id) DO NOTHING""",
        (environment, account_id, uuid4()),
    )
    return db.execute(
        """SELECT app_account_token FROM commerce_accounts
           WHERE environment = %s AND account_id = %s""", (environment, account_id)
    ).fetchone()["app_account_token"]


def request_receipt(db: Connection, environment: str, account_id: UUID, key: str, digest: str) -> dict | None:
    upstream = db.execute(
        """SELECT t.*, r.request_digest FROM commerce_transaction_requests r
           JOIN commerce_transactions t USING (environment, transaction_id, account_id)
           WHERE r.environment = %s AND r.account_id = %s AND r.request_key = %s""",
        (environment, account_id, key),
    ).fetchone()
    if upstream is None:
        return None
    if upstream["request_digest"] != digest:
        raise APIError(409, "IDEMPOTENCY_CONFLICT")
    return receipt(upstream)


def receipt(row: dict) -> dict:
    return {"accountID": row["account_id"], "environment": row["environment"], "transactionID": row["transaction_id"],
            "deliveryReceipt": row["delivery_receipt"], "state": row["state"], "committed": True}


def require_domain(config: CommerceCatalog, facts: VerifiedTransaction, now: datetime) -> CatalogProduct:
    if facts.bundle_id != config.bundle_id or facts.environment != config.environment:
        raise APIError(422, "APPLE_TRANSACTION_DOMAIN_MISMATCH")
    product = next((p for p in config.products if p.id == facts.product_id), None)
    if product is None:
        raise APIError(422, "APPLE_PRODUCT_NOT_CONFIGURED")
    expected_type = "Auto-Renewable Subscription" if product.kind == "subscription" else "Consumable"
    expected_group = config.subscription_group if product.kind == "subscription" else None
    if (facts.apple_type != expected_type or facts.subscription_group != expected_group or
            not facts.purchased or facts.quantity != 1 or (facts.expires_at is not None) != (expected_group is not None) or
            (facts.expires_at is not None and facts.expires_at <= facts.purchased_at) or
            (facts.expires_at is None and (facts.upgraded or facts.original_transaction_id != facts.transaction_id)) or
            facts.signed_at > now + timedelta(minutes=5) or facts.purchased_at > now + timedelta(minutes=5) or
            (facts.revocation_at is not None and not facts.purchased_at <= facts.revocation_at <= now + timedelta(minutes=5))):
        raise APIError(422, "APPLE_TRANSACTION_TERMS_MISMATCH")
    return product


def resolve_owner(db: Connection, facts: VerifiedTransaction, source: str, expected_account: UUID | None) -> tuple[UUID, UUID]:
    parameters = (facts.environment, facts.original_transaction_id)
    origin = db.execute(
        """SELECT account_id, app_account_token FROM commerce_purchase_origins
           WHERE environment = %s AND original_transaction_id = %s""", parameters,
    ).fetchone()
    if facts.account_token is None:
        if origin is None or source == "client":
            raise APIError(409, "APPLE_PURCHASE_OWNER_UNVERIFIED")
        owner = origin
    else:
        owner = db.execute(
            """SELECT account_id, app_account_token FROM commerce_accounts
               WHERE environment = %s AND app_account_token = %s""", (facts.environment, facts.account_token),
        ).fetchone()
        if owner is None:
            raise APIError(409, "APPLE_PURCHASE_OWNER_UNVERIFIED")
    if ((expected_account is not None and owner["account_id"] != expected_account) or
            (origin is not None and origin != owner)):
        raise APIError(409, "APPLE_PURCHASE_OWNER_MISMATCH")
    return owner["account_id"], owner["app_account_token"]


def apply_event(
    db: Connection, config: CommerceCatalog, event: VerifiedEvent, now: datetime, *, expected_account: UUID | None = None,
    expected_origin: str | None = None, deliver: bool = True,
) -> dict:
    facts = event.transaction
    if facts is None or (expected_origin is not None and facts.original_transaction_id != expected_origin):
        raise APIError(422, "APPLE_SIGNED_DATA_INVALID")
    product = require_domain(config, facts, now)
    account_id, token = resolve_owner(db, facts, event.source, expected_account)
    if expected_account is None:
        deliver = active_account_for_apple(db, account_id)
    if event.renewal is not None:
        validate_renewal(config, facts, event, token, now)
    origin = ensure_origin(db, facts, product, account_id, token, now)
    if origin["account_id"] != account_id or origin["app_account_token"] != token:
        raise APIError(409, "APPLE_PURCHASE_OWNER_MISMATCH")
    key = (facts.environment, facts.transaction_id)
    previous = db.execute(
        "SELECT * FROM commerce_transactions WHERE environment = %s AND transaction_id = %s FOR UPDATE", key
    ).fetchone()
    state, observed_at, rank = observed_state(facts, event)
    if previous:
        if (previous["account_id"] != account_id or previous["original_transaction_id"] != facts.original_transaction_id or
                previous["product_id"] != facts.product_id or previous["purchased_at"] != facts.purchased_at):
            raise APIError(409, "APPLE_TRANSACTION_CONFLICT")
        previous = update_transaction(db, facts, event, previous, state, observed_at, rank)
    else:
        previous = db.execute(
            """INSERT INTO commerce_transactions
               (environment, transaction_id, original_transaction_id, account_id, product_id, kind, plan, subscription_group,
                policy_version, credit_units, purchased_at, expires_at, observed_at, observation_rank, state, state_revision,
                last_reversal_at, delivery_receipt)
               VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, 1, %s, %s)
               RETURNING *""",
            (facts.environment, facts.transaction_id, facts.original_transaction_id, account_id, product.id, product.kind,
             product.plan, facts.subscription_group, product.policy_version, product.included_credits, facts.purchased_at,
             facts.expires_at, observed_at, rank, state,
             observed_at if event.notification_type == "REFUND_REVERSED" else None, uuid4()),
        ).fetchone()
    apply_renewal(db, event, facts)
    if deliver:
        apply_credit_effects(db, previous, now)
        refresh_period(db, config, account_id, now)
    return receipt(previous)


def active_account_for_apple(db: Connection, account_id: UUID) -> bool:
    try:
        lock_active_account(db, account_id)
    except APIError as error:
        if error.code not in {"ACCOUNT_DELETED", "ACCOUNT_DELETING", "SESSION_INVALID"}:
            raise
        return False
    return True


def ensure_origin(db, facts, product, account_id, token, now):
    db.execute(
        """INSERT INTO commerce_purchase_origins
           (environment, original_transaction_id, account_id, app_account_token, kind, subscription_group,
            next_reconcile_at) VALUES (%s, %s, %s, %s, %s, %s, %s) ON CONFLICT DO NOTHING""",
        (facts.environment, facts.original_transaction_id, account_id, token, product.kind, facts.subscription_group,
         now + timedelta(hours=6)),
    )
    origin = db.execute(
        """SELECT * FROM commerce_purchase_origins
           WHERE environment = %s AND original_transaction_id = %s FOR UPDATE""", (facts.environment, facts.original_transaction_id),
    ).fetchone()
    if origin["kind"] != product.kind or origin["subscription_group"] != facts.subscription_group:
        raise APIError(409, "APPLE_TRANSACTION_CONFLICT")
    return origin


def observed_state(facts: VerifiedTransaction, event: VerifiedEvent) -> tuple[str, datetime, int]:
    if event.notification_type in REFUND_EVENTS and event.notification_signed_at is not None:
        state = REFUND_EVENTS[event.notification_type]
        return state, event.notification_signed_at, 4 if event.notification_type == "REFUND_REVERSED" else 3
    state = "revoked" if facts.revocation_at is not None else ("upgraded" if facts.upgraded else "purchased")
    return state, facts.signed_at, 2 if state in SETTLED_STATES else 1


def update_transaction(db, facts, event, previous, state, observed_at, rank):
    if (observed_at, rank) <= (previous["observed_at"], previous["observation_rank"]):
        return previous
    explicit_reversal = event.notification_type == "REFUND_REVERSED"
    prior_reversal = previous["last_reversal_at"]
    if (prior_reversal is not None and facts.revocation_at is not None and
            facts.revocation_at <= prior_reversal and event.notification_type not in {"REFUND", "REVOKE"}):
        return previous
    restores_purchase = previous["state"] in {"revoked", "refunded"} and state == "purchased"
    if restores_purchase and not explicit_reversal and event.source != "reconcile":
        return previous
    revision = previous["state_revision"] + int(previous["state"] != state)
    reversal_at = observed_at if explicit_reversal or restores_purchase else prior_reversal
    return db.execute(
        """UPDATE commerce_transactions
           SET state = %s, expires_at = %s, observed_at = %s, observation_rank = %s, state_revision = %s, last_reversal_at = %s
           WHERE environment = %s AND transaction_id = %s RETURNING *""",
        (state, facts.expires_at, observed_at, rank, revision, reversal_at,
         facts.environment, facts.transaction_id),
    ).fetchone()


def validate_renewal(config, facts, event, token, now):
    renewal = event.renewal
    if (facts.original_transaction_id != renewal.original_transaction_id or
            (renewal.account_token is not None and renewal.account_token != token) or
            renewal.signed_at > now + timedelta(minutes=5) or
            not any(p.id == renewal.product_id and p.kind == "subscription" for p in config.products)):
        raise APIError(422, "APPLE_RENEWAL_DOMAIN_MISMATCH")


def apply_renewal(db, event, facts):
    renewal = event.renewal
    if renewal is None:
        return
    db.execute(
        """UPDATE commerce_purchase_origins
           SET renewal_signed_at = %s, will_auto_renew = %s, billing_retry = %s
           WHERE environment = %s AND original_transaction_id = %s
             AND (renewal_signed_at IS NULL OR renewal_signed_at < %s)""",
        (renewal.signed_at, renewal.auto_renew, renewal.billing_retry, facts.environment,
         renewal.original_transaction_id, renewal.signed_at),
    )


def apply_credit_effects(db, row, now):
    account = row["account_id"]
    env = row["environment"]
    transaction = row["transaction_id"]
    effect = f"app-store:{transaction}:{row['state_revision']}:{row['state']}"
    if row["kind"] == "purchase":
        if row["state"] == "purchased":
            usage.grant_credits(db, account, env, source_kind="purchase", source_id=transaction,
                                units=row["credit_units"], valid_from=row["purchased_at"], policy_version=row["policy_version"])
            if row["state_revision"] > 1:
                usage.restore_credits(db, account, env, source_kind="purchase", source_id=transaction, effect_key=effect)
        else:
            usage.revoke_credits(db, account, env, source_kind="purchase", source_id=transaction, effect_key=effect)
        return
    periods = db.execute(
        """SELECT * FROM commerce_service_periods WHERE environment = %s AND source_transaction_id = %s
           ORDER BY starts_at FOR UPDATE""", (env, transaction),
    ).fetchall()
    for period in periods:
        if row["state"] == "purchased":
            update_period_bound(db, row, period, now, effect)
        elif not period["closed"]:
            usage.revoke_credits(db, account, env, source_kind="subscription", source_id=str(period["id"]), effect_key=effect)
            db.execute("UPDATE commerce_service_periods SET closed = true WHERE id = %s", (period["id"],))


def update_period_bound(db, row, period, now, effect):
    account, env = row["account_id"], row["environment"]
    original_start = period["source_window_start"].astimezone(timezone.utc)
    anchor = row["purchased_at"].astimezone(timezone.utc)
    expiry = row["expires_at"]
    offset = (original_start.year - anchor.year) * 12 + original_start.month - anchor.month
    end = expiry if row["plan"] == "monthly" else min(expiry, anniversary(anchor, offset + 1))
    adjacent = db.execute(
        """SELECT min(starts_at) AS next FROM commerce_service_periods
           WHERE environment = %s AND account_id = %s AND subscription_group = %s AND service_kind = %s
             AND starts_at > %s AND starts_at < %s""",
        (env, account, row["subscription_group"], SERVICE, period["starts_at"], end),
    ).fetchone()["next"]
    if adjacent is not None:
        end = adjacent

    boundary_effect = f"{effect}:boundary:{milliseconds(row['observed_at'])}:{milliseconds(end)}"
    publishable = end > period["starts_at"]
    if publishable and end != period["ends_at"]:
        usage.change_subscription_expiry(db, account, env, source_id=str(period["id"]), expires_at=end,
                                         effect_key=boundary_effect)
        db.execute("UPDATE commerce_service_periods SET ends_at = %s WHERE id = %s", (end, period["id"]))
    if not publishable and not period["closed"]:
        usage.revoke_credits(db, account, env, source_kind="subscription", source_id=str(period["id"]),
                            effect_key=boundary_effect)
        db.execute("UPDATE commerce_service_periods SET closed = true WHERE id = %s", (period["id"],))
    elif publishable and period["closed"] and end > now:
        usage.restore_credits(db, account, env, source_kind="subscription", source_id=str(period["id"]),
                             effect_key=boundary_effect)
        db.execute("UPDATE commerce_service_periods SET closed = false WHERE id = %s", (period["id"],))


def active_transaction(db, config: CommerceCatalog, account_id: UUID, now: datetime) -> dict | None:
    return db.execute(
        """SELECT t.*, o.last_verified_at, o.reconcile_failure, o.will_auto_renew, o.billing_retry
           FROM commerce_transactions t JOIN commerce_purchase_origins o USING (environment, original_transaction_id, account_id)
           WHERE t.environment = %s AND t.account_id = %s AND t.subscription_group = %s
             AND t.state = 'purchased' AND t.purchased_at <= %s AND t.expires_at > %s
           ORDER BY t.purchased_at DESC, t.expires_at DESC, t.transaction_id DESC LIMIT 1""",
        (config.environment, account_id, config.subscription_group, now, now),
    ).fetchone()


def anniversary(anchor: datetime, offset: int) -> datetime:
    anchor = anchor.astimezone(timezone.utc)
    year, month_index = divmod(anchor.year * 12 + anchor.month - 1 + offset, 12)
    month = month_index + 1
    return anchor.replace(year=year, month=month, day=min(anchor.day, monthrange(year, month)[1]))


def service_window(start: datetime, end: datetime, plan: str, now: datetime) -> tuple[datetime, datetime] | None:
    start, end, now = (date.astimezone(timezone.utc) for date in (start, end, now))
    if not start <= now < end:
        return None
    if plan == "monthly":
        return start, end
    offset = (now.year - start.year) * 12 + now.month - start.month
    if anniversary(start, offset) > now:
        offset -= 1
    return anniversary(start, offset), min(anniversary(start, offset + 1), end)


def refresh_period(db: Connection, config: CommerceCatalog, account_id: UUID, now: datetime) -> None:
    selected = active_transaction(db, config, account_id, now)
    environment = config.environment
    next_check = None
    if selected is None:
        upcoming = db.execute(
            """SELECT min(purchased_at) AS starts FROM commerce_transactions
               WHERE environment = %s AND account_id = %s AND subscription_group = %s
                 AND state = 'purchased' AND purchased_at > %s""",
            (environment, account_id, config.subscription_group, now),
        ).fetchone()
        next_check = upcoming["starts"]
    else:
        start, end = service_window(selected["purchased_at"], selected["expires_at"], selected["plan"], now)
        source_start = start
        overlaps = db.execute(
            """SELECT starts_at, ends_at FROM commerce_service_periods
               WHERE environment = %s AND account_id = %s AND subscription_group = %s AND service_kind = %s
                 AND starts_at < %s AND ends_at > %s
               ORDER BY starts_at""", (environment, account_id, config.subscription_group, SERVICE, end, start),
        ).fetchall()
        next_check = end
        present = next((p for p in overlaps if p["starts_at"] <= now < p["ends_at"]), None)
        if present is not None:
            next_check = min(end, present["ends_at"])
        else:
            start = max([start] + [p["ends_at"] for p in overlaps if p["ends_at"] <= now])
            end = min([end] + [p["starts_at"] for p in overlaps if p["starts_at"] > now])
            next_check = end
            period_id = uuid4()
            inserted = db.execute(
                """INSERT INTO commerce_service_periods
                   (id, environment, account_id, subscription_group, service_kind, starts_at, ends_at, source_transaction_id,
                    source_window_start, policy_version, credit_units) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                   ON CONFLICT DO NOTHING RETURNING id""",
                (period_id, environment, account_id, config.subscription_group, SERVICE, start, end,
                 selected["transaction_id"], source_start, selected["policy_version"], selected["credit_units"]),
            ).fetchone()
            if inserted is not None:
                usage.grant_credits(db, account_id, environment, source_kind="subscription", source_id=str(period_id),
                                    units=selected["credit_units"], valid_from=start, expires_at=end,
                                    policy_version=selected["policy_version"])
    db.execute(
        """UPDATE commerce_accounts SET next_period_at = %s WHERE environment = %s AND account_id = %s""",
        (next_check, environment, account_id),
    )


def process_notification(db: Connection, service: CommerceService, now: datetime) -> bool:
    with db.transaction():
        row = db.execute(
            """SELECT * FROM commerce_notification_inbox
               WHERE environment = %s AND status = 'pending' AND next_attempt_at <= %s
               ORDER BY next_attempt_at, received_at LIMIT 1 FOR UPDATE SKIP LOCKED""",
            (service.catalog.environment, now),
        ).fetchone()
        if row is None:
            return False
        status = "processed"
        error_code = None
        next_attempt = now
        try:
            with db.transaction():
                event = VerifiedEvent.model_validate(row["event"])
                if event.transaction is not None:
                    apply_event(db, service.catalog, event, now)
        except ValidationError:
            status, error_code = "rejected", "APPLE_SIGNED_DATA_INVALID"
        except APIError as error:
            error_code = error.code
            if row["attempts"] < 12 and (error.retryable or error.code == "APPLE_PURCHASE_OWNER_UNVERIFIED"):
                status = "pending"
                next_attempt = now + timedelta(seconds=min(60 * 2 ** row["attempts"], 21_600))
            else:
                status = "rejected"
        db.execute(
            """UPDATE commerce_notification_inbox
               SET status = %s, error_code = %s, next_attempt_at = %s, attempts = attempts + 1, processed_at = %s
               WHERE environment = %s AND notification_id = %s""",
            (status, error_code, next_attempt, None if status == "pending" else now,
             row["environment"], row["notification_id"]),
        )
        return True


def process_due_period(db: Connection, service: CommerceService, now: datetime) -> bool:
    env = service.catalog.environment
    with db.transaction():
        owner = db.execute(
            """SELECT account_id FROM commerce_accounts WHERE environment = %s AND next_period_at <= %s
               ORDER BY next_period_at LIMIT 1""", (env, now),
        ).fetchone()
        if owner is None:
            return False
        account_id = owner["account_id"]
        if active_account_for_apple(db, account_id):
            refresh_period(db, service.catalog, account_id, now)
        else:
            db.execute(
                """UPDATE commerce_accounts SET next_period_at = NULL WHERE environment = %s AND account_id = %s""",
                (env, account_id),
            )
        return True


def apply_history_page(db, config, order, history: VerifiedHistoryPage, now, active):
    original, owner = order["original_transaction_id"], order["account_id"]
    candidates = [facts for facts in history.transactions if facts.original_transaction_id == original]
    if not candidates:
        return
    known = db.execute(
        """SELECT transaction_id FROM commerce_transactions
           WHERE environment = %s AND original_transaction_id = %s AND account_id = %s
             AND transaction_id = ANY(%s)""",
        (config.environment, original, owner, [facts.transaction_id for facts in candidates]),
    ).fetchall()
    transaction_ids = {row["transaction_id"] for row in known}
    newest_first = sorted(candidates, key=lambda item: (item.signed_at, item.revocation_at is not None or item.upgraded),
                          reverse=True)
    for facts in newest_first:
        if facts.transaction_id in transaction_ids:
            apply_event(db, config, VerifiedEvent(transaction=facts, source="reconcile"), now,
                        expected_account=owner, expected_origin=original, deliver=active)
            transaction_ids.remove(facts.transaction_id)


def process_reconcile(db: Connection, service: CommerceService, now: datetime) -> bool:
    env = service.catalog.environment
    lease = uuid4()
    with db.transaction():
        order = db.execute(
            """SELECT * FROM commerce_purchase_origins
               WHERE environment = %s AND next_reconcile_at <= %s
               ORDER BY next_reconcile_at LIMIT 1 FOR UPDATE SKIP LOCKED""", (env, now),
        ).fetchone()
        if order is None:
            return False
        original = order["original_transaction_id"]
        db.execute(
            """UPDATE commerce_purchase_origins SET reconcile_lease = %s, next_reconcile_at = %s
               WHERE environment = %s AND original_transaction_id = %s""",
            (lease, now + timedelta(minutes=2), env, original),
        )
    try:
        events = service.verifier.current(original, order["kind"])
    except APIError:
        events = []
    history = None
    history_error = None
    revision = order["history_revision"]
    if order["kind"] == "subscription":
        try:
            history = service.verifier.subscription_history(original, order["subscription_group"], revision)
        except APIError as failure:
            history_error = failure.code

    with db.transaction():
        account_id = order["account_id"]
        active = active_account_for_apple(db, account_id)
        claimed = db.execute(
            """SELECT reconcile_lease, reconcile_request_id, reconcile_result FROM commerce_purchase_origins
               WHERE environment = %s AND original_transaction_id = %s FOR UPDATE""", (env, original),
        ).fetchone()
        if claimed["reconcile_lease"] != lease:
            return True
        current_verified = bool(events)
        if events:
            try:
                with db.transaction():
                    for event in events:
                        apply_event(db, service.catalog, event, now, expected_account=account_id,
                                    expected_origin=original, deliver=active)
            except APIError:
                current_verified = False
        if history is not None:
            try:
                with db.transaction():
                    apply_history_page(db, service.catalog, order, history, now, active)
            except APIError as failure:
                history_error = failure.code
            else:
                revision = history.revision

        if history_error == "APPLE_HISTORY_REVISION_INVALID":
            revision = None
        failed = not current_verified or history_error is not None
        more_history = history is not None and history_error is None and history.has_more
        if more_history:
            next_check = now
        else:
            next_check = now + (timedelta(minutes=15) if failed else timedelta(hours=12))
        reconcile_result = claimed["reconcile_result"]
        if claimed["reconcile_request_id"] != order["reconcile_request_id"]:
            next_check = now
        elif reconcile_result in {"pending", "retrying"}:
            reconcile_result = "pending" if more_history else ("retrying" if failed else "verified")
        db.execute(
            """UPDATE commerce_purchase_origins SET reconcile_failure = %s,
                  last_verified_at = %s, next_reconcile_at = %s, history_revision = %s, reconcile_lease = NULL,
                  reconcile_result = %s
               WHERE environment = %s AND original_transaction_id = %s AND reconcile_lease = %s""",
            (failed, now if current_verified else order["last_verified_at"], next_check, revision,
             reconcile_result, env, original, lease),
        )
    return True


def process_refund_history(db: Connection, service: CommerceService, now: datetime) -> bool:
    env = service.catalog.environment
    lease = uuid4()
    retained_since = now - timedelta(days=180 if env == "production" else 30)
    with db.transaction():
        db.execute(
            """INSERT INTO commerce_refund_recovery (environment, notification_type, next_poll_at)
               VALUES (%s, 'REFUND', %s), (%s, 'REFUND_REVERSED', %s)
               ON CONFLICT DO NOTHING""", (env, now, env, now),
        )
        cursor = db.execute(
            """SELECT * FROM commerce_refund_recovery WHERE environment=%s AND next_poll_at<=%s
               ORDER BY next_poll_at, window_start NULLS FIRST, notification_type
               LIMIT 1 FOR UPDATE SKIP LOCKED""", (env, now),
        ).fetchone()
        if cursor is None:
            return False
        notification_type = cursor["notification_type"]
        key = (env, notification_type)
        start, end, token = cursor["window_start"], cursor["window_end"], cursor["pagination_token"]
        if start is None or start <= retained_since + timedelta(minutes=1):
            # Leave time for Apple to validate the retention boundary on retries.
            first = retained_since + timedelta(hours=1)
            checked = cursor["checked_through"]
            start = max(first, checked - timedelta(hours=1)) if checked is not None else first
            end, token = now - timedelta(minutes=5), None
        db.execute(
            """UPDATE commerce_refund_recovery SET window_start=%s, window_end=%s, pagination_token=%s,
                  lease=%s, next_poll_at=%s WHERE environment=%s AND notification_type=%s""",
            (start, end, token, lease, now + timedelta(minutes=2), *key),
        )

    page = None
    error_code = None
    try:
        page = service.verifier.refund_history(notification_type, start, end, token)
    except APIError as failure:
        error_code = failure.code

    with db.transaction():
        claimed = db.execute(
            "SELECT lease FROM commerce_refund_recovery WHERE environment=%s AND notification_type=%s FOR UPDATE", key,
        ).fetchone()
        if claimed is None or claimed["lease"] != lease:
            return True
        if page is not None:
            try:
                with db.transaction():
                    products = {product.id for product in service.catalog.products}
                    for event in page.events:
                        if event.transaction is not None and event.transaction.product_id in products:
                            store_notification(db, service.catalog, event, now)
            except APIError as failure:
                error_code = failure.code
        if error_code is not None:
            if error_code == "APPLE_NOTIFICATION_PAGE_INVALID":
                token = None
            db.execute(
                """UPDATE commerce_refund_recovery SET pagination_token=%s, next_poll_at=%s, lease=NULL, last_error=%s
                   WHERE environment=%s AND notification_type=%s""", (token, now + timedelta(minutes=15), error_code, *key),
            )
        elif page.next_page_token is not None:
            db.execute(
                """UPDATE commerce_refund_recovery SET pagination_token=%s, next_poll_at=%s, lease=NULL, last_error=NULL
                   WHERE environment=%s AND notification_type=%s""", (page.next_page_token, now, *key),
            )
        else:
            db.execute(
                """UPDATE commerce_refund_recovery SET checked_through=%s, window_start=NULL, window_end=NULL,
                      pagination_token=NULL, next_poll_at=%s, lease=NULL, last_error=NULL
                   WHERE environment=%s AND notification_type=%s""", (end, now + timedelta(hours=1), *key),
            )
    return True


def run_commerce_once(db: Connection, service: CommerceService, now: datetime | None = None) -> bool:
    now = now or utc_now()
    inbox_changed = process_notification(db, service, now)
    period_changed = process_due_period(db, service, now)
    reconcile_changed = process_reconcile(db, service, now)
    refund_recovery_changed = process_refund_history(db, service, now)
    return inbox_changed or period_changed or reconcile_changed or refund_recovery_changed


def run_commerce_worker_iteration(settings: Settings) -> bool:
    service = cached_service(settings)
    if service is None:
        return False
    with connect(settings) as db:
        return run_commerce_once(db, service)
