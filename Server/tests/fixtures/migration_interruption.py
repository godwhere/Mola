"""Loopback-only UI regression fixture. Drops a committed import reply after a peer edits its draft."""

from asyncio import Lock
import os
from urllib.parse import urlsplit
from uuid import uuid4

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
import httpx


UPSTREAM = os.environ.get("MOLA_TEST_IMPORT_UPSTREAM", "http://127.0.0.1:8792")
PEER_SUBJECT = os.environ["MOLA_TEST_IMPORT_SUBJECT"]
LOCAL_KEY = os.environ["MOLA_LOCAL_TEST_KEY"]
origin = urlsplit(UPSTREAM)
if origin.scheme != "http" or origin.hostname != "127.0.0.1" or not origin.port or origin.path not in {"", "/"}:
    raise RuntimeError("The migration fixture requires an isolated loopback service")

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
lock = Lock()
evidence = {"interrupted": False, "commitRequests": 0, "resumedCommittedReads": 0}


@app.get("/fixture/evidence")
def interruption_evidence():
    return evidence


async def edit_from_peer(client, account_id):
    login = await client.post("/v1/auth/local", json={"subject": PEER_SUBJECT}, headers={"X-Mola-Test-Key": LOCAL_KEY})
    login.raise_for_status()
    account = login.json()
    if account["accountID"] != account_id:
        raise RuntimeError("The peer must use the fixture account")
    headers = {"Authorization": "Bearer " + account["accessToken"]}
    response = await client.get("/v1/sync/pull", headers=headers)
    response.raise_for_status()
    draft = next(change for change in response.json()["changes"] if change["entityType"] == "writingDraft")
    parent = draft["payload"]["headRevisionID"]
    essay = "The peer recommends desks for group study."
    value = draft["payload"]["value"]
    value["input"]["essay"] = essay
    changes = {"protocolVersion": 1, "expectedAccountID": account_id, "clientInstanceID": str(uuid4()),
               "operations": [{"opID": str(uuid4()), "entityType": "writingDraft", "entityID": draft["entityID"],
                               "command": "appendRevision", "baseRevision": draft["serverRevision"], "schemaVersion": 1,
                               "payload": {"recordKind": "writingDrafts", "value": value, "text": essay,
                                           "parentRevisionID": parent, "revisionID": str(uuid4())}}]}
    reply = await client.post("/v1/sync/push", json=changes, headers=headers)
    reply.raise_for_status()
    if reply.json()["results"][0]["status"] != "applied":
        raise RuntimeError("The peer edit was not committed")


@app.api_route("/v1/{route:path}", methods=["GET", "POST", "PUT", "DELETE"])
async def forward(route: str, request: Request):
    headers = {name: value for name, value in request.headers.items() if name in {
        "authorization", "content-type", "x-mola-test-key", "x-chunk-sha256", "idempotency-key",
    }}
    async with httpx.AsyncClient(base_url=UPSTREAM, follow_redirects=False, trust_env=False) as client:
        upstream = await client.request(request.method, "/v1/" + route, params=request.query_params,
                                        headers=headers, content=await request.body())
        route_parts = route.split("/")
        if route_parts[0] == "profile-imports" and upstream.status_code == 200:
            async with lock:
                if request.method == "POST" and len(route_parts) == 3 and route_parts[2] == "commit":
                    evidence["commitRequests"] += 1
                    if not evidence["interrupted"] and upstream.json()["status"] == "committed":
                        profile = await client.get("/v1/me", headers=headers)
                        profile.raise_for_status()
                        await edit_from_peer(client, profile.json()["accountID"])
                        evidence["interrupted"] = True
                        return JSONResponse({"code": "SERVICE_UNAVAILABLE", "retryable": True}, status_code=503)
                elif request.method == "GET" and len(route_parts) == 2 and evidence["interrupted"]:
                    if upstream.json()["status"] == "committed":
                        evidence["resumedCommittedReads"] += 1
        return Response(upstream.content, status_code=upstream.status_code,
                        media_type=upstream.headers.get("content-type"))
