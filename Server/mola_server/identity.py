"""Account ownership, Apple authentication and project session families."""

from base64 import urlsafe_b64decode, urlsafe_b64encode
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
from threading import Lock
from time import monotonic
from typing import Annotated, Literal
from uuid import UUID, uuid4

from cryptography.fernet import Fernet, InvalidToken
from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import load_pem_private_key
from fastapi import APIRouter, Depends, Header, Request, Response
import httpx
import jwt
from pydantic import BaseModel, ConfigDict, Field

from .database import get_db
from .errors import APIError

router = APIRouter(tags=["identity"])
APPLE_ISSUER = "https://appleid.apple.com"
ACCESS_LIFETIME = timedelta(minutes=10)
FAMILY_LIFETIME = timedelta(days=30)
RECENT_AUTHENTICATION = timedelta(minutes=10)
TICKET_PATTERN = re.compile(r"[A-Za-z0-9_-]+")


def now() -> datetime:
    return datetime.now(UTC)


def digest(value: str | bytes) -> bytes:
    return hashlib.sha256(value.encode("utf-8") if isinstance(value, str) else value).digest()


def canonical_bytes(value) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode("utf-8")


def _signing_key() -> bytes:
    key = os.environ.get("MOLA_SIGNING_KEY", "").encode("utf-8")
    if len(key) < 32:
        raise APIError(503, "SIGNING_CONFIGURATION_REQUIRED")
    return key


def require_signing_configuration() -> None:
    _signing_key()


def signing_configured() -> bool:
    return len(os.getenv("MOLA_SIGNING_KEY", "").encode("utf-8")) >= 32


def _encode(value: bytes) -> str:
    return urlsafe_b64encode(value).decode("ascii").rstrip("=")


def _decode(value: str) -> bytes:
    return urlsafe_b64decode(value + "=" * (-len(value) % 4))


def sign_ticket(purpose: str, value: dict) -> str:
    body = _encode(canonical_bytes(value))
    mac = hmac.digest(_signing_key(), f"v1.{purpose}.{body}".encode("ascii"), "sha256")
    return f"{body}.{_encode(mac)}"


def read_ticket(purpose: str, token: str) -> dict:
    if len(token) > 2_048:
        raise ValueError("ticket")
    body, separator, signature = token.partition(".")
    if not separator or not TICKET_PATTERN.fullmatch(body) or not TICKET_PATTERN.fullmatch(signature):
        raise ValueError("ticket")
    expected = hmac.digest(_signing_key(), f"v1.{purpose}.{body}".encode("ascii"), "sha256")
    if not hmac.compare_digest(_encode(expected), signature):
        raise ValueError("ticket")
    value = json.loads(_decode(body))
    if not isinstance(value, dict):
        raise ValueError("ticket")
    return value


class IdentityBody(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ChallengeBody(IdentityBody):
    purpose: Literal["signIn", "reauthenticate", "link"]


class AppleAuthorizationBody(IdentityBody):
    challengeID: UUID
    identityToken: str = Field(min_length=20, max_length=16_384)
    authorizationCode: str = Field(min_length=8, max_length=4_096)
    state: str = Field(min_length=32, max_length=128, pattern=r"^[A-Za-z0-9_-]+$")


class LocalAuthorizationBody(IdentityBody):
    subject: str = Field(min_length=1, max_length=96, pattern=r"^[A-Za-z0-9_.-]+$")


class RefreshBody(IdentityBody):
    refreshToken: str = Field(min_length=43, max_length=43, pattern=r"^[A-Za-z0-9_-]+$")
    expectedAccountID: UUID


class DeletionBody(IdentityBody):
    confirm: Literal[True]
    expectedAccountID: UUID


class ArchiveStatusBody(IdentityBody):
    ticket: str = Field(min_length=1, max_length=2_048)
    expectedAccountID: UUID
    deletionKey: UUID | None = None


class AppleNotificationBody(IdentityBody):
    payload: str = Field(min_length=20, max_length=16_384)


@dataclass(frozen=True, slots=True)
class Session:
    account_id: UUID
    auth_epoch: int
    session_id: UUID
    authenticated_at: datetime
    generation: int
    access_expires_at: datetime


@dataclass(frozen=True, slots=True)
class AppleGrant:
    subject: str
    encrypted_refresh: bytes


class AppleAdapter:
    """Only fixed Apple endpoints can supply keys or receive credentials."""

    def __init__(self, client_id, team_id, key_id, private_key, encryption, client=None):
        self.client_id = client_id
        self.namespace = os.environ.get("MOLA_APPLE_CLIENT_NAMESPACE", client_id)
        self.team_id = team_id
        self.key_id = key_id
        self.private_key = private_key
        self.encryption = encryption
        self.client = client or httpx.Client(timeout=8.0, follow_redirects=False, trust_env=False)
        self._keys = {}
        self._key_refresh_at = None
        self._key_lock = Lock()

    @classmethod
    def from_env(cls):
        values = [os.environ.get(f"MOLA_APPLE_{name}", "") for name in
                  ("CLIENT_ID", "TEAM_ID", "KEY_ID", "PRIVATE_KEY_FILE", "TOKEN_ENCRYPTION_KEY")]
        if not all(values):
            raise APIError(503, "APPLE_CONFIGURATION_REQUIRED")
        client, team, key, key_path, encryption = values
        try:
            private_key = load_pem_private_key(Path(key_path).read_bytes(), password=None)
            if not isinstance(private_key, ec.EllipticCurvePrivateKey) or not isinstance(private_key.curve, ec.SECP256R1):
                raise ValueError("Sign in with Apple requires a P-256 key")
            vault = Fernet(encryption.encode("ascii"))
        except (OSError, TypeError, ValueError, UnsupportedAlgorithm) as exc:
            raise APIError(503, "APPLE_CONFIGURATION_REQUIRED") from exc
        return cls(client, team, key, private_key, vault)

    def _public_key(self, kid):
        with self._key_lock:
            instant = monotonic()
            age = instant - self._key_refresh_at if self._key_refresh_at is not None else None
            refresh = age is None or age > 3_600 or (kid not in self._keys and age > 30)
            if refresh:
                try:
                    response = self.client.get(f"{APPLE_ISSUER}/auth/keys")
                    response.raise_for_status()
                    payload = response.json()
                    self._keys = {
                        key["kid"]: key for key in payload["keys"]
                        if key.get("kty") == "RSA" and key.get("alg") == "RS256" and key.get("use") == "sig"
                    }
                except (httpx.HTTPError, ValueError, TypeError, KeyError) as exc:
                    raise APIError(503, "APPLE_KEYS_UNAVAILABLE", retryable=True) from exc
                self._key_refresh_at = instant
            if kid not in self._keys:
                raise APIError(401, "APPLE_TOKEN_INVALID")
            return self._keys[kid]

    def _verified_claims(self, token, required):
        try:
            header = jwt.get_unverified_header(token)
            kid = header.get("kid")
            if header.get("alg") != "RS256" or not isinstance(kid, str) or not 1 <= len(kid) <= 128:
                raise APIError(401, "APPLE_TOKEN_INVALID")
            if "jku" in header or "x5u" in header or "jwk" in header:
                raise APIError(401, "APPLE_TOKEN_INVALID")
            key = jwt.PyJWK.from_dict(self._public_key(kid), algorithm="RS256").key
            return jwt.decode(
                token, key, algorithms=["RS256"], audience=self.client_id, issuer=APPLE_ISSUER,
                options={"require": ["iss", "aud", "iat", *required], "strict_aud": True},
            )
        except (jwt.PyJWTError, ValueError, TypeError) as exc:
            raise APIError(401, "APPLE_TOKEN_INVALID") from exc

    def verify_identity(self, token):
        claims = self._verified_claims(token, ["sub", "exp"])
        if not 1 <= len(claims["sub"]) <= 256:
            raise APIError(401, "APPLE_TOKEN_INVALID")
        return claims

    def verify_notification(self, token):
        claims = self._verified_claims(token, ["jti", "events"])
        if not 1 <= len(claims["jti"]) <= 256 or now().timestamp() - int(claims["iat"]) > 7 * 86_400:
            raise APIError(401, "APPLE_NOTIFICATION_INVALID")
        events = claims["events"]
        if isinstance(events, str):
            try:
                events = json.loads(events)
            except ValueError as exc:
                raise APIError(401, "APPLE_NOTIFICATION_INVALID") from exc
        if not isinstance(events, dict) or not isinstance(events.get("type"), str) or not isinstance(events.get("sub"), str):
            raise APIError(401, "APPLE_NOTIFICATION_INVALID")
        return claims["jti"], events

    def _client_secret(self):
        issued = int(now().timestamp())
        try:
            return jwt.encode(
                {"iss": self.team_id, "iat": issued, "exp": issued + 300, "aud": APPLE_ISSUER, "sub": self.client_id},
                self.private_key, algorithm="ES256", headers={"kid": self.key_id},
            )
        except (jwt.PyJWTError, ValueError, TypeError) as exc:
            raise APIError(503, "APPLE_CONFIGURATION_REQUIRED") from exc

    def exchange_code(self, code):
        # Native AuthenticationServices does not supply a web redirect URI.
        response = self._post("token", {"code": code, "grant_type": "authorization_code"})
        try:
            result = response.json()
            subject = self.verify_identity(result["id_token"])["sub"]
            refresh = result["refresh_token"]
            if not isinstance(refresh, str) or not 1 <= len(refresh) <= 8_192:
                raise ValueError("invalid Apple token response")
        except (KeyError, TypeError, ValueError) as exc:
            raise APIError(502, "APPLE_RESPONSE_INVALID") from exc
        return AppleGrant(subject, self.encryption.encrypt(refresh.encode("utf-8")))

    def revoke(self, grant):
        try:
            refresh = self.encryption.decrypt(bytes(grant)).decode("utf-8")
        except (InvalidToken, UnicodeError) as exc:
            raise APIError(503, "APPLE_GRANT_UNAVAILABLE") from exc
        self._post("revoke", {"token": refresh, "token_type_hint": "refresh_token"})

    def _post(self, endpoint, form):
        try:
            response = self.client.post(
                f"{APPLE_ISSUER}/auth/{endpoint}",
                data={**form, "client_id": self.client_id, "client_secret": self._client_secret()},
            )
        except httpx.HTTPError as exc:
            raise APIError(503, "APPLE_UNAVAILABLE", retryable=True) from exc
        if response.is_success:
            return response
        if endpoint == "token" and response.status_code == 400:
            raise APIError(401, "APPLE_CODE_INVALID")
        raise APIError(503, "APPLE_UNAVAILABLE", retryable=True)


_adapter_lock = Lock()


def _adapter(request):
    with _adapter_lock:
        if not hasattr(request.app.state, "apple_adapter"):
            request.app.state.apple_adapter = AppleAdapter.from_env()
        return request.app.state.apple_adapter


def apple_sign_in_available(request: Request) -> bool:
    if not request.app.state.settings.identity_enabled:
        return False
    try:
        _adapter(request)
    except APIError:
        return False
    return True


def _gate(request) -> None:
    if not request.app.state.settings.identity_enabled:
        raise APIError(404, "IDENTITY_DISABLED")


def registration_enabled() -> bool:
    return os.getenv("MOLA_REGISTRATION_ENABLED", "true").lower() in {"1", "true"}


def _bearer(header: str | None) -> str:
    scheme, _, token = (header or "").partition(" ")
    if scheme.lower() != "bearer" or len(token) != 43 or not TICKET_PATTERN.fullmatch(token):
        raise APIError(401, "SESSION_REQUIRED")
    return token


def _token_record(db, token, kind):
    return db.execute(
        """SELECT t.*, s.account_id, s.auth_epoch, s.generation AS session_generation,
                  s.authenticated_at, s.expires_at AS family_expires_at, s.revoked_at,
                  a.status AS account_status, a.auth_epoch AS current_epoch
             FROM session_tokens t JOIN sessions s ON s.id = t.session_id
             JOIN accounts a ON a.id = s.account_id WHERE t.token_hash = %s AND t.kind = %s""",
        (digest(token), kind),
    ).fetchone()


def _active_status(status):
    if status != "active":
        raise APIError(410, "ACCOUNT_DELETED" if status == "deleted" else "ACCOUNT_DELETING")


def _usable_session(row):
    if not row:
        raise APIError(401, "SESSION_INVALID")
    _active_status(row["account_status"])
    current = now()
    if row["revoked_at"] or row["family_expires_at"] <= current or row["expires_at"] <= current or \
            row["consumed_at"] or row["auth_epoch"] != row["current_epoch"] or row["generation"] != row["session_generation"]:
        raise APIError(401, "SESSION_INVALID")
    return Session(row["account_id"], row["auth_epoch"], row["session_id"], row["authenticated_at"],
                   row["generation"], row["expires_at"])


def require_session(
    request: Request, db=Depends(get_db),
    authorization: Annotated[str | None, Header()] = None,
) -> Session:
    _gate(request)
    return _usable_session(_token_record(db, _bearer(authorization), "access"))


def lock_active_account(db, account_id: UUID):
    row = db.execute("SELECT * FROM accounts WHERE id = %s FOR UPDATE", (account_id,)).fetchone()
    if not row:
        raise APIError(401, "SESSION_INVALID")
    _active_status(row["status"])
    return row


def lock_session_account(db, session: Session):
    account = lock_active_account(db, session.account_id)
    assert_active_family(db, session.account_id, session.session_id, session.auth_epoch, session.generation)
    if session.access_expires_at <= now():
        raise APIError(401, "SESSION_INVALID")
    return account


def assert_active_family(db, account_id, session_id, auth_epoch, generation):
    row = db.execute(
        """SELECT s.generation, s.auth_epoch, s.revoked_at, s.expires_at, a.auth_epoch AS current_epoch
           FROM sessions s JOIN accounts a ON a.id = s.account_id
           WHERE s.account_id = %s AND s.id = %s""", (account_id, session_id),
    ).fetchone()
    if not row or row["revoked_at"] or row["expires_at"] <= now() or row["auth_epoch"] != auth_epoch \
            or row["current_epoch"] != auth_epoch or row["generation"] != generation:
        raise APIError(401, "SESSION_INVALID")


def _recent(session):
    if now() - session.authenticated_at > RECENT_AUTHENTICATION:
        raise APIError(403, "RECENT_AUTHENTICATION_REQUIRED")


def _issue_pair(db, session_id, account_id, auth_epoch, generation, authenticated, family_expiry):
    access, refresh = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
    access_expiry = min(family_expiry, now() + ACCESS_LIFETIME)
    db.execute(
        """INSERT INTO session_tokens(token_hash, session_id, kind, generation, expires_at)
           VALUES (%s,%s,'access',%s,%s), (%s,%s,'refresh',%s,%s)""",
        (digest(access), session_id, generation, access_expiry, digest(refresh), session_id, generation, family_expiry),
    )
    return {"accountID": account_id, "authEpoch": auth_epoch, "sessionID": session_id, "accessToken": access,
            "refreshToken": refresh, "accessExpiresAt": access_expiry, "authenticatedAt": authenticated,
            "archiveStatusTicket": _archive_status_ticket(account_id, session_id)}


def _archive_status_ticket(account_id, session_id):
    if not signing_configured():
        return None
    return sign_ticket("archive-status", {"accountID": str(account_id), "sessionID": str(session_id)})


def _new_session(db, account):
    session_id, authenticated = uuid4(), now()
    expiry = authenticated + FAMILY_LIFETIME
    db.execute(
        "INSERT INTO sessions(id,account_id,auth_epoch,authenticated_at,expires_at) VALUES (%s,%s,%s,%s,%s)",
        (session_id, account["id"], account["auth_epoch"], authenticated, expiry),
    )
    return _issue_pair(db, session_id, account["id"], account["auth_epoch"], 1, authenticated, expiry)


def _identity_key(provider, issuer, namespace, subject):
    return digest(canonical_bytes([provider, issuer, namespace, subject]))


def _lock_identity(db, subject_hash):
    db.execute("SELECT pg_advisory_xact_lock(%s)", (int.from_bytes(subject_hash[:8], "big", signed=True),))


def _complete_identity(db, provider, issuer, namespace, subject, grant=None, session=None, purpose="signIn"):
    subject_hash = _identity_key(provider, issuer, namespace, subject)
    with db.transaction():
        _lock_identity(db, subject_hash)
        identity = db.execute(
            """SELECT account_id, retired_at FROM external_identities
               WHERE provider=%s AND issuer=%s AND client_namespace=%s AND subject_hash=%s""",
            (provider, issuer, namespace, subject_hash),
        ).fetchone()
        if session is not None:
            account = lock_session_account(db, session)
            if purpose == "link":
                _recent(session)
                if identity and identity["account_id"] != account["id"]:
                    raise APIError(409, "IDENTITY_IN_USE")
            elif not identity or identity["account_id"] != account["id"]:
                raise APIError(403, "APPLE_ACCOUNT_MISMATCH")
        elif identity:
            account = lock_active_account(db, identity["account_id"])
        else:
            if not registration_enabled():
                raise APIError(503, "REGISTRATION_PAUSED", retryable=True)
            account = db.execute("INSERT INTO accounts(id,status) VALUES (%s,'active') RETURNING *", (uuid4(),)).fetchone()
            db.execute("INSERT INTO sync_heads(account_id) VALUES (%s)", (account["id"],))
        if identity and identity["retired_at"]:
            raise APIError(403, "IDENTITY_RETIRED")
        db.execute(
            """INSERT INTO external_identities(provider,issuer,client_namespace,subject_hash,account_id,encrypted_grant)
               VALUES (%s,%s,%s,%s,%s,%s)
               ON CONFLICT(provider,issuer,client_namespace,subject_hash) DO UPDATE
               SET encrypted_grant = excluded.encrypted_grant, last_verified_at = now()""",
            (provider, issuer, namespace, subject_hash, account["id"], grant),
        )
        return _new_session(db, account)


@router.post("/v1/auth/local")
def local_sign_in(
    body: LocalAuthorizationBody, request: Request, db=Depends(get_db),
    test_key: Annotated[str | None, Header(alias="X-Mola-Test-Key")] = None,
):
    _gate(request)
    settings = request.app.state.settings
    key = os.environ.get("MOLA_LOCAL_TEST_KEY", "")
    try:
        loopback = bool(request.client and ipaddress.ip_address(request.client.host).is_loopback)
    except ValueError:
        loopback = False
    if settings.environment != "local" or not loopback or len(key.encode("utf-8")) < 16:
        raise APIError(404, "LOCAL_SIGN_IN_DISABLED")
    if not test_key or len(test_key) > 1_024 or not hmac.compare_digest(test_key.encode("utf-8"), key.encode("utf-8")):
        raise APIError(401, "LOCAL_SIGN_IN_INVALID")
    return _complete_identity(db, "local", "mola.local", "local", body.subject)


@router.post("/v1/auth/challenges")
def challenge(
    body: ChallengeBody, request: Request, db=Depends(get_db),
    authorization: Annotated[str | None, Header()] = None,
):
    _gate(request)
    apple = _adapter(request)
    session = None if body.purpose == "signIn" else _usable_session(_token_record(db, _bearer(authorization), "access"))
    challenge_id, nonce, state = uuid4(), secrets.token_urlsafe(32), secrets.token_urlsafe(32)
    expiry = now() + timedelta(minutes=5)
    with db.transaction():
        if session:
            lock_session_account(db, session)
            if body.purpose == "link":
                _recent(session)
        db.execute(
            """INSERT INTO auth_challenges(id,purpose,client_id,account_id,session_id,nonce_hash,state_hash,expires_at)
               VALUES (%s,%s,%s,%s,%s,%s,%s,%s)""",
            (challenge_id, body.purpose, apple.client_id, session.account_id if session else None,
             session.session_id if session else None, digest(nonce), digest(state), expiry),
        )
    return {"challengeID": challenge_id, "nonce": nonce, "state": state, "expiresAt": expiry}


def _exchange_apple(db, request, body, session, only_link=False):
    _gate(request)
    apple = _adapter(request)
    with db.transaction():
        if session:
            lock_session_account(db, session)
        challenge_row = db.execute(
            "SELECT * FROM auth_challenges WHERE id=%s FOR UPDATE", (body.challengeID,),
        ).fetchone()
        if not challenge_row or challenge_row["consumed_at"] or challenge_row["expires_at"] <= now() or \
                challenge_row["client_id"] != apple.client_id:
            raise APIError(401, "APPLE_CHALLENGE_INVALID")
        if not hmac.compare_digest(bytes(challenge_row["state_hash"]), digest(body.state)):
            raise APIError(401, "APPLE_STATE_MISMATCH")
        purpose = challenge_row["purpose"]
        if (purpose == "link") != only_link or (purpose != "signIn" and (
            session is None or session.account_id != challenge_row["account_id"] or
            session.session_id != challenge_row["session_id"]
        )):
            raise APIError(403, "APPLE_CHALLENGE_OWNER_MISMATCH")
        db.execute("UPDATE auth_challenges SET consumed_at=now() WHERE id=%s", (body.challengeID,))

    identity = apple.verify_identity(body.identityToken)
    nonce = identity.get("nonce")
    if not isinstance(nonce, str) or not hmac.compare_digest(bytes(challenge_row["nonce_hash"]), digest(nonce)):
        raise APIError(401, "APPLE_NONCE_MISMATCH")

    reserved = db.execute(
        """INSERT INTO apple_code_uses(code_hash,expires_at) VALUES (%s,now()+interval '15 minutes')
           ON CONFLICT DO NOTHING RETURNING code_hash""", (digest(body.authorizationCode),),
    ).fetchone()
    if not reserved:
        raise APIError(401, "APPLE_CODE_REPLAY")
    grant = apple.exchange_code(body.authorizationCode)
    if not hmac.compare_digest(grant.subject.encode("utf-8"), identity["sub"].encode("utf-8")):
        raise APIError(401, "APPLE_SUBJECT_MISMATCH")
    return _complete_identity(db, "apple", APPLE_ISSUER, apple.namespace, grant.subject,
                              grant.encrypted_refresh, session if purpose != "signIn" else None, purpose)


@router.post("/v1/auth/apple")
def apple_sign_in(
    body: AppleAuthorizationBody, request: Request, db=Depends(get_db),
    authorization: Annotated[str | None, Header()] = None,
):
    session = _usable_session(_token_record(db, _bearer(authorization), "access")) if authorization else None
    return _exchange_apple(db, request, body, session)


@router.post("/v1/me/identities/apple")
def link_apple(body: AppleAuthorizationBody, request: Request, session=Depends(require_session), db=Depends(get_db)):
    return _exchange_apple(db, request, body, session, only_link=True)


@router.post("/v1/auth/refresh")
def refresh(body: RefreshBody, request: Request, db=Depends(get_db)):
    _gate(request)
    known = _token_record(db, body.refreshToken, "refresh")
    if not known:
        raise APIError(401, "SESSION_INVALID")
    if known["account_id"] != body.expectedAccountID:
        raise APIError(403, "ACCOUNT_MISMATCH")
    result = None
    with db.transaction():
        lock_active_account(db, body.expectedAccountID)
        row = _token_record(db, body.refreshToken, "refresh")
        if row and row["consumed_at"]:
            _revoke_family(db, row["session_id"])
        else:
            session = _usable_session(row)
            generation = session.generation + 1
            db.execute("UPDATE session_tokens SET consumed_at=now() WHERE token_hash=%s", (digest(body.refreshToken),))
            db.execute("UPDATE sessions SET generation=%s WHERE id=%s", (generation, session.session_id))
            result = _issue_pair(db, session.session_id, session.account_id, session.auth_epoch,
                                 generation, session.authenticated_at, row["family_expires_at"])
    if result is None:
        raise APIError(401, "REFRESH_REPLAY")
    return result


@router.post("/v1/auth/logout", status_code=204)
def logout(request: Request, body: RefreshBody | None = None, db=Depends(get_db),
           authorization: Annotated[str | None, Header()] = None):
    if body is None:
        session = require_session(request, db, authorization)
        with db.transaction():
            lock_session_account(db, session)
            _revoke_family(db, session.session_id)
    else:
        _gate(request)
        known = _token_record(db, body.refreshToken, "refresh")
        if not known:
            raise APIError(401, "SESSION_INVALID")
        if known["account_id"] != body.expectedAccountID:
            raise APIError(403, "ACCOUNT_MISMATCH")
        with db.transaction():
            # Serialize with refresh rotation and account writes. An earlier token can revoke only its own family.
            db.execute("SELECT id FROM accounts WHERE id=%s FOR UPDATE", (body.expectedAccountID,)).fetchone()
            _revoke_family(db, known["session_id"])
    return Response(status_code=204)


def _revoke_family(db, session_id):
    db.execute("UPDATE sessions SET revoked_at=coalesce(revoked_at,now()) WHERE id=%s", (session_id,))


@router.get("/v1/me")
def me(session=Depends(require_session)):
    return {"accountID": session.account_id, "authEpoch": session.auth_epoch, "status": "active",
            "archiveStatusTicket": _archive_status_ticket(session.account_id, session.session_id)}


@router.post("/v1/auth/archive-status")
def archive_status(body: ArchiveStatusBody, request: Request, db=Depends(get_db)):
    """Read the archive and the session associated with its status ticket."""
    _gate(request)
    try:
        ticket = read_ticket("archive-status", body.ticket)
        account_id = UUID(ticket["accountID"])
        session_id = UUID(ticket["sessionID"]) if "sessionID" in ticket else None
        if body.expectedAccountID != account_id:
            raise ValueError("archive owner")
    except (ValueError, KeyError, TypeError) as exc:
        raise APIError(404, "ARCHIVE_STATUS_UNAVAILABLE") from exc
    account = db.execute(
        """SELECT a.status, EXISTS (
               SELECT 1 FROM sessions s WHERE s.id=%s AND s.account_id=a.id
                 AND s.auth_epoch=a.auth_epoch AND s.revoked_at IS NULL AND s.expires_at>now()
           ) AS session_active FROM accounts a WHERE a.id=%s""",
        (session_id, account_id),
    ).fetchone()
    if account is None:
        raise APIError(404, "ARCHIVE_STATUS_UNAVAILABLE")
    result = {"status": account["status"]}
    if account["status"] == "active":
        if session_id is not None:
            result["sessionActive"] = account["session_active"]
    elif body.deletionKey is not None:
        job = db.execute(
            "SELECT * FROM deletion_jobs WHERE account_id=%s AND idempotency_key=%s AND receipt_expires_at>now()",
            (account_id, body.deletionKey),
        ).fetchone()
        if job:
            result["deletion"] = _deletion_acceptance(job)
    return result


def _enqueue_deletion(db, account_id, idempotency_key):
    db.execute("UPDATE accounts SET status='deleting', auth_epoch=auth_epoch+1 WHERE id=%s", (account_id,))
    db.execute("UPDATE sessions SET revoked_at=coalesce(revoked_at,now()) WHERE account_id=%s", (account_id,))
    if db.execute("SELECT to_regclass('assessment_jobs') AS name").fetchone()["name"]:
        from .assessment import cancel_account_jobs
        cancel_account_jobs(db, account_id, reason="account_deleted", purge=True)
    return db.execute(
        """INSERT INTO deletion_jobs(id,account_id,idempotency_key,status,receipt_expires_at)
           VALUES (%s,%s,%s,'pending',now()+interval '30 days') RETURNING *""", (uuid4(), account_id, idempotency_key),
    ).fetchone()


def _deletion_status(row):
    return "completed" if row["status"] == "completed" else "deleting"


def _deletion_acceptance(row):
    return {"receipt": sign_ticket("deletion", {"id": str(row["id"])}), "status": _deletion_status(row)}


@router.delete("/v1/me", status_code=202)
def delete_account(
    body: DeletionBody, request: Request,
    idempotency_key: Annotated[UUID, Header(alias="Idempotency-Key")], db=Depends(get_db),
    authorization: Annotated[str | None, Header()] = None,
):
    _gate(request)
    require_signing_configuration()
    token = _bearer(authorization)
    known = _token_record(db, token, "access")
    if not known:
        raise APIError(401, "SESSION_INVALID")
    if known["account_id"] != body.expectedAccountID:
        raise APIError(403, "ACCOUNT_MISMATCH")
    with db.transaction():
        account = db.execute("SELECT status FROM accounts WHERE id=%s FOR UPDATE", (body.expectedAccountID,)).fetchone()
        job = db.execute("SELECT * FROM deletion_jobs WHERE account_id=%s", (body.expectedAccountID,)).fetchone()
        if job:
            if job["idempotency_key"] != idempotency_key or job["receipt_expires_at"] <= now():
                raise APIError(410, "ACCOUNT_DELETION_ALREADY_ACCEPTED")
        else:
            _active_status(account["status"])
            session = _usable_session(_token_record(db, token, "access"))
            _recent(session)
            job = _enqueue_deletion(db, body.expectedAccountID, idempotency_key)
    return _deletion_acceptance(job)


@router.get("/v1/account-deletions/{receipt}")
def deletion_status(receipt: str, db=Depends(get_db)):
    try:
        job_id = UUID(read_ticket("deletion", receipt)["id"])
    except (ValueError, KeyError, TypeError) as exc:
        raise APIError(404, "DELETION_RECEIPT_INVALID") from exc
    row = db.execute("SELECT * FROM deletion_jobs WHERE id=%s AND receipt_expires_at>now()", (job_id,)).fetchone()
    if not row:
        raise APIError(404, "DELETION_RECEIPT_INVALID")
    pending_apple = db.execute(
        "SELECT 1 FROM external_identities WHERE account_id=%s AND encrypted_grant IS NOT NULL", (row["account_id"],),
    ).fetchone() is not None
    return {"status": _deletion_status(row), "appleRevocationPending": pending_apple}


@router.post("/v1/auth/apple/notifications", status_code=204)
def apple_notification(body: AppleNotificationBody, request: Request, db=Depends(get_db)):
    apple = _adapter(request)
    jti, event = apple.verify_notification(body.payload)
    fingerprint = _identity_key("apple", APPLE_ISSUER, apple.namespace, event["sub"])
    with db.transaction():
        _lock_identity(db, fingerprint)
        recorded = db.execute(
            "INSERT INTO apple_notification_receipts(jti_hash) VALUES (%s) ON CONFLICT DO NOTHING RETURNING jti_hash",
            (digest(jti),),
        ).fetchone()
        if recorded and event["type"] in {"account-deleted", "consent-revoked"}:
            _apply_apple_withdrawal(db, apple.namespace, fingerprint, event)
    return Response(status_code=204)


def _apply_apple_withdrawal(db, namespace, fingerprint, event):
    identity = db.execute(
        """SELECT account_id, last_verified_at FROM external_identities
           WHERE provider='apple' AND issuer=%s AND client_namespace=%s AND subject_hash=%s""",
        (APPLE_ISSUER, namespace, fingerprint),
    ).fetchone()
    if not identity:
        return
    event_time = event.get("event_time")
    if event["type"] == "consent-revoked" and isinstance(event_time, (int, float)):
        timestamp = event_time / 1_000 if event_time > 1_000_000_000_000 else event_time
        if timestamp + 1 < identity["last_verified_at"].timestamp():
            return
    account_id = identity["account_id"]
    account = db.execute("SELECT status FROM accounts WHERE id=%s FOR UPDATE", (account_id,)).fetchone()
    db.execute(
        """UPDATE external_identities SET encrypted_grant=NULL, retired_at=
               CASE WHEN %s='account-deleted' THEN now() ELSE retired_at END
           WHERE provider='apple' AND issuer=%s AND client_namespace=%s AND subject_hash=%s""",
        (event["type"], APPLE_ISSUER, namespace, fingerprint),
    )
    if account["status"] != "active":
        return
    other_identity = db.execute(
        "SELECT 1 FROM external_identities WHERE account_id=%s AND retired_at IS NULL LIMIT 1", (account_id,),
    ).fetchone()
    if event["type"] == "account-deleted" and not other_identity:
        _enqueue_deletion(db, account_id, uuid4())
    else:
        db.execute("UPDATE accounts SET auth_epoch=auth_epoch+1 WHERE id=%s", (account_id,))
        db.execute("UPDATE sessions SET revoked_at=coalesce(revoked_at,now()) WHERE account_id=%s", (account_id,))


def _claim_deletion(db):
    with db.transaction():
        job = db.execute(
            """SELECT j.* FROM deletion_jobs j WHERE j.retry_at<=now()
               AND (j.lease_until IS NULL OR j.lease_until<=now())
               AND (j.status='pending' OR EXISTS(
                   SELECT 1 FROM external_identities e WHERE e.account_id=j.account_id AND e.encrypted_grant IS NOT NULL
               )) ORDER BY j.retry_at FOR UPDATE SKIP LOCKED LIMIT 1""",
        ).fetchone()
        if job:
            token = uuid4()
            db.execute("UPDATE deletion_jobs SET lease_token=%s, lease_until=now()+interval '2 minutes' WHERE id=%s",
                       (token, job["id"]))
            job["lease_token"] = token
        return job


def run_account_deletions(db, settings, apple=None) -> bool:
    """Remove one account's local data; retry Apple revocation without re-enabling access."""
    job = _claim_deletion(db)
    if not job:
        return False
    from .media import cleanup_account_objects
    from .sync import purge_account_sync

    failure = False
    account_id = job["account_id"]
    try:
        if job["status"] == "pending":
            cleanup_account_objects(settings, account_id)
            with db.transaction():
                db.execute("SELECT id FROM accounts WHERE id=%s FOR UPDATE", (account_id,))
                lease = db.execute(
                    "SELECT id FROM deletion_jobs WHERE id=%s AND lease_token=%s FOR UPDATE",
                    (job["id"], job["lease_token"]),
                ).fetchone()
                if not lease:
                    return True
                purge_account_sync(db, account_id)
                db.execute("DELETE FROM media_assets WHERE account_id=%s", (account_id,))
                db.execute("DELETE FROM auth_challenges WHERE account_id=%s", (account_id,))
                db.execute("UPDATE accounts SET status='deleted',deleted_at=now() WHERE id=%s", (account_id,))
                db.execute("UPDATE deletion_jobs SET status='completed',completed_at=now() WHERE id=%s", (job["id"],))
        grants = db.execute(
            "SELECT subject_hash,encrypted_grant FROM external_identities WHERE account_id=%s AND encrypted_grant IS NOT NULL",
            (account_id,),
        ).fetchall()
        if grants:
            adapter = apple or AppleAdapter.from_env()
            try:
                for grant in grants:
                    adapter.revoke(grant["encrypted_grant"])
                    db.execute(
                        """UPDATE external_identities SET encrypted_grant=NULL
                           WHERE account_id=%s AND subject_hash=%s AND encrypted_grant=%s""",
                        (account_id, grant["subject_hash"], grant["encrypted_grant"]),
                    )
            finally:
                if apple is None:
                    adapter.client.close()
    except (OSError, APIError):
        failure = True
    finally:
        backoff = min(3_600, 30 * 2 ** min(job["failure_count"], 7)) if failure else 0
        db.execute(
            """UPDATE deletion_jobs SET lease_token=NULL,lease_until=NULL,retry_at=now()+(%s * interval '1 second'),
                      failure_count=failure_count+%s WHERE id=%s AND lease_token=%s""",
            (backoff, int(failure), job["id"], job["lease_token"]),
        )
    return True


def cleanup_identity(db):
    db.execute("DELETE FROM auth_challenges WHERE expires_at < now()")
    db.execute("DELETE FROM apple_code_uses WHERE expires_at < now()")
    # Keep rotated refresh hashes while their corresponding family can still be used.
    db.execute("DELETE FROM session_tokens WHERE kind='access' AND expires_at < now()-interval '1 day'")
    db.execute("DELETE FROM sessions WHERE expires_at < now()")
