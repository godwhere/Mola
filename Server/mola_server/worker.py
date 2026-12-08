from argparse import ArgumentParser
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
import logging
import time
from uuid import UUID, uuid4

from psycopg.types.json import Jsonb

from .assessment.models import FIELDS, PURPOSE, input_hash
from .assessment.provider import Dispatch, Outcome, assess, validate_feedback
from .assessment.service import finish_job, terminate_job
from .config import Settings
from .database import connect
from .errors import APIError
from .identity import lock_active_account
from .usage import ACTIVE_JOB_STATES, finalize_reservations, ledger_environment


LEASE = timedelta(seconds=90)
MAX_UNKNOWN_LIFETIME = timedelta(hours=24)
UNKNOWN_REVIEW_INTERVAL = timedelta(minutes=5)
LOG = logging.getLogger(__name__)
Clock = Callable[[], datetime]


def utc_now() -> datetime:
    return datetime.now(UTC)


@dataclass(frozen=True, slots=True)
class Claim:
    id: UUID
    account_id: UUID
    lease_epoch: int
    environment: str


def claim_job(db, environment: str, now: datetime) -> Claim | None:
    """Take a short job-only lease. A pre-dispatch crash leaves it safe to reclaim."""
    with db.transaction():
        row = db.execute(
            """
            WITH next_job AS (
                SELECT id FROM assessment_jobs
                WHERE environment = %s AND execution_state = 'queued' AND queue_deadline > %s
                  AND (lease_expires_at IS NULL OR lease_expires_at <= %s)
                ORDER BY created_at, id LIMIT 1 FOR UPDATE SKIP LOCKED
            )
            UPDATE assessment_jobs j SET lease_epoch = j.lease_epoch + 1, lease_expires_at = %s, updated_at = %s
            FROM next_job WHERE j.id = next_job.id
            RETURNING j.id, j.account_id, j.lease_epoch, j.environment
            """,
            (environment, now, now, now + LEASE, now),
        ).fetchone()
        return Claim(**row) if row else None


def _active_account(db, account_id) -> bool:
    try:
        lock_active_account(db, account_id)
    except APIError:
        return False
    return True


def _get_job(db, identity, account_id, environment):
    return db.execute(
        "SELECT * FROM assessment_jobs WHERE id = %s AND account_id = %s AND environment = %s FOR UPDATE",
        (identity, account_id, environment),
    ).fetchone()


def _lease_matches(job, epoch, state, now):
    return (
        job is not None and job["execution_state"] == state and job["lease_epoch"] == epoch
        and job["lease_expires_at"] is not None and job["lease_expires_at"] > now
    )


def _timestamp(value: datetime | Clock) -> datetime:
    return value() if callable(value) else value


def _delivery_input(db, job):
    selected = db.execute(
        """
        SELECT i.*, c.revoked_at AS consent_revoked_at, c.recipient_id AS consent_recipient,
               c.purpose, c.fields, c.media_ids, c.routing_fingerprint AS consent_route,
               c.attempt_id AS consent_attempt, c.input_hash AS consent_hash,
               c.task_kind AS consent_task, c.policy_version AS consent_version
        FROM assessment_inputs i JOIN assessment_consents c ON i.consent_id = c.id
        WHERE i.id = %s AND i.account_id = %s AND i.environment = %s AND c.account_id = i.account_id
          AND c.environment = i.environment AND c.id = %s
        """,
        (job["input_id"], job["account_id"], job["environment"], job["consent_id"]),
    ).fetchone()
    if (
        selected is None or selected["purged_at"] or selected["consent_revoked_at"]
        or selected["input_hash"] != job["input_hash"] or selected["consent_hash"] != job["input_hash"]
        or selected["attempt_id"] != job["attempt_id"] or selected["consent_attempt"] != job["attempt_id"]
        or selected["task_kind"] != job["task_kind"] or selected["consent_task"] != job["task_kind"]
        or selected["policy_version"] != job["policy_version"] or selected["consent_version"] != job["policy_version"]
        or selected["content_version"] != job["content_version"] or selected["consent_route"] != job["routing_fingerprint"]
        or selected["consent_recipient"] != job["recipient_id"] or selected["purpose"] != PURPOSE[job["task_kind"]]
        or selected["fields"] != FIELDS or selected["media_ids"] != []
    ):
        return None
    actual = input_hash(task_kind=selected["task_kind"], attempt_id=selected["attempt_id"],
                        content_id=selected["content_id"], content_version=selected["content_version"],
                        revision_id=selected["revision_id"], prompt=selected["prompt"], text=selected["response_text"])
    return selected if actual == job["input_hash"] else None


def prepare_dispatch(db, claim: Claim, now: datetime | Clock) -> Dispatch | None:
    """Persist a single logical upstream attempt before the worker can use the network."""
    with db.transaction():
        if not _active_account(db, claim.account_id):
            return None
        job = _get_job(db, claim.id, claim.account_id, claim.environment)
        now = _timestamp(now)
        if not _lease_matches(job, claim.lease_epoch, "queued", now):
            return None
        if job["queue_deadline"] <= now:
            terminate_job(db, job, "expired", "queue_expired", now)
            return None
        selected = _delivery_input(db, job)
        if selected is None:
            terminate_job(db, job, "failed", "input_not_ready", now)
            return None
        upstream_key = f"mola-assessment-{claim.id}"
        db.execute(
            """
            INSERT INTO assessment_provider_attempts
                (id, job_id, recipient_id, model, input_hash, upstream_key, state, created_at, updated_at)
            VALUES (%s, %s, %s, %s, %s, %s, 'dispatching', %s, %s)
            """,
            (uuid4(), claim.id, job["recipient_id"], job["provider_model"], job["input_hash"], upstream_key, now, now),
        )
        db.execute(
            """
            UPDATE assessment_jobs SET execution_state = 'dispatching', lease_expires_at = %s, updated_at = %s
            WHERE id = %s
            """,
            (now + LEASE, now, claim.id),
        )
        return Dispatch(
            job_id=claim.id, account_id=claim.account_id, lease_epoch=claim.lease_epoch, environment=claim.environment,
            task_kind=job["task_kind"], recipient_id=job["recipient_id"], model=job["provider_model"],
            input_hash=job["input_hash"], upstream_key=upstream_key, prompt_version=job["prompt_version"],
            rubric_version=job["rubric_version"], prompt=selected["prompt"], text=selected["response_text"],
        )


def start_dispatch(db, work: Dispatch, now: datetime | Clock) -> bool:
    with db.transaction():
        if not _active_account(db, work.account_id):
            return False
        job = _get_job(db, work.job_id, work.account_id, work.environment)
        now = _timestamp(now)
        if not _lease_matches(job, work.lease_epoch, "dispatching", now):
            return False
        db.execute(
            "UPDATE assessment_jobs SET execution_state = 'running', updated_at = %s, lease_expires_at = %s WHERE id = %s",
            (now, now + LEASE, work.job_id),
        )
        db.execute(
            "UPDATE assessment_provider_attempts SET state = 'running', started_at = %s, updated_at = %s WHERE job_id = %s",
            (now, now, work.job_id),
        )
        return True


def _hold_unknown(db, job, now):
    attempt = db.execute(
        "SELECT created_at FROM assessment_provider_attempts WHERE job_id = %s", (job["id"],),
    ).fetchone()
    deadline = attempt["created_at"] + MAX_UNKNOWN_LIFETIME
    if now >= deadline:
        terminate_job(db, job, "expired", "outcome_unknown", now)
        return
    db.execute(
        """
        UPDATE assessment_jobs SET execution_state = 'outcomeUnknown', metering_state = 'held',
            lease_epoch = lease_epoch + 1, lease_expires_at = NULL, next_review_at = %s,
            resolution_deadline = %s, updated_at = %s, error_code = 'outcome_unknown'
        WHERE id = %s
        """,
        (min(now + UNKNOWN_REVIEW_INTERVAL, deadline), deadline, now, job["id"]),
    )
    db.execute(
        """
        UPDATE assessment_provider_attempts
        SET state = 'outcomeUnknown', updated_at = %s, error_code = 'outcome_unknown' WHERE job_id = %s
        """,
        (now, job["id"]),
    )


def _record_observation(db, work, outcome, elapsed_ms, observed_at) -> bool:
    values = {
        "job": work.job_id, "owner": work.account_id, "environment": work.environment,
        "task": work.task_kind, "recipient": work.recipient_id, "model": work.model,
        "input_hash": work.input_hash, "upstream_key": work.upstream_key,
        "prompt_version": work.prompt_version, "rubric_version": work.rubric_version,
        "request": outcome.provider_request_id, "input": outcome.input_tokens, "output": outcome.output_tokens,
        "cached": outcome.cached_input_tokens, "outcome": outcome.state, "error": outcome.error_code,
        "elapsed": elapsed_ms, "observed": observed_at,
    }
    return db.execute(
        """
        UPDATE assessment_provider_attempts a
        SET provider_request_id = COALESCE(a.provider_request_id, %(request)s),
            input_tokens = COALESCE(a.input_tokens, %(input)s), output_tokens = COALESCE(a.output_tokens, %(output)s),
            cached_input_tokens = COALESCE(a.cached_input_tokens, CASE
                WHEN a.input_tokens IS NULL OR a.input_tokens = %(input)s THEN %(cached)s::integer END),
            elapsed_ms = COALESCE(a.elapsed_ms, %(elapsed)s), observed_at = COALESCE(a.observed_at, %(observed)s),
            provider_outcome = COALESCE(a.provider_outcome, %(outcome)s),
            provider_error_code = CASE WHEN a.provider_outcome IS NULL THEN %(error)s ELSE a.provider_error_code END
        FROM assessment_jobs j
        WHERE j.id = %(job)s AND a.job_id = j.id AND j.account_id = %(owner)s AND j.environment = %(environment)s
          AND j.task_kind = %(task)s AND j.recipient_id = %(recipient)s AND j.provider_model = %(model)s
          AND j.prompt_version = %(prompt_version)s AND j.rubric_version = %(rubric_version)s
          AND j.input_hash = %(input_hash)s AND a.input_hash = %(input_hash)s AND a.upstream_key = %(upstream_key)s
        """,
        values,
    ).rowcount == 1


def complete_dispatch(db, work: Dispatch, outcome: Outcome, now: datetime | Clock, elapsed_ms: int = 0) -> None:
    # Save the observation and any pending result before delivery can roll back.
    with db.transaction():
        job = _get_job(db, work.job_id, work.account_id, work.environment) if _active_account(db, work.account_id) else None
        observed_at = _timestamp(now)
        if not _record_observation(db, work, outcome, elapsed_ms, observed_at):
            return
        if (_lease_matches(job, work.lease_epoch, "running", observed_at)
                and outcome.state != "outcomeUnknown" and job["pending_result"] is None):
            result = _prepare_result(db, job, work, outcome)
            db.execute("UPDATE assessment_jobs SET pending_result = %s WHERE id = %s", (Jsonb(result), job["id"]))

    with db.transaction():
        if not _active_account(db, work.account_id):
            return
        job = _get_job(db, work.job_id, work.account_id, work.environment)
        if job is None or job["execution_state"] != "running" or job["lease_epoch"] != work.lease_epoch:
            return
        now = _timestamp(now)
        if job["pending_result"] is not None:
            _deliver_pending_result(db, job, now)
        else:
            _hold_unknown(db, job, now)


def _prepare_result(db, job, work, outcome):
    if outcome.state == "failed":
        return {"state": "failed", "code": outcome.error_code or "provider_unavailable"}
    selected = _delivery_input(db, job)
    if selected is None or selected["prompt"] != work.prompt or selected["response_text"] != work.text:
        return {"state": "cancelled", "code": "input_not_ready"}
    notes = validate_feedback(outcome.payload, job["task_kind"], selected["response_text"])
    if notes is None:
        return {"state": "failed", "code": "invalid_provider_response"}
    return {"state": "succeeded", "notes": notes}


def _deliver_pending_result(db, job, now):
    result = job["pending_result"]
    if result["state"] != "succeeded":
        terminate_job(db, job, result["state"], result["code"], now)
        return
    selected = _delivery_input(db, job)
    if selected is None:
        terminate_job(db, job, "cancelled", "input_not_ready", now)
        return
    notes = result["notes"]
    if not finalize_reservations(db, job, "settled", now):
        terminate_job(db, job, "cancelled", "entitlements_revoked", now)
        return
    report = {
        "mode": "textOnly",
        "notes": notes,
        "coverage": {
            "dimensions": list(dict.fromkeys(note["dimension"] for note in notes)),
            "notEvaluated": ["pronunciation"] if job["task_kind"] == "speaking" else [],
        },
        "provenance": {
            "schemaVersion": 1,
            "attemptID": str(job["attempt_id"]),
            "inputHash": job["input_hash"],
            "contentID": selected["content_id"],
            "contentVersion": job["content_version"],
            "revisionID": str(selected["revision_id"]) if selected["revision_id"] else None,
            "providerID": job["recipient_id"],
            "model": job["provider_model"],
            "policyVersion": job["policy_version"],
            "rubricVersion": job["rubric_version"],
            "promptVersion": job["prompt_version"],
        },
    }
    finish_job(db, job, "succeeded", "settled", now, report=report)


def sweep_jobs(db, environment: str, now: datetime, limit: int = 100) -> None:
    candidates = db.execute(
        """
        SELECT id, account_id FROM assessment_jobs WHERE environment = %s AND (
            pending_result IS NOT NULL
            OR (execution_state = 'queued' AND queue_deadline <= %s)
            OR (execution_state IN ('dispatching', 'running') AND lease_expires_at <= %s)
            OR (execution_state = 'outcomeUnknown' AND next_review_at <= %s)
        ) ORDER BY updated_at, id LIMIT %s
        """,
        (environment, now, now, now, limit),
    ).fetchall()
    for candidate in candidates:
        with db.transaction():
            if not _active_account(db, candidate["account_id"]):
                continue
            job = _get_job(db, candidate["id"], candidate["account_id"], environment)
            if job is not None:
                _reconcile_job(db, job, now)


def _reconcile_job(db, job, now):
    state = job["execution_state"]
    if job["pending_result"] is not None:
        _deliver_pending_result(db, job, now)
    elif state == "queued" and job["queue_deadline"] <= now:
        terminate_job(db, job, "expired", "queue_expired", now)
    elif state in {"dispatching", "running"} and job["lease_expires_at"] <= now:
        _hold_unknown(db, job, now)
    elif state == "outcomeUnknown" and job["resolution_deadline"] <= now:
        terminate_job(db, job, "expired", "outcome_unknown", now)
    elif state == "outcomeUnknown" and job["next_review_at"] <= now:
        # This adapter has no verified request-status lookup. Keep the original attempt for reconciliation.
        db.execute("UPDATE assessment_jobs SET next_review_at = resolution_deadline WHERE id = %s", (job["id"],))


def purge_expired_inputs(db, environment: str, now: datetime, limit: int = 100) -> None:
    active = list(ACTIVE_JOB_STATES)
    candidates = db.execute(
        """
        SELECT i.id, i.account_id FROM assessment_inputs i
        WHERE i.environment = %s AND i.purged_at IS NULL AND i.expires_at <= %s
          AND NOT EXISTS (SELECT 1 FROM assessment_jobs j WHERE j.input_id = i.id AND j.execution_state = ANY(%s))
        ORDER BY i.expires_at, i.id LIMIT %s
        """,
        (environment, now, active, limit),
    ).fetchall()
    for candidate in candidates:
        with db.transaction():
            if not _active_account(db, candidate["account_id"]):
                continue
            db.execute(
                """
                UPDATE assessment_inputs i SET prompt = NULL, response_text = NULL, purged_at = %s
                WHERE i.id = %s AND i.account_id = %s AND i.purged_at IS NULL AND i.expires_at <= %s
                  AND NOT EXISTS (SELECT 1 FROM assessment_jobs j WHERE j.input_id = i.id AND j.execution_state = ANY(%s))
                """,
                (now, candidate["id"], candidate["account_id"], now, active),
            )


def run_once(db, environment: str, *, provider=assess, clock=utc_now) -> bool:
    sweep_jobs(db, environment, clock())
    purge_expired_inputs(db, environment, clock())
    claim = claim_job(db, environment, clock())
    if claim is None:
        return False
    work = prepare_dispatch(db, claim, clock)
    if work is None or not start_dispatch(db, work, clock):
        return True
    started = time.monotonic()
    try:
        outcome = provider(work)
    except Exception as error:
        # Provider invocation was already stamped. A local failure cannot justify another paid request.
        LOG.warning("Assessment provider interrupted", extra={"job_id": str(work.job_id), "error_type": type(error).__name__})
        outcome = Outcome("outcomeUnknown", "outcome_unknown")
    elapsed = min(2_147_483_647, int((time.monotonic() - started) * 1_000))
    complete_dispatch(db, work, outcome, clock, elapsed)
    return True


def _run_account_deletion(settings):
    from .identity import run_account_deletions

    with connect(settings) as db:
        return run_account_deletions(db, settings)


def _run_media_cleanup(settings):
    from .media import run_media_cleanup

    with connect(settings) as db:
        return run_media_cleanup(db, settings)


def _run_commerce(settings):
    from .commerce import run_commerce_worker_iteration

    return run_commerce_worker_iteration(settings)


def _run_assessment(settings):
    with connect(settings) as db:
        return run_once(db, ledger_environment(settings.environment))


def _compact_identity(settings):
    from .identity import cleanup_identity

    with connect(settings) as db:
        cleanup_identity(db)
    return False


def _compact_sync(settings):
    from .sync import cleanup_sync

    with connect(settings) as db:
        cleanup_sync(db)
    return False


def run_worker_iteration(settings: Settings, *, maintenance: bool = False) -> bool:
    jobs = [
        ("account deletion", _run_account_deletion),
        ("media cleanup", _run_media_cleanup),
        ("commerce", _run_commerce),
        ("assessment", _run_assessment),
    ]
    if maintenance:
        jobs.extend([("identity retention", _compact_identity), ("sync retention", _compact_sync)])
    processed = False
    for name, operation in jobs:
        try:
            processed = operation(settings) or processed
        except Exception as error:
            LOG.warning("Managed worker subsystem failed", extra={"subsystem": name, "error_type": type(error).__name__})
    return processed


def main():
    parser = ArgumentParser(description="Process durable Mola account, media, commerce and assessment jobs")
    parser.add_argument("--once", action="store_true", help="Run one worker iteration and retention maintenance")
    options = parser.parse_args()
    logging.basicConfig(level=logging.INFO)
    settings = Settings.from_env()
    if options.once:
        run_worker_iteration(settings, maintenance=True)
        return
    next_maintenance = 0.0
    while True:
        now = time.monotonic()
        maintenance = now >= next_maintenance
        if maintenance:
            next_maintenance = now + 60
        processed = run_worker_iteration(settings, maintenance=maintenance)
        if not processed:
            time.sleep(1)


if __name__ == "__main__":
    main()
