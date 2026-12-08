from datetime import UTC, datetime, timedelta
from uuid import UUID, uuid4

from psycopg import sql
from psycopg.types.json import Jsonb

from ..errors import APIError
from ..identity import lock_session_account
from ..usage import ACTIVE_JOB_STATES, finalize_reservations, reserve_credits
from .models import FIELDS, INPUT_RETENTION_HOURS, PURPOSE, AssessmentPolicy, request_fingerprint, validate_input


INPUT_LIFETIME = timedelta(hours=INPUT_RETENTION_HOURS)
QUEUE_LIFETIME = timedelta(minutes=10)


def _existing(db, table, session, environment, key, fingerprint):
    row = db.execute(
        sql.SQL("SELECT * FROM {} WHERE account_id = %s AND environment = %s AND idempotency_key = %s")
        .format(sql.Identifier(table)),
        (session.account_id, environment, key),
    ).fetchone()
    if row is not None and row["request_fingerprint"] != fingerprint:
        raise APIError(409, "request_conflict")
    return row


def _owned(db, table, identity, account_id, environment, *, lock=False):
    base = sql.SQL("SELECT * FROM {} WHERE id = %s AND account_id = %s AND environment = %s")
    query = base.format(sql.Identifier(table))
    if lock:
        query += sql.SQL(" FOR UPDATE")
    return db.execute(query, (identity, account_id, environment)).fetchone()


def _require_policy(policy: AssessmentPolicy | None, version: int) -> AssessmentPolicy:
    if policy is None:
        raise APIError(503, "service_unavailable", retryable=True)
    if policy.version != version:
        raise APIError(409, "consent_required")
    return policy


def _require_live_attempt(db, account_id, attempt_id):
    from ..sync import lookup_tombstone

    if lookup_tombstone(db, account_id, "attempt", attempt_id):
        raise APIError(410, "attempt_deleted")


def _require_consent(db, session, environment, body, policy, now):
    consent = _owned(db, "assessment_consents", body.consentID, session.account_id, environment, lock=True)
    if (
        consent is None or consent["revoked_at"] is not None or consent["expires_at"] <= now
        or consent["attempt_id"] != body.attemptID or consent["task_kind"] != body.taskKind
        or consent["input_hash"] != body.inputHash or consent["policy_version"] != body.policyVersion
        or consent["routing_fingerprint"] != policy.routing_fingerprint(body.taskKind)
        or consent["recipient_id"] != policy.recipient_id or consent["purpose"] != PURPOSE[body.taskKind]
        or consent["fields"] != FIELDS or consent["media_ids"] != []
    ):
        raise APIError(409, "consent_required")
    return consent


def consent_receipt(row):
    return {"consentID": row["id"], "expiresAt": row["expires_at"], "revoked": row["revoked_at"] is not None}


def input_receipt(row):
    return {"inputID": row["id"], "inputHash": row["input_hash"], "expiresAt": row["expires_at"]}


def job_receipt(row):
    return {
        "jobID": row["id"],
        "attemptID": row["attempt_id"],
        "inputHash": row["input_hash"],
        "taskKind": row["task_kind"],
        "policyVersion": row["policy_version"],
        "executionState": row["execution_state"],
        "meteringState": row["metering_state"],
        "reservation": {"serviceKind": row["service_kind"], "units": row["units"]},
        "createdAt": row["created_at"],
        "updatedAt": row["updated_at"],
        "nextReviewAt": row["next_review_at"],
        "resolutionDeadline": row["resolution_deadline"],
        "errorCode": row["error_code"],
        "report": row["report"],
    }


def create_consent(db, session, environment, policy, body, key, *, now=None):
    fingerprint = request_fingerprint(body)
    with db.transaction():
        lock_session_account(db, session)
        _require_live_attempt(db, session.account_id, body.attemptID)
        prior = _existing(db, "assessment_consents", session, environment, key, fingerprint)
        if prior is not None:
            return consent_receipt(prior)
        policy = _require_policy(policy, body.policyVersion)
        if body.mediaIDs:
            raise APIError(422, "media_not_supported")
        routing_fingerprint = policy.routing_fingerprint(body.taskKind)
        if (body.routingFingerprint != routing_fingerprint or body.recipientID != policy.recipient_id
                or body.purpose != PURPOSE[body.taskKind] or body.fields != FIELDS):
            raise APIError(409, "consent_required")
        accepted_at = now or datetime.now(UTC)
        row = db.execute(
            """
            INSERT INTO assessment_consents
                (id, account_id, environment, idempotency_key, request_fingerprint, attempt_id, task_kind,
                 input_hash, policy_version, routing_fingerprint, recipient_id, purpose, fields, media_ids,
                 granted_at, expires_at)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            RETURNING id, expires_at, revoked_at
            """,
            (uuid4(), session.account_id, environment, key, fingerprint, body.attemptID, body.taskKind,
             body.inputHash, body.policyVersion, routing_fingerprint, body.recipientID,
             body.purpose, Jsonb(body.fields), Jsonb(body.mediaIDs), accepted_at, accepted_at + INPUT_LIFETIME),
        ).fetchone()
        return consent_receipt(row)


def create_input(db, session, environment, policy, body, key, *, now=None):
    fingerprint = request_fingerprint(body)
    with db.transaction():
        lock_session_account(db, session)
        _require_live_attempt(db, session.account_id, body.attemptID)
        prior = _existing(db, "assessment_inputs", session, environment, key, fingerprint)
        if prior is not None:
            return input_receipt(prior)
        policy = _require_policy(policy, body.policyVersion)
        option = policy.option(body.taskKind)
        validate_input(body, max_prompt_bytes=option["maxPromptBytes"], max_text_bytes=option["maxTextBytes"])
        clock = now or datetime.now(UTC)
        _require_consent(db, session, environment, body, policy, clock)
        if db.execute("SELECT 1 FROM assessment_inputs WHERE consent_id = %s", (body.consentID,)).fetchone():
            raise APIError(409, "request_conflict")
        row = db.execute(
            """
            INSERT INTO assessment_inputs
                (id, account_id, environment, consent_id, idempotency_key, request_fingerprint,
                 attempt_id, task_kind, input_hash, policy_version, content_id, content_version,
                 revision_id, prompt, response_text, created_at, expires_at)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            RETURNING id, input_hash, expires_at
            """,
            (uuid4(), session.account_id, environment, body.consentID, key, fingerprint, body.attemptID,
             body.taskKind, body.inputHash, body.policyVersion, body.contentID, body.contentVersion,
             body.revisionID, body.prompt, body.text, clock, clock + INPUT_LIFETIME),
        ).fetchone()
        return input_receipt(row)


def create_job(db, session, environment, policy, body, key, *, now=None):
    fingerprint = request_fingerprint(body)
    with db.transaction():
        lock_session_account(db, session)
        _require_live_attempt(db, session.account_id, body.attemptID)
        prior = _existing(db, "assessment_jobs", session, environment, key, fingerprint)
        if prior is not None:
            return job_receipt(prior)
        policy = _require_policy(policy, body.policyVersion)
        clock = now or datetime.now(UTC)
        consent = _require_consent(db, session, environment, body, policy, clock)
        selected = _owned(db, "assessment_inputs", body.inputID, session.account_id, environment, lock=True)
        if (selected is None or selected["consent_id"] != consent["id"]
                or selected["attempt_id"] != body.attemptID or selected["task_kind"] != body.taskKind
                or selected["input_hash"] != body.inputHash or selected["policy_version"] != body.policyVersion
                or selected["purged_at"] is not None or selected["expires_at"] <= clock):
            raise APIError(409, "input_not_ready")
        if db.execute("SELECT 1 FROM assessment_jobs WHERE input_id = %s", (body.inputID,)).fetchone():
            raise APIError(409, "request_conflict")
        active = db.execute(
            """
            SELECT id FROM assessment_jobs WHERE account_id = %s AND environment = %s AND execution_state = ANY(%s)
            """,
            (session.account_id, environment, list(ACTIVE_JOB_STATES)),
        ).fetchone()
        if active:
            raise APIError(409, "assessment_in_progress", details={"jobID": str(active["id"])})

        try:
            with db.transaction():
                job = _reserve_job(db, session, environment, policy, body, key, fingerprint, consent, selected, clock)
        except APIError as failure:
            if failure.code != "quota_exhausted":
                raise
            # Roll back the job and admission, then commit removal of the unused text.
            _withdraw_input(db, consent["id"], clock)
            rejection = failure
        else:
            return job_receipt(job)
    raise rejection


def _reserve_job(db, session, environment, policy, body, key, fingerprint, consent, selected, clock):
    option = policy.option(body.taskKind)
    _admit_under_budget(db, environment, clock, policy.daily_limit)
    job = db.execute(
        """
        INSERT INTO assessment_jobs
            (id, account_id, environment, idempotency_key, request_fingerprint, input_id, consent_id,
             attempt_id, input_hash, task_kind, service_kind, units, policy_version, content_version,
             rubric_version, prompt_version, routing_fingerprint, recipient_id, provider_model,
             execution_state, metering_state, created_at, updated_at, queue_deadline)
        VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s,
                'queued', 'reserved', %s, %s, %s)
        RETURNING *
        """,
        (uuid4(), session.account_id, environment, key, fingerprint, body.inputID, body.consentID,
         body.attemptID, body.inputHash, body.taskKind, option["serviceKind"], option["units"],
         body.policyVersion, selected["content_version"], option["rubricVersion"], option["promptVersion"],
         consent["routing_fingerprint"], policy.recipient_id, policy.model, clock, clock, clock + QUEUE_LIFETIME),
    ).fetchone()
    reserve_credits(db, job, clock)
    return job


def _admit_under_budget(db, environment, now, daily_limit):
    utc_day = now.astimezone(UTC).date()
    updated = db.execute(
        """
        INSERT INTO assessment_daily_admissions (environment, utc_day, admitted)
        VALUES (%s, %s, 1)
        ON CONFLICT (environment, utc_day) DO UPDATE SET admitted = assessment_daily_admissions.admitted + 1
        WHERE assessment_daily_admissions.admitted < %s
        RETURNING admitted
        """,
        (environment, utc_day, daily_limit),
    ).fetchone()
    if updated is None:
        raise APIError(503, "service_unavailable", retryable=True, details={"reason": "daily_assessment_budget"})


def list_jobs(db, session, environment, *, attempt_id: UUID | None = None, input_hash: str | None = None, limit: int = 50):
    with db.transaction():
        lock_session_account(db, session)
        scope = (session.account_id, environment)
        rows = db.execute(
            """
            SELECT * FROM assessment_jobs WHERE account_id = %s AND environment = %s
              AND (%s::uuid IS NULL OR attempt_id = %s) AND (%s::text IS NULL OR input_hash = %s)
            ORDER BY created_at DESC, id DESC LIMIT %s
            """,
            (*scope, attempt_id, attempt_id, input_hash, input_hash, limit),
        ).fetchall()
        consents = []
        if attempt_id is not None and input_hash is not None:
            consents = db.execute(
                """
                SELECT c.id AS "consentID", j.id AS "jobID", c.policy_version AS "policyVersion",
                       c.recipient_id AS "recipientID", c.routing_fingerprint AS "routingFingerprint"
                FROM assessment_consents AS c
                LEFT JOIN assessment_inputs AS i ON i.consent_id = c.id
                LEFT JOIN assessment_jobs AS j ON j.consent_id = c.id
                WHERE c.account_id = %s AND c.environment = %s AND c.attempt_id = %s AND c.input_hash = %s
                  AND c.revoked_at IS NULL AND (c.expires_at > now() OR (i.id IS NOT NULL AND i.purged_at IS NULL))
                ORDER BY c.granted_at DESC, c.id DESC
                """,
                (*scope, attempt_id, input_hash),
            ).fetchall()
        return {"items": [job_receipt(row) for row in rows], "revocableConsents": consents}


def get_job(db, session, environment, job_id):
    with db.transaction():
        lock_session_account(db, session)
        job = _owned(db, "assessment_jobs", job_id, session.account_id, environment)
        if job is None:
            raise APIError(404, "owner_mismatch")
        return job_receipt(job)


def cancel_job(db, session, environment, job_id):
    with db.transaction():
        lock_session_account(db, session)
        job = _owned(db, "assessment_jobs", job_id, session.account_id, environment, lock=True)
        if job is None:
            raise APIError(404, "owner_mismatch")
        if job["execution_state"] in ACTIVE_JOB_STATES:
            job = terminate_job(db, job, "cancelled", "cancelled", datetime.now(UTC))
        return job_receipt(job)


def revoke_consent(db, session, environment, consent_id):
    with db.transaction():
        lock_session_account(db, session)
        consent = _owned(db, "assessment_consents", consent_id, session.account_id, environment, lock=True)
        if consent is None:
            raise APIError(404, "owner_mismatch")
        now = datetime.now(UTC)
        job = db.execute(
            """
            SELECT * FROM assessment_jobs WHERE consent_id = %s AND account_id = %s AND environment = %s
            FOR UPDATE
            """,
            (consent_id, session.account_id, environment),
        ).fetchone()
        if job is not None and job["execution_state"] in ACTIVE_JOB_STATES:
            job = terminate_job(db, job, "cancelled", "consent_revoked", now)
        _withdraw_input(db, consent_id, now)
        return {"consentID": consent_id, "revoked": True, "job": job_receipt(job) if job else None}


def _withdraw_input(db, consent_id, now):
    db.execute(
        "UPDATE assessment_consents SET revoked_at = COALESCE(revoked_at, %s) WHERE id = %s", (now, consent_id),
    )
    db.execute(
        """
        UPDATE assessment_inputs SET prompt = NULL, response_text = NULL, purged_at = %s
        WHERE consent_id = %s AND purged_at IS NULL
        """,
        (now, consent_id),
    )


def cancel_account_jobs(db, account_id, *, reason="account_deleted", purge=False, attempt_id=None):
    """Cancel matching jobs while the caller holds the account lock."""
    now = datetime.now(UTC)
    scope = (account_id, attempt_id, attempt_id)
    jobs = db.execute(
        """
        SELECT * FROM assessment_jobs WHERE account_id = %s AND (%s::uuid IS NULL OR attempt_id = %s)
          AND execution_state = ANY(%s)
        ORDER BY id FOR UPDATE
        """,
        (*scope, list(ACTIVE_JOB_STATES)),
    ).fetchall()
    for job in jobs:
        terminate_job(db, job, "cancelled", reason, now)
    db.execute(
        """UPDATE assessment_consents SET revoked_at = %s
           WHERE account_id = %s AND (%s::uuid IS NULL OR attempt_id = %s) AND revoked_at IS NULL""",
        (now, *scope),
    )
    if purge:
        db.execute(
            """
            UPDATE assessment_inputs SET prompt = NULL, response_text = NULL, purged_at = %s
            WHERE account_id = %s AND (%s::uuid IS NULL OR attempt_id = %s) AND purged_at IS NULL
            """,
            (now, *scope),
        )
        db.execute(
            """UPDATE assessment_jobs SET report = NULL
               WHERE account_id = %s AND (%s::uuid IS NULL OR attempt_id = %s) AND report IS NOT NULL""",
            scope,
        )


def terminate_job(db, job, state, code, now):
    """Close delivery and release all original allocations in the same transaction."""
    if state not in {"failed", "cancelled", "expired"} or job["execution_state"] not in ACTIVE_JOB_STATES:
        raise RuntimeError("Invalid job termination")
    finalize_reservations(db, job, "released", now)
    return finish_job(db, job, state, "released", now, code=code)


def finish_job(db, job, state, meter, now, *, code=None, report=None):
    row = db.execute(
        """
        UPDATE assessment_jobs SET execution_state = %s, metering_state = %s, updated_at = %s, error_code = %s,
            report = %s, pending_result = NULL, lease_epoch = lease_epoch + 1, lease_expires_at = NULL, next_review_at = NULL,
            resolution_deadline = NULL
        WHERE id = %s RETURNING *
        """,
        (state, meter, now, code, Jsonb(report) if report else None, job["id"]),
    ).fetchone()
    db.execute(
        "UPDATE assessment_inputs SET expires_at = %s WHERE id = %s AND purged_at IS NULL",
        (now + INPUT_LIFETIME, job["input_id"]),
    )
    db.execute(
        """
        UPDATE assessment_provider_attempts SET state = %s, updated_at = %s, error_code = %s WHERE job_id = %s
        """,
        (state, now, code, job["id"]),
    )
    return row
