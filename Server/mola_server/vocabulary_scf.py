"""Tencent SCF Function URL entry point for personal vocabulary downloads."""

import base64
import hashlib
import hmac
import json
import os
import re
from functools import lru_cache
from pathlib import Path

from .errors import APIError
from .vocabulary_cos_signing import make_signer, release_objects, sign_links

ROUTE = "/v1/vocabulary/media-links"
BEARER = re.compile(r"Bearer ([a-zA-Z0-9_-]{43})", re.IGNORECASE)
DIGEST = re.compile(r"[a-f0-9]{64}")
MAX_BODY_BYTES = 16_384


@lru_cache(maxsize=1)
def published_release():
    return release_objects(Path(__file__).with_name("VocabularyRemoteIndex.json"))


def response(status, body):
    return {"statusCode": status, "headers": {"Content-Type": "application/json", "Cache-Control": "no-store"},
            "body": json.dumps(body, separators=(",", ":"))}


def main_handler(event, context):
    if event.get("path") != ROUTE:
        return response(404, {"code": "NOT_FOUND"})
    if event.get("httpMethod") != "POST":
        return response(405, {"code": "METHOD_NOT_ALLOWED"})

    digest = os.environ.get("MOLA_VOCAB_ACCESS_DIGEST", "")
    if not DIGEST.fullmatch(digest):
        return response(503, {"code": "VOCABULARY_COS_UNAVAILABLE"})
    headers = {key.lower(): value for key, value in (event.get("headers") or {}).items()}
    authorization = BEARER.fullmatch(headers.get("authorization") or "")
    if not authorization or not hmac.compare_digest(hashlib.sha256(authorization[1].encode()).hexdigest(), digest):
        return response(401, {"code": "VOCABULARY_ACCESS_REQUIRED"})

    raw = event.get("body")
    try:
        if not isinstance(raw, str) or len(raw) > MAX_BODY_BYTES:
            raise ValueError
        body = json.loads(base64.b64decode(raw, validate=True) if event.get("isBase64Encoded") else raw)
        version, objects = body["version"], body["objects"]
        if (not isinstance(version, str) or not 1 <= len(version) <= 121
                or not isinstance(objects, list) or not 1 <= len(objects) <= 64
                or any(not isinstance(name, str) or not 1 <= len(name) <= 200 for name in objects)):
            raise ValueError
    except (KeyError, ValueError, TypeError, RecursionError):
        return response(400, {"code": "INVALID_VOCABULARY_REQUEST"})

    try:
        token = os.environ["TENCENTCLOUD_SESSIONTOKEN"]
        if not token:
            raise ValueError
        signer = make_signer(os.environ["MOLA_VOCAB_COS_BUCKET"], os.environ["MOLA_VOCAB_COS_REGION"],
                             published_release(), os.environ["TENCENTCLOUD_SECRETID"],
                             os.environ["TENCENTCLOUD_SECRETKEY"], token)
        return response(200, sign_links(signer, version, objects))
    except APIError as error:
        return response(error.status, {"code": error.code})
    except (KeyError, OSError, ValueError):
        return response(503, {"code": "VOCABULARY_COS_UNAVAILABLE"})
