"""Loopback simulator fixture for editing a draft from a second account session."""

from hmac import compare_digest
import os
from uuid import uuid4

from fastapi import Request
import httpx

from mola_server.api import create_app
from mola_server.config import Settings
from mola_server.errors import APIError


settings = Settings.from_env()
subject = os.environ["MOLA_TEST_PAUSE_SUBJECT"]
test_key = os.environ["MOLA_LOCAL_TEST_KEY"]
if settings.environment != "local" or not settings.sync_enabled or not subject.startswith("sync-pause-qa-"):
    raise RuntimeError("Use an isolated loopback account with learning sync enabled")

app = create_app(settings)
counts = {"reads": 0, "pushes": 0}


@app.middleware("http")
async def count_device_sync(request: Request, call_next):
    if request.client and request.client.port != 0:
        path = request.url.path
        if path == "/v1/sync/push":
            counts["pushes"] += 1
        elif path == "/v1/sync/pull" or path.startswith("/v1/sync/snapshots"):
            counts["reads"] += 1
    return await call_next(request)


async def current_draft(client, headers):
    response = await client.get("/v1/sync/pull", headers=headers)
    response.raise_for_status()
    return next(
        (change for change in reversed(response.json()["changes"]) if change["entityType"] == "writingDraft"),
        None,
    )


@app.api_route("/fixture/draft", methods=["GET", "POST"])
async def draft_evidence(request: Request):
    given_key = request.headers.get("X-Mola-Test-Key", "").encode()
    if not request.client or request.client.host != "127.0.0.1" or not compare_digest(given_key, test_key.encode()):
        raise APIError(404, "FIXTURE_UNAVAILABLE")

    transport = httpx.ASGITransport(app=app, client=("127.0.0.1", 0))
    async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1") as client:
        login = await client.post("/v1/auth/local", json={"subject": subject}, headers={"X-Mola-Test-Key": test_key})
        login.raise_for_status()
        account = login.json()
        headers = {"Authorization": "Bearer " + account["accessToken"]}
        draft = await current_draft(client, headers)
        if not draft or not draft["payload"]:
            raise APIError(404, "FIXTURE_DRAFT_MISSING")

        if request.method == "POST":
            original = draft["payload"]
            value = original["value"]
            essay = "The peer recommends desks for group study."
            value["input"]["essay"] = essay
            operation = {
                "opID": str(uuid4()), "entityType": "writingDraft", "entityID": draft["entityID"],
                "command": "appendRevision", "baseRevision": draft["serverRevision"], "schemaVersion": 1,
                "payload": {"recordKind": "writingDrafts", "value": value, "text": essay,
                            "parentRevisionID": original["headRevisionID"], "revisionID": str(uuid4())},
            }
            reply = await client.post("/v1/sync/push", json={
                "protocolVersion": 1, "expectedAccountID": account["accountID"], "clientInstanceID": str(uuid4()),
                "operations": [operation],
            }, headers=headers)
            reply.raise_for_status()
            if reply.json()["results"][0]["status"] != "applied":
                raise RuntimeError("The peer edit was not committed")
            draft = await current_draft(client, headers)

    payload = draft["payload"]
    return {**counts, "text": payload["text"], "branches": [branch["text"] for branch in payload["branches"]]}
