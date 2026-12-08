"""Loopback fixture for changing a local assessment disclosure while an alert is open."""

from dataclasses import replace
from datetime import UTC, datetime
from hmac import compare_digest
import os
from uuid import UUID

from fastapi import Request
from fastapi.testclient import TestClient

from mola_server import assessment, identity, usage
from mola_server.api import create_app
from mola_server.assessment.models import configured_policy
from mola_server.config import Settings
from mola_server.database import connect
from mola_server.errors import APIError


settings = Settings.from_env()
test_key = os.environ["MOLA_LOCAL_TEST_KEY"]
subject = os.environ["MOLA_TEST_DISCLOSURE_SUBJECT"]
policy = configured_policy(settings)
if (settings.environment != "local" or settings.sync_enabled or policy is None
        or policy.recipient_id != "mola-fixture" or not subject.startswith("disclosure-qa-")):
    raise RuntimeError("Use an isolated local assessment fixture account with learning sync disabled")

app = create_app(settings)


def test_policy(_settings):
    return policy


assessment.configured_policy = test_policy
input_posts = 0


@app.middleware("http")
async def count_inputs(request: Request, call_next):
    global input_posts
    if request.method == "POST" and request.url.path == "/v1/assessment-inputs":
        input_posts += 1
    return await call_next(request)


@app.api_route("/fixture/disclosure", methods=["GET", "POST"])
def disclosure(request: Request):
    global policy
    provided = request.headers.get("X-Mola-Test-Key", "").encode()
    if not request.client or request.client.host != "127.0.0.1" or not compare_digest(provided, test_key.encode()):
        raise APIError(404, "FIXTURE_UNAVAILABLE")
    if request.method == "POST":
        policy = replace(policy, recipient_retention="联调服务更新后的保留说明。")
    with connect(settings) as db:
        counts = db.execute(
            """SELECT (SELECT count(*) FROM assessment_consents WHERE account_id=%s) AS consents,
                      (SELECT count(*) FROM assessment_inputs WHERE account_id=%s) AS inputs,
                      (SELECT count(*) FROM assessment_jobs WHERE account_id=%s) AS jobs""",
            (owner, owner, owner),
        ).fetchone()
    return {**counts, "inputPosts": input_posts}


with TestClient(app, client=("127.0.0.1", 0)) as client:
    login = client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": test_key})
    login.raise_for_status()
    owner = UUID(login.json()["accountID"])
with connect(settings) as db, db.transaction():
    identity.lock_active_account(db, owner)
    usage.grant_credits(db, owner, "sandbox", source_kind="starter", source_id="consent-scope-fixture",
                        units=1, valid_from=datetime.now(UTC))
