import os
from uuid import uuid4

import psycopg
from fastapi import Depends, FastAPI, Request
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException

from .config import Settings
from .database import get_db
from .errors import APIError


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or Settings.from_env()
    app = FastAPI(title="雅思魔啦 Managed API", version="1.0")
    app.state.settings = settings

    # Kept local to the factory so module fixtures can test domain code independently.
    from . import assessment, commerce, identity, media, sync, usage, vocabulary_cos
    from .assessment.models import configured_policy

    app.state.vocabulary_cos = vocabulary_cos.from_environment()
    for module in (identity, sync, media, assessment, usage, commerce, vocabulary_cos):
        app.include_router(module.router)

    @app.middleware("http")
    async def identify(request: Request, call_next):
        request.state.request_id = str(uuid4())
        response = await call_next(request)
        response.headers["X-Request-ID"] = request.state.request_id
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.exception_handler(APIError)
    async def business_error(request: Request, error: APIError):
        return error_response(request, error.status, error.code, error.retryable, error.details)

    @app.exception_handler(RequestValidationError)
    async def invalid_request(request: Request, error: RequestValidationError):
        locations = [
            {"field": ".".join(str(part) for part in item["loc"]), "type": item["type"]}
            for item in error.errors()[:8]
        ]
        return error_response(request, 422, "INVALID_REQUEST", details={"fields": locations})

    @app.exception_handler(HTTPException)
    async def http_error(request: Request, error: HTTPException):
        code = error.detail.get("code") if isinstance(error.detail, dict) else None
        response = error_response(request, error.status_code, code or f"HTTP_{error.status_code}")
        if error.headers:
            response.headers.update(error.headers)
        return response

    @app.exception_handler(psycopg.OperationalError)
    async def database_unavailable(request: Request, _error: psycopg.OperationalError):
        return error_response(request, 503, "DATABASE_UNAVAILABLE", retryable=True)

    @app.get("/healthz")
    def health(db: psycopg.Connection = Depends(get_db)):
        db.execute("SELECT 1").fetchone()
        return {"status": "ok"}

    @app.get("/v1/capabilities")
    def capabilities(request: Request, store=Depends(commerce.get_commerce)):
        signed_in = settings.identity_enabled
        signed_links = signed_in and identity.signing_configured()
        products = commerce.available_products(store, settings) if signed_in else []
        return {
            "apiVersion": 1,
            "environment": settings.environment,
            "identity": signed_in,
            "appleSignIn": identity.apple_sign_in_available(request),
            "developerSignIn": signed_in and settings.environment == "local" and len(os.getenv("MOLA_LOCAL_TEST_KEY", "").encode()) >= 16,
            "registration": signed_in and identity.registration_enabled(),
            "sync": signed_links and settings.sync_enabled,
            "syncWrites": signed_links and sync.writes_enabled(settings),
            "cloudRecordRemoval": signed_links,
            "media": signed_links and settings.media_enabled,
            "assessment": signed_in and configured_policy(settings) is not None,
            "commerce": signed_in and store is not None,
            "packs": any(item["plan"] == "credits" for item in products),
        }

    return app


def error_response(
    request: Request, status: int, code: str, retryable: bool = False, details: dict | None = None
) -> JSONResponse:
    request_id = getattr(request.state, "request_id", str(uuid4()))
    content = {
        "code": code,
        "messageKey": code.lower(),
        "requestID": request_id,
        "retryable": retryable,
    }
    if details:
        content["details"] = jsonable_encoder(details)
    return JSONResponse(content, status_code=status)
