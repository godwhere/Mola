from datetime import UTC, datetime
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Query, Request

from .database import get_db
from .errors import APIError
from .identity import lock_session_account, require_session


router = APIRouter(prefix="/v1", tags=["usage"])
TEXT_ASSESSMENT = "textAssessment"
ACTIVE_JOB_STATES = ("queued", "dispatching", "running", "outcomeUnknown")


def ledger_environment(environment: str) -> str:
    return "production" if environment == "production" else "sandbox"


def _environment(value: str) -> str:
    environment = value.lower()
    if environment not in {"sandbox", "production"}:
        raise ValueError("Invalid ledger environment")
    return environment


def _entry(db, grant_id, kind, units, effect_key, now, *, job_id=None, reservation_id=None):
    db.execute(
        """
        INSERT INTO usage_entries (id, grant_id, job_id, reservation_id, kind, units, effect_key, created_at)
        VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
        """,
        (uuid4(), grant_id, job_id, reservation_id, kind, units, effect_key, now),
    )


def grant_credits(
    db, account_id: UUID, environment: str, *, source_kind: str, source_id: str,
    units: int, valid_from: datetime, expires_at: datetime | None = None,
    service_kind: str = TEXT_ASSESSMENT, policy_version: int = 1,
) -> UUID:
    """Issue a verified entitlement inside the caller's account-locked transaction."""
    environment = _environment(environment)
    if not 0 < units <= 1_000_000 or not source_id or len(source_id) > 200:
        raise ValueError("Invalid grant")
    if source_kind == "subscription" and expires_at is None:
        raise ValueError("Subscription grants need a service end")
    now = datetime.now(UTC)
    new_id = uuid4()
    inserted = db.execute(
        """
        INSERT INTO usage_grants
            (id, account_id, environment, service_kind, source_kind, source_id, policy_version,
             valid_from, expires_at, units, created_at)
        VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
        ON CONFLICT DO NOTHING RETURNING id
        """,
        (new_id, account_id, environment, service_kind, source_kind, source_id, policy_version,
         valid_from, expires_at, units, now),
    ).fetchone()
    if inserted:
        _entry(db, new_id, "grant", units, "issued", now)
        return new_id
    existing = db.execute(
        """
        SELECT id, account_id FROM usage_grants
        WHERE environment = %s AND service_kind = %s AND source_kind = %s AND source_id = %s
          AND (account_id = %s OR source_kind = 'purchase')
        """,
        (environment, service_kind, source_kind, source_id, account_id),
    ).fetchone()
    if existing is None or existing["account_id"] != account_id:
        raise APIError(409, "owner_mismatch")
    return existing["id"]


def reserve_credits(db, job, now: datetime) -> None:
    """Allocate once from the owner's original buckets, with account and job already locked."""
    grants = db.execute(
        """
        SELECT id, valid_from, expires_at, units - reserved - settled AS available
        FROM usage_grants
        WHERE account_id = %s AND environment = %s AND service_kind = %s AND revoked_at IS NULL
          AND valid_from <= %s AND (expires_at IS NULL OR expires_at > %s) AND units > reserved + settled
        ORDER BY id FOR UPDATE
        """,
        (job["account_id"], job["environment"], job["service_kind"], now, now),
    ).fetchall()
    remaining = job["units"]
    if sum(grant["available"] for grant in grants) < remaining:
        raise APIError(409, "quota_exhausted")
    for grant in sorted(grants, key=_allocation_order):
        units = min(remaining, grant["available"])
        reservation_id = uuid4()
        db.execute(
            """
            INSERT INTO usage_reservations (id, job_id, grant_id, units, created_at)
            VALUES (%s, %s, %s, %s, %s)
            """,
            (reservation_id, job["id"], grant["id"], units, now),
        )
        db.execute("UPDATE usage_grants SET reserved = reserved + %s WHERE id = %s", (units, grant["id"]))
        _entry(db, grant["id"], "reserve", units, f"reservation:{reservation_id}:reserve", now,
               job_id=job["id"], reservation_id=reservation_id)
        remaining -= units
        if remaining == 0:
            return


def _allocation_order(grant):
    return (grant["expires_at"] is None, grant["expires_at"] or grant["valid_from"],
            grant["valid_from"], grant["id"])


def finalize_reservations(db, job, final_state: str, now: datetime) -> bool:
    """Settle or release original units, including reservations accepted before expiration."""
    if final_state not in {"settled", "released"}:
        raise ValueError("Invalid reservation terminal state")
    grants = db.execute(
        """
        SELECT g.id, g.revoked_at FROM usage_grants AS g
        WHERE g.id IN (SELECT grant_id FROM usage_reservations WHERE job_id = %s)
          AND g.account_id = %s AND g.environment = %s AND g.service_kind = %s
        ORDER BY g.id FOR UPDATE
        """,
        (job["id"], job["account_id"], job["environment"], job["service_kind"]),
    ).fetchall()
    grant_by_id = {grant["id"]: grant for grant in grants}
    allocations = db.execute(
        """
        SELECT id, grant_id, units, final_state FROM usage_reservations
        WHERE job_id = %s ORDER BY grant_id, id FOR UPDATE
        """,
        (job["id"],),
    ).fetchall()
    if (sum(row["units"] for row in allocations) != job["units"]
            or any(row["grant_id"] not in grant_by_id for row in allocations)):
        raise RuntimeError("Usage allocation invariant failed")
    if all(row["final_state"] == final_state for row in allocations):
        return True
    if any(row["final_state"] is not None for row in allocations):
        raise RuntimeError("Conflicting usage terminal state")
    if final_state == "settled" and any(grant["revoked_at"] for grant in grants):
        return False

    kind = "settle" if final_state == "settled" else "release"
    for row in allocations:
        earned = row["units"] if final_state == "settled" else 0
        db.execute(
            "UPDATE usage_grants SET reserved = reserved - %s, settled = settled + %s WHERE id = %s",
            (row["units"], earned, row["grant_id"]),
        )
        db.execute(
            "UPDATE usage_reservations SET final_state = %s, finalized_at = %s WHERE id = %s",
            (final_state, now, row["id"]),
        )
        _entry(db, row["grant_id"], kind, row["units"], f"reservation:{row['id']}:terminal", now,
               job_id=job["id"], reservation_id=row["id"])
    return True


def _source_grant(db, account_id, environment, service_kind, source_kind, source_id):
    return db.execute(
        """
        SELECT * FROM usage_grants WHERE account_id = %s AND environment = %s
          AND service_kind = %s AND source_kind = %s AND source_id = %s
        """,
        (account_id, _environment(environment), service_kind, source_kind, source_id),
    ).fetchone()


def _adjustment_seen(db, grant_id, effect_key):
    return db.execute(
        "SELECT 1 FROM usage_entries WHERE grant_id = %s AND effect_key = %s",
        (grant_id, effect_key),
    ).fetchone() is not None


def revoke_credits(
    db, account_id: UUID, environment: str, *, source_kind: str, source_id: str,
    effect_key: str, service_kind: str = TEXT_ASSESSMENT,
) -> bool:
    """Revoke a verified source and release its affected jobs in the account-locked transaction."""
    from .assessment.service import terminate_job

    grant = _source_grant(db, account_id, environment, service_kind, source_kind, source_id)
    key = f"revoke:{effect_key}"
    if grant is None or _adjustment_seen(db, grant["id"], key):
        return False
    now = datetime.now(UTC)
    jobs = db.execute(
        """
        SELECT j.* FROM assessment_jobs AS j JOIN usage_reservations AS r ON r.job_id = j.id
        WHERE r.grant_id = %s AND r.final_state IS NULL AND j.execution_state = ANY(%s)
        ORDER BY j.id FOR UPDATE OF j
        """,
        (grant["id"], list(ACTIVE_JOB_STATES)),
    ).fetchall()
    for job in jobs:
        terminate_job(db, job, "cancelled", "entitlements_revoked", now)

    current = db.execute("SELECT * FROM usage_grants WHERE id = %s FOR UPDATE", (grant["id"],)).fetchone()
    revoked = 0
    if current["revoked_at"] is None:
        revoked = current["units"] - current["settled"]
        db.execute(
            "UPDATE usage_grants SET revoked_at = %s, revoked_units = %s WHERE id = %s",
            (now, revoked, grant["id"]),
        )
    _entry(db, grant["id"], "revoke", revoked, key, now)
    return True


def restore_credits(
    db, account_id: UUID, environment: str, *, source_kind: str, source_id: str,
    effect_key: str, service_kind: str = TEXT_ASSESSMENT,
) -> bool:
    """Apply a verified reversal without reissuing already spent units or reopening tasks."""
    grant = _source_grant(db, account_id, environment, service_kind, source_kind, source_id)
    key = f"restore:{effect_key}"
    if grant is None or _adjustment_seen(db, grant["id"], key):
        return False
    current = db.execute(
        "SELECT revoked_units FROM usage_grants WHERE id = %s FOR UPDATE", (grant["id"],),
    ).fetchone()
    db.execute("UPDATE usage_grants SET revoked_at = NULL, revoked_units = 0 WHERE id = %s", (grant["id"],))
    _entry(db, grant["id"], "restore", current["revoked_units"], key, datetime.now(UTC))
    return True


def change_subscription_expiry(
    db, account_id: UUID, environment: str, *, source_id: str, expires_at: datetime,
    effect_key: str, service_kind: str = TEXT_ASSESSMENT,
) -> bool:
    """Update the verified end of an existing period without issuing a second grant."""
    grant = _source_grant(db, account_id, environment, service_kind, "subscription", source_id)
    key = f"periodBoundary:{effect_key}"
    if grant is None or _adjustment_seen(db, grant["id"], key):
        return False
    if expires_at <= grant["valid_from"]:
        raise ValueError("Subscription end must be after service start")
    db.execute("UPDATE usage_grants SET expires_at = %s WHERE id = %s", (expires_at, grant["id"]))
    _entry(db, grant["id"], "periodBoundary", 0, key, datetime.now(UTC))
    return True


def usage_summary(
    db, account_id: UUID, environment: str, *, service_kind: str = TEXT_ASSESSMENT,
    as_of: datetime | None = None, include_entries: bool = True,
) -> dict:
    """Read one environment and service from the owner's ledger."""
    environment = _environment(environment)
    now = as_of or datetime.now(UTC)
    scope = (account_id, environment, service_kind)
    grants = db.execute(
        """
        SELECT source_kind, units, reserved, settled, revoked_at, valid_from, expires_at
        FROM usage_grants WHERE account_id = %s AND environment = %s AND service_kind = %s
        """,
        scope,
    ).fetchall()
    sources = {}
    boundaries = []
    for grant in grants:
        source = sources.setdefault(grant["source_kind"], {"sourceKind": grant["source_kind"],
                                    "available": 0, "reserved": 0, "used": 0})
        source["reserved"] += grant["reserved"]
        source["used"] += grant["settled"]
        if grant["revoked_at"] is None and (grant["expires_at"] is None or grant["expires_at"] > now):
            if grant["valid_from"] <= now:
                source["available"] += grant["units"] - grant["reserved"] - grant["settled"]
                if grant["source_kind"] == "subscription":
                    boundaries.append(grant["expires_at"])
            elif grant["source_kind"] == "subscription":
                boundaries.append(grant["valid_from"])

    return {
        "environment": environment,
        "serviceKind": service_kind,
        **{key: sum(source[key] for source in sources.values()) for key in ("available", "reserved", "used")},
        "nextRefreshAt": min(boundaries, default=None),
        "sources": sorted(sources.values(), key=lambda source: source["sourceKind"]),
        "entries": _usage_entries(db, scope, limit=100) if include_entries else [],
    }


def _usage_entries(db, scope, *, limit: int, before_entry_id: UUID | None = None) -> list[dict]:
    before_time = None
    if before_entry_id is not None:
        anchor = db.execute(
            """
            SELECT e.created_at FROM usage_entries AS e JOIN usage_grants AS g ON g.id = e.grant_id
            WHERE g.account_id = %s AND g.environment = %s AND g.service_kind = %s AND e.id = %s
            """,
            (*scope, before_entry_id),
        ).fetchone()
        if anchor is None:
            raise APIError(409, "USAGE_ENTRY_CURSOR_INVALID")
        before_time = anchor["created_at"]
    return db.execute(
        """
        SELECT e.id AS "entryID", e.grant_id AS "grantID", e.job_id AS "jobID",
               e.kind, e.units, e.created_at AS "createdAt", g.source_kind AS "sourceKind",
               CASE WHEN g.source_kind = 'purchase' THEN right(g.source_id, 8) END AS "transactionSuffix"
        FROM usage_entries AS e JOIN usage_grants AS g ON g.id = e.grant_id
        WHERE g.account_id = %s AND g.environment = %s AND g.service_kind = %s
          AND (%s::timestamptz IS NULL OR (e.created_at, e.id) < (%s::timestamptz, %s::uuid))
        ORDER BY e.created_at DESC, e.id DESC LIMIT %s
        """,
        (*scope, before_time, before_time, before_entry_id, limit),
    ).fetchall()


@router.get("/usage")
def get_usage(
    request: Request,
    entry_limit: int = Query(100, ge=1, le=100, alias="entryLimit"),
    before_entry_id: UUID | None = Query(None, alias="beforeEntryID"),
    session=Depends(require_session), db=Depends(get_db),
):
    environment = ledger_environment(request.app.state.settings.environment)
    with db.transaction():
        lock_session_account(db, session)
        summary = usage_summary(db, session.account_id, environment, include_entries=False)
        scope = (session.account_id, environment, TEXT_ASSESSMENT)
        page = _usage_entries(db, scope, limit=entry_limit + 1, before_entry_id=before_entry_id)
        summary["entries"] = page[:entry_limit]
        summary["nextEntryID"] = page[entry_limit - 1]["entryID"] if len(page) > entry_limit else None
        return summary
