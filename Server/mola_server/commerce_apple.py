"""Apple signature and reconciliation adapter. Domain logic accepts only verified facts."""
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Literal, Protocol
from uuid import UUID
import os

from cryptography import x509
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import load_pem_private_key
from pydantic import BaseModel, ConfigDict, Field, ValidationError
import requests

from .errors import APIError


class VerifiedTransaction(BaseModel):
    model_config = ConfigDict(frozen=True)

    transaction_id: str = Field(pattern=r"^[0-9]{1,64}$")
    original_transaction_id: str = Field(pattern=r"^[0-9]{1,64}$")
    product_id: str = Field(min_length=1, max_length=150)
    bundle_id: str
    environment: Literal["sandbox", "production"]
    account_token: UUID | None
    purchased_at: datetime
    expires_at: datetime | None
    signed_at: datetime
    revocation_at: datetime | None
    upgraded: bool = False
    purchased: bool
    quantity: int
    apple_type: str
    subscription_group: str | None


class VerifiedRenewal(BaseModel):
    model_config = ConfigDict(frozen=True)

    original_transaction_id: str = Field(pattern=r"^[0-9]{1,64}$")
    account_token: UUID | None
    product_id: str
    signed_at: datetime
    auto_renew: bool | None
    billing_retry: bool | None


class VerifiedEvent(BaseModel):
    model_config = ConfigDict(frozen=True)

    transaction: VerifiedTransaction | None
    renewal: VerifiedRenewal | None = None
    notification_id: UUID | None = None
    notification_type: str | None = None
    notification_signed_at: datetime | None = None
    source: Literal["client", "notification", "reconcile"]


@dataclass(frozen=True, slots=True)
class VerifiedHistoryPage:
    transactions: tuple[VerifiedTransaction, ...]
    revision: str
    has_more: bool


RefundNotificationType = Literal["REFUND", "REFUND_REVERSED"]


@dataclass(frozen=True, slots=True)
class VerifiedRefundHistoryPage:
    events: tuple[VerifiedEvent, ...]
    next_page_token: str | None


class StoreVerification(Protocol):
    def transaction(self, signed: str) -> VerifiedEvent: ...
    def notification(self, signed: str) -> VerifiedEvent: ...
    def current(self, original_id: str, kind: str) -> list[VerifiedEvent]: ...
    def subscription_history(self, original_id: str, group: str, revision: str | None) -> VerifiedHistoryPage: ...
    def refund_history(self, notification_type: RefundNotificationType, start: datetime, end: datetime,
                       pagination_token: str | None) -> VerifiedRefundHistoryPage: ...


def apple_datetime(value: int | None) -> datetime:
    if type(value) is not int or not 1_199_145_600_000 <= value <= 4_102_444_800_000:
        raise ValueError("Invalid Apple timestamp")
    return datetime.fromtimestamp(value / 1000, tz=timezone.utc)


def timestamp_or_none(value: int | None) -> datetime | None:
    return apple_datetime(value) if value is not None else None


def enum_value(value):
    return value.value if value is not None else None


def token_or_none(value: str | None) -> UUID | None:
    return UUID(value) if value is not None else None


@dataclass(frozen=True, slots=True)
class AppleStoreCredentials:
    environment: Literal["sandbox", "production"]
    bundle_id: str
    app_apple_id: int | None
    roots: tuple[bytes, ...]
    key: bytes
    key_id: str
    issuer_id: str

    @classmethod
    def from_env(cls, environment: Literal["sandbox", "production"], bundle_id: str):
        roots = os.getenv("MOLA_APP_STORE_ROOT_CERTIFICATES", "")
        key_file = os.getenv("MOLA_APP_STORE_KEY_FILE", "")
        key_id = os.getenv("MOLA_APP_STORE_KEY_ID", "")
        issuer_id = os.getenv("MOLA_APP_STORE_ISSUER_ID", "")
        apple_id = os.getenv("MOLA_APP_STORE_APPLE_ID", "")
        if not all((roots, key_file, key_id, issuer_id)) or (environment == "production" and not apple_id):
            return None
        trusted_roots = tuple(Path(path.strip()).read_bytes() for path in roots.split(",") if path.strip())
        identity = int(apple_id) if apple_id else None
        if not trusted_roots or (identity is not None and identity <= 0):
            raise ValueError("Invalid Apple store identity configuration")
        for raw in trusted_roots:
            certificate = x509.load_der_x509_certificate(raw)
            try:
                authority = certificate.extensions.get_extension_for_class(x509.BasicConstraints).value
                key_usage = certificate.extensions.get_extension_for_class(x509.KeyUsage).value
            except (x509.ExtensionNotFound, x509.DuplicateExtension) as exc:
                raise ValueError("App Store verification requires DER root CA certificates") from exc
            if not authority.ca or not key_usage.key_cert_sign or certificate.subject != certificate.issuer:
                raise ValueError("App Store verification requires DER root CA certificates")
        signing_key = Path(key_file).read_bytes()
        private_key = load_pem_private_key(signing_key, password=None)
        if not isinstance(private_key, ec.EllipticCurvePrivateKey) or not isinstance(private_key.curve, ec.SECP256R1):
            raise ValueError("App Store Server API requires a P-256 signing key")
        return cls(environment, bundle_id, identity, trusted_roots, signing_key, key_id, issuer_id)


class AppleStoreVerifier:
    def __init__(self, credentials: AppleStoreCredentials):
        from appstoreserverlibrary.api_client import AppStoreServerAPIClient
        from appstoreserverlibrary.models.Environment import Environment
        from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier

        class TimedAppleClient(AppStoreServerAPIClient):
            def _execute_request(self, method, url, params, headers, json, data):
                return requests.request(method, url, params=params, headers=headers, json=json, data=data,
                                        timeout=(3, 8), allow_redirects=False)

        environment = Environment.PRODUCTION if credentials.environment == "production" else Environment.SANDBOX
        self.environment = credentials.environment
        self.verifier = SignedDataVerifier(list(credentials.roots), True, environment, credentials.bundle_id,
                                           credentials.app_apple_id)
        self.api = TimedAppleClient(credentials.key, credentials.key_id, credentials.issuer_id,
                                    credentials.bundle_id, environment)

    def transaction(self, signed: str) -> VerifiedEvent:
        return VerifiedEvent(transaction=self._verify_transaction(signed), source="client")

    def notification(self, signed: str) -> VerifiedEvent:
        from appstoreserverlibrary.signed_data_verifier import VerificationException

        try:
            decoded = self.verifier.verify_and_decode_notification(signed)
            data = decoded.data
            if not decoded.notificationUUID or not decoded.notificationType:
                raise ValueError("Incomplete notification")
            return VerifiedEvent(
                transaction=self._verify_transaction(data.signedTransactionInfo) if data and data.signedTransactionInfo else None,
                renewal=self._verify_renewal(data.signedRenewalInfo) if data and data.signedRenewalInfo else None,
                source="notification", notification_id=UUID(decoded.notificationUUID),
                notification_type=enum_value(decoded.notificationType),
                notification_signed_at=apple_datetime(decoded.signedDate),
            )
        except VerificationException as error:
            raise verification_error(error) from None
        except (ValueError, TypeError, ValidationError):
            raise APIError(422, "APPLE_SIGNED_DATA_INVALID") from None

    def current(self, original_id: str, kind: str) -> list[VerifiedEvent]:
        from appstoreserverlibrary.api_client import APIException

        try:
            if kind == "purchase":
                response = self.api.get_transaction_info(original_id)
                if not response.signedTransactionInfo:
                    raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
                return [VerifiedEvent(transaction=self._verify_transaction(response.signedTransactionInfo), source="reconcile")]
            response = self.api.get_all_subscription_statuses(original_id)
            events = []
            for group in response.data or []:
                for item in group.lastTransactions or []:
                    if item.originalTransactionId != original_id or not item.signedTransactionInfo:
                        continue
                    events.append(VerifiedEvent(
                        transaction=self._verify_transaction(item.signedTransactionInfo),
                        renewal=self._verify_renewal(item.signedRenewalInfo) if item.signedRenewalInfo else None,
                        source="reconcile",
                    ))
            if not events or len(events) > 16:
                raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
            return events
        except (APIException, requests.RequestException, ValueError, TypeError):
            raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True) from None

    def subscription_history(self, original_id: str, group: str, revision: str | None) -> VerifiedHistoryPage:
        from appstoreserverlibrary.api_client import APIError as StoreAPIError, APIException, GetTransactionHistoryVersion
        from appstoreserverlibrary.models.InAppOwnershipType import InAppOwnershipType
        from appstoreserverlibrary.models.TransactionHistoryRequest import Order, ProductType, TransactionHistoryRequest

        query = TransactionHistoryRequest(
            sort=Order.ASCENDING, productTypes=[ProductType.AUTO_RENEWABLE],
            subscriptionGroupIdentifiers=[group], inAppOwnershipType=InAppOwnershipType.PURCHASED,
        )
        try:
            response = self.api.get_transaction_history(original_id, revision, query, GetTransactionHistoryVersion.V2)
        except APIException as failure:
            code = "APPLE_RECONCILE_PENDING"
            if revision is not None and failure.api_error == StoreAPIError.INVALID_REQUEST_REVISION:
                code = "APPLE_HISTORY_REVISION_INVALID"
            raise APIError(503, code, retryable=True) from None
        except (requests.RequestException, ValueError, TypeError):
            raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True) from None

        signed = response.signedTransactions or []
        if (not isinstance(response.revision, str) or not response.revision or type(response.hasMore) is not bool
                or len(signed) > 20 or (response.hasMore and response.revision == revision)):
            raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
        verified = (self._verify_transaction(value) for value in signed)
        transactions = tuple(item for item in verified if item.original_transaction_id == original_id)
        return VerifiedHistoryPage(transactions, response.revision, response.hasMore)

    def refund_history(self, notification_type: RefundNotificationType, start: datetime, end: datetime,
                       pagination_token: str | None) -> VerifiedRefundHistoryPage:
        from appstoreserverlibrary.api_client import APIError as StoreAPIError, APIException
        from appstoreserverlibrary.models.NotificationHistoryRequest import NotificationHistoryRequest
        from appstoreserverlibrary.models.NotificationTypeV2 import NotificationTypeV2

        query = NotificationHistoryRequest(startDate=int(start.timestamp() * 1000), endDate=int(end.timestamp() * 1000),
                                           notificationType=NotificationTypeV2(notification_type))
        try:
            response = self.api.get_notification_history(pagination_token, query)
        except APIException as failure:
            invalid_token = failure.api_error in {StoreAPIError.INVALID_PAGINATION_TOKEN, StoreAPIError.PAGINATION_TOKEN_EXPIRED}
            code = "APPLE_NOTIFICATION_PAGE_INVALID" if pagination_token is not None and invalid_token else "APPLE_RECONCILE_PENDING"
            raise APIError(503, code, retryable=True) from None
        except (requests.RequestException, ValueError, TypeError):
            raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True) from None

        items = response.notificationHistory or []
        token = response.paginationToken if response.hasMore else None
        if (type(response.hasMore) is not bool or len(items) > 20 or
                (response.hasMore and (not isinstance(token, str) or not token or token == pagination_token))):
            raise APIError(503, "APPLE_RECONCILE_PENDING", retryable=True)
        events = []
        for item in items:
            if not item.signedPayload:
                raise APIError(422, "APPLE_SIGNED_DATA_INVALID")
            event = self.notification(item.signedPayload)
            if event.notification_type != notification_type or event.transaction is None:
                raise APIError(422, "APPLE_SIGNED_DATA_INVALID")
            events.append(event)
        return VerifiedRefundHistoryPage(tuple(events), token)

    def _verify_transaction(self, signed: str) -> VerifiedTransaction:
        from appstoreserverlibrary.signed_data_verifier import VerificationException

        try:
            decoded = self.verifier.verify_and_decode_signed_transaction(signed)
            return VerifiedTransaction(
                transaction_id=decoded.transactionId, original_transaction_id=decoded.originalTransactionId,
                product_id=decoded.productId, bundle_id=decoded.bundleId, environment=enum_value(decoded.environment).lower(),
                account_token=token_or_none(decoded.appAccountToken), purchased_at=apple_datetime(decoded.purchaseDate),
                expires_at=timestamp_or_none(decoded.expiresDate), signed_at=apple_datetime(decoded.signedDate),
                revocation_at=timestamp_or_none(decoded.revocationDate), upgraded=decoded.isUpgraded is True,
                purchased=enum_value(decoded.inAppOwnershipType) == "PURCHASED", quantity=decoded.quantity,
                apple_type=enum_value(decoded.type), subscription_group=decoded.subscriptionGroupIdentifier,
            )
        except VerificationException as error:
            raise verification_error(error) from None
        except (ValueError, TypeError, AttributeError, ValidationError):
            raise APIError(422, "APPLE_SIGNED_DATA_INVALID") from None

    def _verify_renewal(self, signed: str) -> VerifiedRenewal:
        from appstoreserverlibrary.signed_data_verifier import VerificationException

        try:
            decoded = self.verifier.verify_and_decode_renewal_info(signed)
            auto_renew = enum_value(decoded.autoRenewStatus)
            return VerifiedRenewal(
                original_transaction_id=decoded.originalTransactionId, account_token=token_or_none(decoded.appAccountToken),
                product_id=decoded.productId, signed_at=apple_datetime(decoded.signedDate),
                auto_renew=None if auto_renew is None else auto_renew == 1, billing_retry=decoded.isInBillingRetryPeriod,
            )
        except VerificationException as error:
            raise verification_error(error) from None
        except (ValueError, TypeError, ValidationError):
            raise APIError(422, "APPLE_SIGNED_DATA_INVALID") from None


def verification_error(error) -> APIError:
    from appstoreserverlibrary.signed_data_verifier import VerificationStatus

    if error.status == VerificationStatus.RETRYABLE_VERIFICATION_FAILURE:
        return APIError(503, "APPLE_VERIFICATION_UNAVAILABLE", retryable=True)
    return APIError(422, "APPLE_SIGNED_DATA_INVALID")
