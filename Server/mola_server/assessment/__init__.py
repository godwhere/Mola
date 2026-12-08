from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request

from ..database import get_db
from ..identity import lock_session_account, require_session
from ..usage import ledger_environment
from . import service
from .models import ConsentBody, InputBody, JobBody, configured_policy, idempotency_key
from .service import cancel_account_jobs


router = APIRouter(prefix="/v1", tags=["assessment"])


def _environment(request: Request) -> str:
    return ledger_environment(request.app.state.settings.environment)


@router.get("/assessment-options")
def assessment_options(request: Request, session=Depends(require_session), db=Depends(get_db)):
    policy = configured_policy(request.app.state.settings)
    if policy is not None:
        options = [{**policy.option(task), "routingFingerprint": policy.routing_fingerprint(task)}
                   for task in ("writing", "speaking")]
        return {"available": True, "options": options}
    scope = (session.account_id, _environment(request))
    with db.transaction():
        lock_session_account(db, session)
        history = db.execute(
            """SELECT (EXISTS (SELECT 1 FROM assessment_jobs WHERE account_id = %s AND environment = %s)
                    OR EXISTS (SELECT 1 FROM assessment_consents WHERE account_id = %s AND environment = %s)
                    OR EXISTS (SELECT 1 FROM usage_grants WHERE account_id = %s AND environment = %s)) AS found""",
            (*scope, *scope, *scope),
        ).fetchone()
    return {"available": False, "hasHistory": history["found"], "options": []}


@router.post("/consents", status_code=201)
def approve_consent(
    request: Request, body: ConsentBody, key=Depends(idempotency_key),
    session=Depends(require_session), db=Depends(get_db),
):
    return service.create_consent(db, session, _environment(request), configured_policy(request.app.state.settings), body, key)


@router.post("/consents/{consent_id}/revoke")
def revoke_consent(consent_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    return service.revoke_consent(db, session, _environment(request), consent_id)


@router.post("/assessment-inputs", status_code=201)
def assessment_input(
    request: Request, body: InputBody, key=Depends(idempotency_key),
    session=Depends(require_session), db=Depends(get_db),
):
    return service.create_input(db, session, _environment(request), configured_policy(request.app.state.settings), body, key)


@router.post("/assessment-jobs", status_code=202)
def start_job(
    request: Request, body: JobBody, key=Depends(idempotency_key),
    session=Depends(require_session), db=Depends(get_db),
):
    return service.create_job(db, session, _environment(request), configured_policy(request.app.state.settings), body, key)


@router.get("/assessment-jobs")
def job_list(
    request: Request, attemptID: UUID | None = None,
    inputHash: str | None = Query(None, pattern=r"^[0-9a-f]{64}$"), limit: int = Query(50, ge=1, le=100),
    session=Depends(require_session), db=Depends(get_db),
):
    return service.list_jobs(db, session, _environment(request), attempt_id=attemptID, input_hash=inputHash, limit=limit)


@router.get("/assessment-jobs/{job_id}")
def job_detail(job_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    return service.get_job(db, session, _environment(request), job_id)


@router.post("/assessment-jobs/{job_id}/cancel")
def job_cancel(job_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    return service.cancel_job(db, session, _environment(request), job_id)
