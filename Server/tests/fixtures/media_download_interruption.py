"""Interrupt a loopback recording download, then delete it while sync is unavailable."""

from asyncio import Lock
from contextlib import asynccontextmanager
from datetime import UTC, datetime
from hashlib import sha256
import os
from pathlib import Path
from urllib.parse import urlsplit
from uuid import UUID, uuid4

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse, StreamingResponse
import httpx


UPSTREAM = os.environ.get("MOLA_TEST_MEDIA_UPSTREAM", "http://127.0.0.1:8796")
SUBJECT = os.environ["MOLA_TEST_MEDIA_SUBJECT"]
TEST_KEY = os.environ["MOLA_LOCAL_TEST_KEY"]
origin = urlsplit(UPSTREAM)
if origin.scheme != "http" or origin.hostname != "127.0.0.1" or not origin.port or origin.path not in {"", "/"}:
    raise RuntimeError("The media fixture requires an isolated loopback service")

TITLE = "换机恢复示例录音"
AUDIO = Path(__file__).resolve().parents[3] / "Mola" / "Assets" / "SeedAudio" / "plural-studio.m4a"
lock = Lock()
evidence = {
    "downloads": 0, "truncatedFirst": False, "deletedDuringTransfer": False,
    "rejectedStatusChecks": 0, "blockedSyncRequests": 0,
}


async def sign_in(client):
    response = await client.post("/v1/auth/local", json={"subject": SUBJECT}, headers={"X-Mola-Test-Key": TEST_KEY})
    response.raise_for_status()
    account = response.json()
    return account["accountID"], {"Authorization": "Bearer " + account["accessToken"]}


def recording_id(attempt_id):
    names = ("recording-media", str(attempt_id).upper())
    encoded = "".join(f"{len(name)}:{name}" for name in names).encode()
    digest = bytearray(sha256(encoded).digest()[:16])
    digest[6] = (digest[6] & 0x0F) | 0x80
    digest[8] = (digest[8] & 0x3F) | 0x80
    return str(UUID(bytes=bytes(digest)))


@asynccontextmanager
async def prepare(app):
    data = AUDIO.read_bytes()
    fingerprint = sha256(data).hexdigest()
    recorded_at = (datetime.now(UTC) - datetime(2001, 1, 1, tzinfo=UTC)).total_seconds()
    attempt_id = str(uuid4())
    media_id = recording_id(attempt_id)
    async with httpx.AsyncClient(base_url=UPSTREAM, follow_redirects=False, trust_env=False) as client:
        account_id, headers = await sign_in(client)
        attempt = {"id": attempt_id, "profileID": account_id, "mode": "study", "date": recorded_at, "duration": 5.375782,
                   "sha256": fingerprint, "cue": {"id": "fixture-cloud-recording", "version": 1, "title": TITLE,
                                                  "prompt": "Describe a place to study.", "points": ["Where it is"]}}
        activity = {"id": attempt_id, "kind": "speaking", "title": TITLE, "detail": "本机联调样本",
                    "date": recorded_at, "context": "practice"}
        operations = [{"opID": str(uuid4()), "entityType": entity, "entityID": attempt_id, "command": "append",
                       "schemaVersion": 1, "payload": {"recordKind": kind, "value": value}}
                      for entity, kind, value in (("attempt", "speaking.attempts", attempt), ("studyActivity", "activity", activity))]
        receipt = await client.post("/v1/sync/push", headers=headers, json={
            "protocolVersion": 1, "expectedAccountID": account_id, "clientInstanceID": str(uuid4()), "operations": operations,
        })
        receipt.raise_for_status()
        if any(result["status"] != "applied" for result in receipt.json()["results"]):
            raise RuntimeError("The fixture's speaking records were not committed")
        upload = await client.post("/v1/media/uploads", headers=headers, json={
            "mediaID": media_id, "attemptID": attempt_id, "contentType": "audio/mp4", "byteCount": len(data), "sha256": fingerprint,
        })
        upload.raise_for_status()
        result = await client.put(upload.json()["uploadPath"], content=data, headers={"Content-Type": "audio/mp4"})
        result.raise_for_status()
        ready = await client.post(f"/v1/media/{media_id}/complete", headers=headers)
        ready.raise_for_status()
        if ready.json()["status"] != "ready":
            raise RuntimeError("The fixture's media did not become ready")
    app.state.media_id = media_id
    yield


app = FastAPI(lifespan=prepare, docs_url=None, redoc_url=None, openapi_url=None)


@app.get("/fixture/evidence")
def download_evidence():
    return {**evidence, "mediaID": app.state.media_id}


@app.api_route("/v1/{route:path}", methods=["GET", "POST", "PUT", "DELETE"])
async def forward(route: str, request: Request):
    if route.startswith("sync/") and evidence["deletedDuringTransfer"]:
        evidence["blockedSyncRequests"] += 1
        return JSONResponse({"code": "SERVICE_UNAVAILABLE", "retryable": True}, status_code=503)
    headers = {name: value for name, value in request.headers.items() if name in {
        "authorization", "content-type", "x-mola-test-key", "idempotency-key",
    }}
    async with httpx.AsyncClient(base_url=UPSTREAM, follow_redirects=False, trust_env=False) as client:
        reply = await client.request(request.method, "/v1/" + route, params=request.query_params,
                                     headers=headers, content=await request.body())
        if request.method == "GET":
            async with lock:
                if route.startswith("media/object-download/") and reply.status_code == 200:
                    evidence["downloads"] += 1
                    if evidence["downloads"] == 1:
                        evidence["truncatedFirst"] = True
                        return StreamingResponse(iter((reply.content[:len(reply.content) // 2],)),
                                                 media_type=reply.headers.get("content-type"),
                                                 headers={"Content-Length": str(len(reply.content))})
                    if evidence["downloads"] == 3:
                        _, peer_headers = await sign_in(client)
                        deletion = await client.delete(f"/v1/media/{app.state.media_id}", headers=peer_headers)
                        deletion.raise_for_status()
                        evidence["deletedDuringTransfer"] = True
                if route == f"media/{app.state.media_id}" and reply.status_code == 410:
                    evidence["rejectedStatusChecks"] += 1
    return Response(reply.content, status_code=reply.status_code, media_type=reply.headers.get("content-type"))
