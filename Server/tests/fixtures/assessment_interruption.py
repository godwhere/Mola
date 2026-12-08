"""Loopback-only regression fixture that drops one saved assessment input reply."""

from asyncio import Lock
import os
from urllib.parse import urlsplit

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
import httpx


UPSTREAM = os.environ.get("MOLA_TEST_ASSESSMENT_UPSTREAM", "http://127.0.0.1:8794")
origin = urlsplit(UPSTREAM)
if origin.scheme != "http" or origin.hostname != "127.0.0.1" or not origin.port or origin.path not in {"", "/"}:
    raise RuntimeError("The assessment fixture requires an isolated loopback service")

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
lock = Lock()
evidence = {"interrupted": False, "uploadedInputs": 0, "acceptedJobs": 0}


@app.get("/fixture/evidence")
def interruption_evidence():
    return evidence


@app.api_route("/v1/{route:path}", methods=["GET", "POST", "PUT", "DELETE"])
async def forward(route: str, request: Request):
    headers = {name: value for name, value in request.headers.items() if name in {
        "authorization", "content-type", "x-mola-test-key", "idempotency-key",
    }}
    async with httpx.AsyncClient(base_url=UPSTREAM, follow_redirects=False, trust_env=False) as client:
        upstream = await client.request(request.method, "/v1/" + route, params=request.query_params,
                                        headers=headers, content=await request.body())
    if request.method == "POST":
        async with lock:
            if route == "assessment-inputs" and upstream.status_code == 201:
                evidence["uploadedInputs"] += 1
                if not evidence["interrupted"]:
                    evidence["interrupted"] = True
                    return JSONResponse({"code": "SERVICE_UNAVAILABLE", "retryable": True}, status_code=503)
            if route == "assessment-jobs" and upstream.status_code == 202:
                evidence["acceptedJobs"] += 1
    return Response(upstream.content, status_code=upstream.status_code, media_type=upstream.headers.get("content-type"))
