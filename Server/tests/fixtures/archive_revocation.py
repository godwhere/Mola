"""End a session or close an isolated simulator account while the app is closed."""

from hmac import compare_digest
import os
from uuid import uuid4

from fastapi import Request
import httpx

from mola_server.api import create_app
from mola_server.config import Settings
from mola_server.database import connect
from mola_server.errors import APIError
from mola_server.identity import _identity_key, cleanup_identity, run_account_deletions


settings = Settings.from_env()
subject = os.environ["MOLA_TEST_ARCHIVE_SUBJECT"]
test_key = os.environ["MOLA_LOCAL_TEST_KEY"]
if settings.environment != "local" or settings.sync_enabled or not subject.startswith("archive-qa-"):
    raise RuntimeError("Use an isolated loopback account with sync disabled")

app = create_app(settings)
evidence = {"accountID": None, "prunedSessions": 0, "archiveChecksAfterPrune": 0}


@app.middleware("http")
async def track_status_check(request: Request, call_next):
    response = await call_next(request)
    if request.url.path == "/v1/auth/archive-status" and response.status_code == 200 and evidence["prunedSessions"]:
        evidence["archiveChecksAfterPrune"] += 1
    return response


def require_fixture_key(request: Request):
    given_key = request.headers.get("X-Mola-Test-Key", "").encode()
    if not request.client or request.client.host != "127.0.0.1" or not compare_digest(given_key, test_key.encode()):
        raise APIError(404, "FIXTURE_UNAVAILABLE")


@app.post("/fixture/end-session")
def end_session(request: Request):
    require_fixture_key(request)
    with connect(settings) as db, db.transaction():
        ended = db.execute(
            """UPDATE sessions s SET revoked_at=now() FROM external_identities i
               WHERE i.provider='local' AND i.issuer='mola.local' AND i.client_namespace='local' AND i.subject_hash=%s
                 AND i.account_id=s.account_id AND s.revoked_at IS NULL""",
            (_identity_key("local", "mola.local", "local", subject),),
        )
        if ended.rowcount != 1:
            raise RuntimeError("Expected one active simulator session")
    return {"status": "ended"}


@app.post("/fixture/revoke-archive")
async def revoke_archive(request: Request):
    require_fixture_key(request)
    transport = httpx.ASGITransport(app=app, client=("127.0.0.1", 0))
    async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1") as client:
        login = await client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": test_key})
        login.raise_for_status()
        peer = login.json()
        account_id = peer["accountID"]
        accepted = await client.request("DELETE", "/v1/me", json={"expectedAccountID": account_id, "confirm": True},
                                        headers={"Authorization": "Bearer " + peer["accessToken"],
                                                 "Idempotency-Key": str(uuid4())})
        accepted.raise_for_status()
    with connect(settings) as db:
        if not run_account_deletions(db, settings):
            raise RuntimeError("The fixture account was not deleted")
        expired = db.execute("UPDATE sessions SET expires_at=now()-interval '1 day' WHERE account_id=%s", (account_id,))
        cleanup_identity(db)
        if expired.rowcount < 2 or db.execute("SELECT 1 FROM sessions WHERE account_id=%s", (account_id,)).fetchone():
            raise RuntimeError("Expected both simulator and peer sessions to be pruned")
    evidence.update(accountID=account_id, prunedSessions=expired.rowcount)
    return evidence


@app.get("/fixture/evidence")
def fixture_evidence(request: Request):
    if not request.client or request.client.host != "127.0.0.1":
        raise APIError(404, "FIXTURE_UNAVAILABLE")
    return evidence
