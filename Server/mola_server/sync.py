"""Versioned learning commands, change streams, and resumable profile imports."""

from datetime import UTC, date, datetime, timedelta
import math
import os
import re
from typing import Annotated, Literal
from uuid import UUID, uuid4, uuid5

from fastapi import APIRouter, Depends, Header, Query, Request
from psycopg.types.json import Jsonb
from pydantic import BaseModel, ConfigDict, Field, JsonValue, TypeAdapter, ValidationError

from .database import get_db
from .errors import APIError
from .identity import (
    canonical_bytes, digest, lock_session_account, now, read_ticket, require_session,
    require_signing_configuration, sign_ticket,
)
from .usage import ACTIVE_JOB_STATES, ledger_environment

router = APIRouter(tags=["sync"])
IMMUTABLE = {"attempt", "studyActivity", "reviewLog", "contentExposure", "completionEvent", "resource", "studyRevision"}
MUTABLE = {"studyProfile", "lessonRun", "expression", "reviewCard", "studyAnnotation"}
DRAFTS = {"writingDraft", "transcriptRevision"}
WRITABLE = IMMUTABLE | MUTABLE | DRAFTS
DELETABLE_CLOUD_RECORDS = sorted(WRITABLE - {"studyProfile"})
RECORD_KINDS = {
    "studyProfile": {"profile", "studyProfile"},
    "studyActivity": {"activity", "studyActivity"},
    "attempt": {"learning.attempts", "reading.attempts", "writing.attempts", "speaking.attempts", "articles.recordings", "attempt"},
    "lessonRun": {"learning.lessonRun", "learning.additionalLessonRuns", "learning.listeningRuns",
                  "vocabulary.runs", "vocabulary.sessions", "grammar.runs", "articles.progress", "articles.rereads",
                  "reading.activeRun", "lessonRun"},
    "contentExposure": {"learning.exposures", "reading.exposures", "speaking.exposures", "contentExposure"},
    "completionEvent": {"learning.completions", "completionEvent"},
    "reviewCard": {"learning.reviewCards", "vocabulary.memories", "grammar.reviews", "reviewCard"},
    "reviewLog": {"learning.reviewLog", "reviewLog"},
    "expression": {"learning.expressions", "expression"},
    "writingDraft": {"writing.drafts", "writingDraft"},
    "transcriptRevision": {"transcriptRevision"},
    "studyAnnotation": {"writing.reviews", "speaking.draft", "speaking.taskDrafts", "speaking.selfReviews",
                        "vocabulary.settings", "articles.selfReviews", "studyAnnotation"},
    "studyRevision": {"speaking.transcriptRevisions", "resources.transcripts", "vocabulary.reviewLog", "studyRevision"},
    "resource": {"resources.items", "resource"},
}


def _camel_case(path):
    first, *remaining = path.split(".")
    return first + "".join(part[:1].upper() + part[1:] for part in remaining)


RECORD_ALIASES = {_camel_case(kind): kind for kind in set().union(*RECORD_KINDS.values()) if "." in kind}
SCHEMA = 1
MAX_PAYLOAD_BYTES = 65_536
MAX_CHUNK_BYTES = 524_288
MAX_SNAPSHOT_ITEMS = 10_000
HASH = Annotated[str, Field(pattern=r"^[a-f0-9]{64}$")]
FORBIDDEN_FIELDS = {
    "authorization", "apikey", "apiaccesskey", "privatekey", "clientsecret", "accesstoken", "refreshtoken",
    "identitytoken", "authorizationcode", "sessiontoken", "applecredentials", "entitlement", "entitlements",
    "usagebalance", "subscriptionexpiry", "storeorder", "billingreceipt", "cookie", "isvip", "credits",
}
RULE_QUALITIES = {"forgot", "hard", "remembered", "easy"}
LESSON_V1_ATTEMPTS = {"correction": 5, "denial": 2, "time": 2, "paraphrase": 2, "plural": 2, "mixed": 5}


class SyncBody(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Dependency(SyncBody):
    entityType: str = Field(min_length=1, max_length=48)
    entityID: UUID


class Operation(SyncBody):
    opID: UUID
    entityType: str = Field(min_length=1, max_length=48)
    entityID: UUID
    command: Literal["append", "upsert", "appendRevision", "resolveConflict", "delete"]
    baseRevision: Annotated[int, Field(strict=True, ge=0, le=2**63 - 1)] | None = None
    schemaVersion: int = Field(strict=True, ge=1)
    payload: dict[str, JsonValue]
    dependencies: list[Dependency] = Field(default_factory=list, max_length=24)


class PushBody(SyncBody):
    protocolVersion: int = Field(strict=True, ge=1)
    expectedAccountID: UUID
    clientInstanceID: UUID
    operations: list[Operation] = Field(min_length=1, max_length=40)


class CloudDeletionBody(SyncBody):
    expectedAccountID: UUID
    confirm: Literal[True]


class ImportBody(SyncBody):
    migrationID: UUID
    expectedAccountID: UUID
    sourceProfileID: UUID
    localSequence: int = Field(strict=True, ge=0, le=2**63 - 1)
    chunkHashes: list[HASH] = Field(min_length=1, max_length=128)
    includeRecordings: bool = False
    includePrivateResources: bool = False


IMPORT_OPERATIONS = TypeAdapter(Annotated[list[Operation], Field(max_length=40)])


def writes_enabled(settings) -> bool:
    return settings.sync_enabled and os.environ.get("MOLA_SYNC_WRITES_ENABLED", "true").lower() in {"true", "1"}


def _write_enabled(request):
    if not writes_enabled(request.app.state.settings):
        raise APIError(403, "SYNC_UPLOAD_DISABLED")


def _read_enabled(request, *, export=False):
    if not request.app.state.settings.sync_enabled and not export:
        raise APIError(403, "SYNC_DISABLED")


def _check_expected(session, expected):
    if session.account_id != expected:
        raise APIError(403, "ACCOUNT_MISMATCH")


def lock_sync_head(db, account_id):
    row = db.execute("SELECT * FROM sync_heads WHERE account_id=%s FOR UPDATE", (account_id,)).fetchone()
    if row is None:
        raise APIError(409, "SYNC_HEAD_MISSING")
    return row


def lookup_record(db, account_id, entity_type, entity_id):
    return db.execute(
        "SELECT * FROM sync_records WHERE account_id=%s AND entity_type=%s AND entity_id=%s",
        (account_id, entity_type, entity_id),
    ).fetchone()


def lookup_tombstone(db, account_id, entity_type, entity_id):
    return db.execute(
        "SELECT * FROM entity_graveyard WHERE account_id=%s AND entity_type=%s AND entity_id=%s",
        (account_id, entity_type, entity_id),
    ).fetchone()


def _append_change(db, head, entity_type, entity_id, version, revision, kind, payload):
    seq = head["committed_seq"] + 1
    db.execute(
        """INSERT INTO sync_changes(account_id,sync_epoch,seq,entity_type,entity_id,schema_version,server_revision,kind,payload)
           VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
        (head["account_id"], head["sync_epoch"], seq, entity_type, entity_id, version, revision, kind, Jsonb(payload)),
    )
    db.execute("UPDATE sync_heads SET committed_seq=%s WHERE account_id=%s", (seq, head["account_id"]))
    head["committed_seq"] = seq
    return seq


def publish_record(db, head, entity_type, entity_id, payload, *, version=SCHEMA, previous=None):
    revision = 1 if previous is None else previous["server_revision"] + 1
    seq = _append_change(db, head, entity_type, entity_id, version, revision, "upsert", payload)
    db.execute(
        """INSERT INTO sync_records(account_id,entity_type,entity_id,schema_version,server_revision,payload,payload_hash,last_seq)
           VALUES (%s,%s,%s,%s,%s,%s,%s,%s)
           ON CONFLICT(account_id,entity_type,entity_id) DO UPDATE SET
             schema_version=excluded.schema_version,server_revision=excluded.server_revision,
             payload=excluded.payload,payload_hash=excluded.payload_hash,last_seq=excluded.last_seq""",
        (head["account_id"], entity_type, entity_id, version, revision,
         Jsonb(payload), digest(canonical_bytes(payload)), seq),
    )
    return revision


def publish_delete(db, head, entity_type, entity_id, *, version=SCHEMA, previous=None):
    account_id = head["account_id"]
    existing = lookup_tombstone(db, account_id, entity_type, entity_id)
    if existing:
        return existing["server_revision"]
    revision = 1 if previous is None else previous["server_revision"] + 1
    deleted = now()
    removed = {"deletedAt": deleted.isoformat()}
    seq = _append_change(db, head, entity_type, entity_id, version, revision, "delete", removed)
    db.execute(
        """INSERT INTO entity_graveyard(account_id,entity_type,entity_id,schema_version,server_revision,last_seq,deleted_at)
           VALUES (%s,%s,%s,%s,%s,%s,%s)""",
        (account_id, entity_type, entity_id, version, revision, seq, deleted),
    )
    db.execute("DELETE FROM sync_records WHERE account_id=%s AND entity_type=%s AND entity_id=%s",
               (account_id, entity_type, entity_id))
    db.execute("DELETE FROM sync_snapshots WHERE account_id=%s AND export_assessment_ids IS NOT NULL", (account_id,))
    # Preserve existing sequence and snapshot positions while removing the deleted body.
    db.execute(
        """UPDATE sync_changes SET kind='delete', payload=%s
           WHERE account_id=%s AND entity_type=%s AND entity_id=%s AND kind='upsert'""",
        (Jsonb(removed), account_id, entity_type, entity_id),
    )
    db.execute(
        """UPDATE sync_snapshot_items SET item=item || %s
           WHERE account_id=%s AND item->>'entityType'=%s AND item->>'entityID'=%s AND item->>'kind'='upsert'""",
        (Jsonb({"kind": "delete", "payload": removed}), account_id, entity_type, str(entity_id)),
    )
    return revision


def _outcome(op, status, code=None, revision=None, data=None):
    result = {"opID": str(op.opID), "status": status}
    if code:
        result["code"] = code
    if revision is not None:
        result["serverRevision"] = revision
    if data is not None:
        result["data"] = data
    return result


def _safe_payload(payload) -> bool:
    try:
        if len(canonical_bytes(payload)) > MAX_PAYLOAD_BYTES:
            return False
    except (TypeError, ValueError, RecursionError, UnicodeError):
        return False
    work = [(payload, 0)]
    while work:
        value, depth = work.pop()
        if depth > 28:
            return False
        if isinstance(value, dict):
            if len(value) > 512:
                return False
            for key, child in value.items():
                normalized = re.sub(r"[^a-z0-9]", "", key.lower())
                if "\x00" in key or normalized in FORBIDDEN_FIELDS:
                    return False
                work.append((child, depth + 1))
        elif isinstance(value, list):
            if len(value) > 1_000:
                return False
            work.extend((child, depth + 1) for child in value)
        elif isinstance(value, float) and not math.isfinite(value):
            return False
        elif isinstance(value, str) and "\x00" in value:
            return False
    return True


def _uuid(value):
    if not isinstance(value, str):
        return None
    try:
        return UUID(value)
    except ValueError:
        return None


def _event_time(raw):
    try:
        if type(raw) in (int, float):
            # Foundation's default Codable Date is seconds since 2001.
            value = datetime.fromtimestamp(raw + 978_307_200, UTC)
        elif isinstance(raw, str):
            value = datetime.fromisoformat(raw)
            if value.tzinfo is None:
                return None
            value = value.astimezone(UTC)
        else:
            return None
        return value if datetime(2001, 1, 1, tzinfo=UTC) <= value <= now() + timedelta(minutes=10) else None
    except (ValueError, OverflowError, TypeError, OSError):
        return None


def _valid_domain_record(op) -> bool:
    p = op.payload
    allowed = {"recordKind", "value", "slot"}
    if op.entityType in DRAFTS:
        allowed |= {"revisionID", "parentRevisionID", "text", "resolvesRevisionIDs"}
    record_kind = p.get("recordKind")
    record_kind = RECORD_ALIASES.get(record_kind, record_kind) if isinstance(record_kind, str) else None
    value = p.get("value")
    if not isinstance(record_kind, str) or record_kind not in RECORD_KINDS[op.entityType] or not isinstance(value, dict):
        return False
    slot = p.get("slot")
    if slot is not None and (not isinstance(slot, str) or not 1 <= len(slot) <= 160):
        return False
    if not set(p) <= allowed:
        return False
    if op.entityType in DRAFTS:
        revision = _uuid(p.get("revisionID"))
        parent = _uuid(p.get("parentRevisionID"))
        if revision is None or (p.get("parentRevisionID") is not None and parent is None) or parent == revision:
            return False
        if not isinstance(p.get("text"), str) or len(p["text"].encode("utf-8")) > 24_000:
            return False
        resolves = p.get("resolvesRevisionIDs", [])
        return isinstance(resolves, list) and len(resolves) <= 16 and all(_uuid(item) for item in resolves)
    if "id" in value and _uuid(value["id"]) != op.entityID:
        return False
    if op.entityType == "studyActivity":
        return (isinstance(value.get("kind"), str) and isinstance(value.get("title"), str)
                and isinstance(value.get("detail"), str) and _event_time(value.get("date")) is not None)
    if op.entityType == "studyProfile":
        return type(value.get("dailyMinutes")) is int and 1 <= value["dailyMinutes"] <= 180
    if record_kind in {"learning.lessonRun", "learning.additionalLessonRuns", "lessonRun"}:
        return type(value.get("step")) is int and 0 <= value["step"] <= 5
    if op.entityType == "completionEvent":
        lesson, version = value.get("lessonID"), value.get("lessonVersion")
        return isinstance(lesson, str) and 1 <= len(lesson) <= 128 and type(version) is int and version >= 1
    if op.entityType == "reviewLog":
        card, quality = value.get("card"), value.get("quality")
        return (isinstance(card, dict) and bool(_uuid(card.get("id"))) and isinstance(quality, str)
                and quality in RULE_QUALITIES and _event_time(value.get("reviewedAt")) is not None)
    return bool(value)


def _lesson_completion_check(db, account_id, op):
    completion = op.payload["value"]
    lesson_id = completion["lessonID"]
    prefix = "academic.listening."
    skill = lesson_id.removeprefix(prefix)
    if not lesson_id.startswith(prefix) or skill not in LESSON_V1_ATTEMPTS or completion["lessonVersion"] != 1:
        return "rejected", "LESSON_VERSION_UNSUPPORTED"
    source = lookup_record(db, account_id, "lessonRun", op.entityID)
    if not source or source["payload"]["value"].get("completedAt") is None:
        return "dependencyMissing", "LESSON_RUN_INCOMPLETE"
    run = source["payload"]["value"]
    profile_id = _uuid(completion.get("profileID"))
    if run.get("step") != 5 or run.get("version") != completion["lessonVersion"] or profile_id != account_id or \
            (run.get("lessonID") or prefix + "correction") != lesson_id:
        return "rejected", "LESSON_COMPLETION_INVALID"
    replies = run.get("attemptIDs")
    if not isinstance(replies, dict) or len(replies) != LESSON_V1_ATTEMPTS[skill]:
        return "rejected", "LESSON_COMPLETION_INVALID"
    used = set()
    for question_id, reply in replies.items():
        attempt_id = _uuid(reply)
        if attempt_id is None or attempt_id in used:
            return "rejected", "LESSON_COMPLETION_INVALID"
        used.add(attempt_id)
        attempt = lookup_record(db, account_id, "attempt", attempt_id)
        if not attempt:
            return "dependencyMissing", "LESSON_ATTEMPT_MISSING"
        answer = attempt["payload"]["value"]
        question = answer.get("question")
        if answer.get("origin") != "microLesson" or _uuid(answer.get("runID")) != op.entityID or \
                _uuid(answer.get("profileID")) != account_id or not isinstance(question, dict) or question.get("id") != question_id:
            return "rejected", "LESSON_COMPLETION_INVALID"
    return None


def _finish_lesson(db, head, op, *, historical=False):
    value = op.payload["value"]
    reward_id = uuid5(head["account_id"], "lesson-reward:v1:" + value["lessonID"])
    if lookup_record(db, head["account_id"], "lessonReward", reward_id) or lookup_tombstone(
        db, head["account_id"], "lessonReward", reward_id
    ):
        return
    reward = {
        "recordKind": "lessonReward",
        "value": {"id": str(reward_id), "completionID": str(op.entityID),
                  "profileID": value.get("profileID") or str(head["account_id"]), "lessonID": value["lessonID"],
                  "ruleVersion": 1, "experience": 10},
    }
    if historical:
        reward["source"] = "importedPersonal"
    publish_record(db, head, "lessonReward", reward_id, reward)


def _review_interval(quality, repetition):
    if quality == "forgot":
        return timedelta(minutes=10)
    if quality == "hard":
        return timedelta(days=1)
    days = min(14, max(2, repetition * 2)) if quality == "remembered" else min(30, max(4, repetition * 4))
    return timedelta(days=days)


def _rebuild_schedule(db, head, card_id):
    account_id = head["account_id"]
    rows = db.execute(
        """SELECT payload,last_seq FROM sync_records WHERE account_id=%s AND entity_type='reviewLog'
           AND lower(payload->'value'->'card'->>'id')=%s""", (account_id, str(card_id)),
    ).fetchall()
    if not rows:
        db.execute("DELETE FROM review_schedule_projections WHERE account_id=%s AND card_id=%s", (account_id, card_id))
        return None
    events = sorted(
        ((_event_time(row["payload"]["value"]["reviewedAt"]), row["last_seq"], row["payload"]["value"]["quality"])
         for row in rows),
        key=lambda event: (event[0], event[1]),
    )
    timestamp, _, quality = events[-1]
    due = timestamp + _review_interval(quality, len(events))
    db.execute(
        """INSERT INTO review_schedule_projections(account_id,card_id,review_count,due_at)
           VALUES (%s,%s,%s,%s) ON CONFLICT(account_id,card_id) DO UPDATE
           SET review_count=excluded.review_count,due_at=excluded.due_at""", (account_id, card_id, len(events), due),
    )
    return {"reviewCount": len(events), "dueAt": due.isoformat()}


def _review_card_id(payload):
    return UUID(payload["value"]["card"]["id"])


def _draft_branch(db, head, op, current):
    account_id = head["account_id"]
    args = (account_id, op.entityType, op.entityID)
    p = op.payload
    revision_id = UUID(p["revisionID"])
    parent = _uuid(p.get("parentRevisionID"))
    value_hash = digest(canonical_bytes(p))
    known = db.execute(
        """SELECT payload_hash,server_revision,was_branch FROM draft_revisions
           WHERE account_id=%s AND entity_type=%s AND entity_id=%s AND revision_id=%s""", (*args, revision_id),
    ).fetchone()
    if known:
        if known["payload_hash"] == value_hash:
            return _outcome(op, "duplicate", revision=known["server_revision"])
        return _outcome(op, "conflict", "REVISION_ID_REUSED", known["server_revision"])
    prior = current["payload"] if current else {}
    active_revision = _uuid(prior.get("headRevisionID"))
    base_matches = (op.baseRevision or 0) == (current["server_revision"] if current else 0)
    follows_head = base_matches and (parent == active_revision or parent is None)
    if parent is None and follows_head:
        parent = active_revision
    if parent and not db.execute(
        """SELECT 1 FROM draft_revisions WHERE account_id=%s AND entity_type=%s AND entity_id=%s AND revision_id=%s""",
        (*args, parent),
    ).fetchone():
        return _outcome(op, "dependencyMissing", "DRAFT_PARENT_MISSING")
    if current is None and not follows_head:
        return _outcome(op, "conflict", "BASE_REVISION_CONFLICT", 0)

    branches = list(prior.get("branches", []))
    resolves = {_uuid(value) for value in p.get("resolvesRevisionIDs", [])}
    if resolves and (not follows_head or not resolves <= {_uuid(branch["revisionID"]) for branch in branches}):
        return _outcome(op, "conflict", "DRAFT_RESOLUTION_STALE", current["server_revision"] if current else 0)
    if follows_head:
        payload = dict(p)
        if parent:
            payload["parentRevisionID"] = str(parent)
        payload["headRevisionID"] = str(revision_id)
        payload["branches"] = [branch for branch in branches if _uuid(branch["revisionID"]) not in resolves]
    else:
        if len(branches) >= 12:
            return _outcome(op, "conflict", "DRAFT_BRANCH_LIMIT", current["server_revision"])
        payload = {**prior, "branches": [*branches, p]}
    if len(canonical_bytes(payload)) > MAX_PAYLOAD_BYTES * 3:
        return _outcome(op, "conflict", "DRAFT_BRANCH_LIMIT", current["server_revision"] if current else 0)

    server_revision = publish_record(db, head, op.entityType, op.entityID, payload, previous=current)
    db.execute(
        """INSERT INTO draft_revisions(account_id,entity_type,entity_id,revision_id,parent_revision_id,
                                       payload,payload_hash,was_branch,server_revision)
           VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
        (*args, revision_id, parent, Jsonb(p), value_hash, not follows_head, server_revision),
    )
    if follows_head:
        return _outcome(op, "applied", revision=server_revision, data={"headRevisionID": str(revision_id)})
    return _outcome(op, "conflict", "DRAFT_BRANCH_RETAINED", server_revision,
                    {"headRevisionID": str(active_revision), "branchRevisionID": str(revision_id)})


def _delete_learning_record(db, head, entity_type, entity_id, current):
    account_id = head["account_id"]
    revision = publish_delete(db, head, entity_type, entity_id, previous=current)
    if entity_type in DRAFTS:
        db.execute("DELETE FROM draft_revisions WHERE account_id=%s AND entity_type=%s AND entity_id=%s",
                   (account_id, entity_type, entity_id))
    if entity_type == "attempt":
        from .assessment.service import cancel_account_jobs
        from .media import mark_attempt_media_deleted
        mark_attempt_media_deleted(db, head, entity_id)
        cancel_account_jobs(db, account_id, attempt_id=entity_id, reason="attempt_deleted", purge=True)
    if entity_type == "resource":
        from .media import mark_resource_media_deleted
        mark_resource_media_deleted(db, head, entity_id)
    if entity_type == "reviewLog" and current:
        _rebuild_schedule(db, head, _review_card_id(current["payload"]))
    return revision


def _execute_operation(db, head, op, *, importing=False):
    account_id = head["account_id"]
    key = (account_id, op.entityType, op.entityID)
    if op.schemaVersion != SCHEMA:
        return _outcome(op, "rejected", "SCHEMA_UNSUPPORTED")
    if op.entityType not in WRITABLE:
        return _outcome(op, "rejected", "ENTITY_TYPE_NOT_WRITABLE")
    tombstone = lookup_tombstone(db, *key)
    if tombstone:
        if op.command == "delete":
            return _outcome(op, "duplicate", revision=tombstone["server_revision"])
        return _outcome(op, "rejected", "ENTITY_DELETED", tombstone["server_revision"])
    current = lookup_record(db, *key)
    if op.command == "delete":
        if importing or op.payload or op.dependencies:
            return _outcome(op, "rejected", "DELETE_COMMAND_INVALID")
        revision = _delete_learning_record(db, head, op.entityType, op.entityID, current)
        return _outcome(op, "applied", revision=revision)

    expected = "append" if op.entityType in IMMUTABLE else "upsert"
    legal = op.command in {"appendRevision", "resolveConflict"} if op.entityType in DRAFTS else op.command == expected
    if not legal or not _valid_domain_record(op):
        return _outcome(op, "rejected", "LEARNING_COMMAND_INVALID")
    for dependency in op.dependencies:
        if dependency.entityType not in WRITABLE:
            return _outcome(op, "rejected", "DEPENDENCY_TYPE_INVALID")
        if not lookup_record(db, account_id, dependency.entityType, dependency.entityID):
            return _outcome(op, "dependencyMissing", "LEARNING_DEPENDENCY_MISSING")
    if op.entityType in DRAFTS:
        return _draft_branch(db, head, op, current)

    previous_revision = current["server_revision"] if current else 0
    if current and current["payload_hash"] == digest(canonical_bytes(op.payload)):
        return _outcome(op, "duplicate", revision=previous_revision)
    if current and op.entityType in IMMUTABLE:
        return _outcome(op, "conflict", "IMMUTABLE_CONTENT_CONFLICT", previous_revision)
    if (op.baseRevision or 0) != previous_revision:
        return _outcome(op, "conflict", "BASE_REVISION_CONFLICT", previous_revision)
    record_kind = RECORD_ALIASES.get(op.payload["recordKind"], op.payload["recordKind"])
    if current and record_kind in {"learning.lessonRun", "learning.additionalLessonRuns", "lessonRun"} and not importing:
        old_step = current["payload"]["value"].get("step")
        # One offline outbox operation can replace several unsent intermediate steps.
        if type(old_step) is not int or op.payload["value"]["step"] < old_step:
            return _outcome(op, "conflict", "LESSON_TRANSITION_INVALID", previous_revision)
    if op.entityType == "completionEvent" and not importing:
        check = _lesson_completion_check(db, account_id, op)
        if check:
            return _outcome(op, *check)
    revision = publish_record(db, head, op.entityType, op.entityID, op.payload, previous=current)
    if op.entityType == "completionEvent" and not importing:
        _finish_lesson(db, head, op)
    if op.entityType == "reviewLog":
        schedule = _rebuild_schedule(db, head, _review_card_id(op.payload))
        return _outcome(op, "applied", revision=revision, data={"reviewSchedule": schedule})
    return _outcome(op, "applied", revision=revision)


def apply_operation(db, head, op, *, importing=False):
    if not _safe_payload(op.payload):
        return _outcome(op, "rejected", "PAYLOAD_INVALID_OR_TOO_LARGE")
    account_id = head["account_id"]
    fingerprint = digest(canonical_bytes(op.model_dump(mode="json")))
    receipt = db.execute(
        "SELECT request_hash,result FROM mutation_receipts WHERE account_id=%s AND op_id=%s", (account_id, op.opID),
    ).fetchone()
    if receipt:
        if receipt["request_hash"] != fingerprint:
            return _outcome(op, "rejected", "OP_ID_REUSED")
        prior = dict(receipt["result"])
        if prior["status"] == "applied":
            prior["status"] = "duplicate"
        return prior
    result = _execute_operation(db, head, op, importing=importing)
    if result["status"] != "dependencyMissing":
        db.execute(
            "INSERT INTO mutation_receipts(account_id,op_id,request_hash,result) VALUES (%s,%s,%s,%s)",
            (account_id, op.opID, fingerprint, Jsonb(result)),
        )
    return result


@router.post("/v1/sync/push")
def push(body: PushBody, request: Request, session=Depends(require_session), db=Depends(get_db)):
    _write_enabled(request)
    _check_expected(session, body.expectedAccountID)
    if body.protocolVersion != 1:
        raise APIError(409, "SYNC_PROTOCOL_UNSUPPORTED")
    results = []
    for index, operation in enumerate(body.operations):
        with db.transaction():
            lock_session_account(db, session)
            head = lock_sync_head(db, session.account_id)
            results.append(apply_operation(db, head, operation))
            if index == len(body.operations) - 1:
                db.execute(
                    """INSERT INTO client_states(account_id,client_instance_id) VALUES (%s,%s)
                       ON CONFLICT(account_id,client_instance_id) DO UPDATE SET last_seen_at=now()""",
                    (session.account_id, body.clientInstanceID),
                )
    return {"accountID": session.account_id, "syncEpoch": head["sync_epoch"], "results": results}


def _cursor(account, epoch, sequence, upper=None):
    return sign_ticket("sync", {"account": str(account), "epoch": epoch, "seq": sequence, "until": upper})


def _cursor_start(head, cursor):
    if cursor is None:
        epoch, sequence, upper = head["sync_epoch"], 0, None
    else:
        try:
            token = read_ticket("sync", cursor)
            if token["account"] != str(head["account_id"]):
                raise APIError(403, "CURSOR_ACCOUNT_MISMATCH")
            epoch, sequence, upper = token["epoch"], token["seq"], token["until"]
            if type(epoch) is not int or type(sequence) is not int or (upper is not None and type(upper) is not int):
                raise ValueError("cursor fields")
        except (KeyError, ValueError, TypeError) as exc:
            raise APIError(410, "CURSOR_EXPIRED") from exc
    watermark = head["committed_seq"] if upper is None else upper
    if epoch != head["sync_epoch"] or not head["retention_floor"] <= sequence <= watermark <= head["committed_seq"]:
        raise APIError(410, "CURSOR_EXPIRED")
    return sequence, watermark


def _change(row):
    return {"seq": row["seq"], "entityType": row["entity_type"], "entityID": str(row["entity_id"]),
            "serverRevision": row["server_revision"], "schemaVersion": row["schema_version"],
            "kind": row["kind"], "payload": row["payload"]}


@router.get("/v1/sync/pull")
def pull(request: Request, cursor: str | None = Query(None, max_length=2_048),
         limit: int = Query(100, ge=1, le=100), session=Depends(require_session), db=Depends(get_db)):
    _read_enabled(request)
    require_signing_configuration()
    with db.transaction():
        lock_session_account(db, session)
        head = lock_sync_head(db, session.account_id)
        sequence, watermark = _cursor_start(head, cursor)
        items = db.execute(
            """SELECT * FROM sync_changes WHERE account_id=%s AND sync_epoch=%s AND seq>%s AND seq<=%s
               ORDER BY seq LIMIT %s""", (session.account_id, head["sync_epoch"], sequence, watermark, limit),
        ).fetchall()
    end = items[-1]["seq"] if items else sequence
    has_more = end < watermark
    if has_more and not items:
        raise APIError(410, "CURSOR_EXPIRED")
    return {"accountID": session.account_id, "syncEpoch": head["sync_epoch"], "changes": [_change(row) for row in items],
            "nextCursor": _cursor(session.account_id, head["sync_epoch"], end, watermark if has_more else None),
            "hasMore": has_more, "highWatermark": watermark}


def _create_snapshot(db, session, *, export_environment=None):
    require_signing_configuration()
    with db.transaction():
        lock_session_account(db, session)
        head = lock_sync_head(db, session.account_id)
        account_id, snapshot_id = session.account_id, uuid4()
        rows = db.execute(
            """SELECT entity_type,entity_id,server_revision,schema_version,last_seq AS seq,'upsert' AS kind,payload
                 FROM sync_records WHERE account_id=%s
               UNION ALL
               SELECT entity_type,entity_id,server_revision,schema_version,last_seq AS seq,'delete' AS kind,
                   jsonb_build_object('deletedAt',deleted_at) AS payload FROM entity_graveyard WHERE account_id=%s
               ORDER BY seq LIMIT %s""", (account_id, account_id, MAX_SNAPSHOT_ITEMS + 1),
        ).fetchall()
        if len(rows) > MAX_SNAPSHOT_ITEMS:
            raise APIError(413, "SNAPSHOT_LIMIT")
        report_ids = None
        if export_environment is not None:
            reports = db.execute(
                """SELECT id FROM assessment_jobs WHERE account_id=%s AND environment=%s
                   AND execution_state='succeeded' AND report IS NOT NULL
                   ORDER BY created_at DESC,id DESC LIMIT %s""",
                (account_id, export_environment, MAX_SNAPSHOT_ITEMS + 1),
            ).fetchall()
            if len(reports) > MAX_SNAPSHOT_ITEMS:
                raise APIError(413, "SNAPSHOT_LIMIT")
            report_ids = [row["id"] for row in reports]
        db.execute(
            """INSERT INTO sync_snapshots(account_id,id,sync_epoch,high_watermark,expires_at,item_count,export_assessment_ids)
               VALUES(%s,%s,%s,%s,now()+interval '30 minutes',%s,%s)""",
            (account_id, snapshot_id, head["sync_epoch"], head["committed_seq"], len(rows), report_ids),
        )
        if rows:
            with db.cursor() as cursor:
                cursor.executemany(
                    "INSERT INTO sync_snapshot_items(account_id,snapshot_id,position,item) VALUES (%s,%s,%s,%s)",
                    [(account_id, snapshot_id, index, Jsonb(_change(row))) for index, row in enumerate(rows)],
                )
    result = {"snapshotID": snapshot_id, "accountID": account_id, "syncEpoch": head["sync_epoch"],
              "highWatermark": head["committed_seq"], "cursor": _cursor(account_id, head["sync_epoch"], head["committed_seq"])}
    if report_ids is not None:
        result["assessmentReportCount"] = len(report_ids)
    return result


@router.post("/v1/sync/snapshots")
def snapshot(request: Request, session=Depends(require_session), db=Depends(get_db)):
    _read_enabled(request)
    return _create_snapshot(db, session)


@router.get("/v1/me/cloud-records")
def list_cloud_records(request: Request, cursor: str | None = Query(None, max_length=2048),
                       limit: int = Query(40, ge=1, le=100), session=Depends(require_session), db=Depends(get_db)):
    require_signing_configuration()
    account = session.account_id
    environment = ledger_environment(request.app.state.settings.environment)
    after = (2, 0, "", UUID(int=0))
    if cursor is not None:
        try:
            position = read_ticket("cloud-records", cursor)
            if position["account"] != str(account) or position["environment"] != environment:
                raise ValueError("Wrong cloud-record scope")
            after = (position["source"], position["order"], position["type"], UUID(position["id"]))
        except (KeyError, ValueError, TypeError):
            raise APIError(422, "CLOUD_RECORD_CURSOR_INVALID") from None
    with db.transaction():
        lock_session_account(db, session)
        rows = db.execute(
            """WITH records AS (
                 SELECT r.entity_type, r.entity_id,
                        left(coalesce(nullif(r.payload#>>'{value,title}',''),
                                      nullif(r.payload#>>'{value,task,title}',''),
                                      nullif(r.payload#>>'{value,cue,title}','')), 160) AS title,
                        NULL::text AS task_kind, NULL::timestamptz AS created_at, 1 AS source, r.last_seq AS sort_order
                 FROM sync_records AS r WHERE r.account_id=%s AND r.entity_type=ANY(%s)
                 UNION ALL
                 SELECT 'attempt', c.attempt_id, NULL, min(c.task_kind), max(c.granted_at), 0,
                        (extract(epoch FROM max(c.granted_at)) * 1000000)::bigint
                 FROM assessment_consents AS c
                 LEFT JOIN assessment_inputs AS i ON i.consent_id=c.id
                 LEFT JOIN assessment_jobs AS j ON j.consent_id=c.id
                 WHERE c.account_id=%s AND c.environment=%s
                   AND ((c.revoked_at IS NULL AND c.expires_at>now()) OR (i.id IS NOT NULL AND i.purged_at IS NULL)
                        OR j.report IS NOT NULL OR j.execution_state=ANY(%s))
                   AND NOT EXISTS (SELECT 1 FROM sync_records r WHERE r.account_id=c.account_id
                                   AND r.entity_type='attempt' AND r.entity_id=c.attempt_id)
                   AND NOT EXISTS (SELECT 1 FROM entity_graveyard g WHERE g.account_id=c.account_id
                                   AND g.entity_type='attempt' AND g.entity_id=c.attempt_id)
                 GROUP BY c.attempt_id
               ) SELECT * FROM records WHERE (source,sort_order,entity_type,entity_id)<(%s,%s,%s,%s)
                 ORDER BY source DESC,sort_order DESC,entity_type DESC,entity_id DESC LIMIT %s""",
            (account, DELETABLE_CLOUD_RECORDS, account, environment, list(ACTIVE_JOB_STATES), *after, limit + 1),
        ).fetchall()
    next_cursor = None
    if len(rows) > limit:
        rows.pop()
        last = rows[-1]
        next_cursor = sign_ticket("cloud-records", {"account": str(account), "environment": environment,
                                  "source": last["source"], "order": last["sort_order"], "type": last["entity_type"],
                                  "id": str(last["entity_id"])})
    return {"records": [{"entityType": row["entity_type"], "entityID": row["entity_id"], "title": row["title"],
                         "taskKind": row["task_kind"], "createdAt": row["created_at"]} for row in rows], "nextCursor": next_cursor}


@router.delete("/v1/me/cloud-records/{entity_type}/{entity_id}", status_code=204)
def delete_cloud_record(entity_type: str, entity_id: UUID, body: CloudDeletionBody, request: Request,
                        session=Depends(require_session), db=Depends(get_db)):
    account = session.account_id
    _check_expected(session, body.expectedAccountID)
    if entity_type not in DELETABLE_CLOUD_RECORDS:
        raise APIError(404, "CLOUD_RECORD_NOT_FOUND")
    with db.transaction():
        lock_session_account(db, session)
        head = lock_sync_head(db, account)
        if lookup_tombstone(db, account, entity_type, entity_id):
            return
        current = lookup_record(db, account, entity_type, entity_id)
        hosted = current is None and entity_type == "attempt" and db.execute(
            "SELECT 1 FROM assessment_consents WHERE account_id=%s AND environment=%s AND attempt_id=%s LIMIT 1",
            (account, ledger_environment(request.app.state.settings.environment), entity_id),
        ).fetchone()
        if current is None and not hosted:
            raise APIError(404, "CLOUD_RECORD_NOT_FOUND")
        _delete_learning_record(db, head, entity_type, entity_id, current)


@router.post("/v1/me/export")
def export_snapshot(request: Request, session=Depends(require_session), db=Depends(get_db)):
    return _create_snapshot(db, session, export_environment=ledger_environment(request.app.state.settings.environment))


@router.get("/v1/me/export/{snapshot_id}/assessment-reports")
def export_assessment_reports(snapshot_id: UUID, request: Request, offset: int = Query(0, ge=0, le=MAX_SNAPSHOT_ITEMS),
                              limit: int = Query(100, ge=1, le=100), session=Depends(require_session), db=Depends(get_db)):
    environment = ledger_environment(request.app.state.settings.environment)
    with db.transaction():
        lock_session_account(db, session)
        captured = db.execute(
            """SELECT cardinality(export_assessment_ids) AS count, export_assessment_ids[%s:%s] AS ids
               FROM sync_snapshots WHERE account_id=%s AND id=%s AND expires_at>now()
                 AND export_assessment_ids IS NOT NULL""",
            (offset + 1, offset + limit, session.account_id, snapshot_id),
        ).fetchone()
        if not captured:
            raise APIError(404, "SNAPSHOT_UNAVAILABLE")
        if offset > captured["count"]:
            raise APIError(422, "SNAPSHOT_OFFSET_INVALID")
        reports = db.execute(
            """SELECT job.id AS "jobID", job.attempt_id AS "attemptID", job.task_kind AS "taskKind",
                      job.created_at AS "createdAt", job.report
               FROM unnest(%s::uuid[]) WITH ORDINALITY AS captured(id, position)
               JOIN assessment_jobs AS job ON job.id=captured.id
               WHERE job.account_id=%s AND job.environment=%s AND job.execution_state='succeeded' AND job.report IS NOT NULL
               ORDER BY captured.position""",
            (captured["ids"], session.account_id, environment),
        ).fetchall()
        if len(reports) != len(captured["ids"]):
            raise APIError(404, "SNAPSHOT_UNAVAILABLE")
    end = offset + len(reports)
    return {"reports": reports, "nextOffset": end if end < captured["count"] else None}


@router.get("/v1/sync/snapshots/{snapshot_id}")
def snapshot_page(snapshot_id: UUID, offset: int = Query(0, ge=0, le=MAX_SNAPSHOT_ITEMS),
                  limit: int = Query(100, ge=1, le=100), session=Depends(require_session), db=Depends(get_db)):
    with db.transaction():
        lock_session_account(db, session)
        value = db.execute(
            """SELECT item_count FROM sync_snapshots WHERE account_id=%s AND id=%s AND expires_at>now()""",
            (session.account_id, snapshot_id),
        ).fetchone()
        if not value:
            raise APIError(404, "SNAPSHOT_UNAVAILABLE")
        if offset > value["item_count"]:
            raise APIError(422, "SNAPSHOT_OFFSET_INVALID")
        rows = db.execute(
            """SELECT item FROM sync_snapshot_items WHERE account_id=%s AND snapshot_id=%s AND position>=%s
               ORDER BY position LIMIT %s""", (session.account_id, snapshot_id, offset, limit),
        ).fetchall()
    end = offset + len(rows)
    return {"records": [row["item"] for row in rows], "nextOffset": end if end < value["item_count"] else None,
            "hasMore": end < value["item_count"]}


def _import_record(db, owner, import_id):
    row = db.execute(
        "SELECT * FROM profile_imports WHERE account_id=%s AND id=%s", (owner, import_id),
    ).fetchone()
    if not row:
        raise APIError(404, "IMPORT_NOT_FOUND")
    return row


def _import_receipt(db, row):
    chunks = db.execute(
        "SELECT number FROM import_chunks WHERE account_id=%s AND import_id=%s ORDER BY number",
        (row["account_id"], row["id"]),
    ).fetchall() if row["status"] != "committed" else []
    return {"migrationID": row["id"], "status": row["status"], "receipt": row["receipt"],
            "receivedChunks": list(range(len(row["chunk_hashes"]))) if row["status"] == "committed"
            else [chunk["number"] for chunk in chunks], "totalChunks": len(row["chunk_hashes"])}


@router.post("/v1/profile-imports")
def create_import(body: ImportBody, request: Request, session=Depends(require_session), db=Depends(get_db)):
    _write_enabled(request)
    _check_expected(session, body.expectedAccountID)
    fingerprint = digest(canonical_bytes(body.model_dump(mode="json")))
    with db.transaction():
        lock_session_account(db, session)
        prior = db.execute("SELECT * FROM profile_imports WHERE account_id=%s AND id=%s",
                           (session.account_id, body.migrationID)).fetchone()
        if prior:
            if fingerprint != prior["manifest_hash"]:
                raise APIError(409, "IMPORT_ID_REUSED")
            return _import_receipt(db, prior)
        row = db.execute(
            """INSERT INTO profile_imports(account_id,id,source_profile_id,local_sequence,manifest_hash,chunk_hashes,
                                           include_recordings,include_private_resources,status)
               VALUES(%s,%s,%s,%s,%s,%s,%s,%s,'prepared') RETURNING *""",
            (session.account_id, body.migrationID, body.sourceProfileID, body.localSequence, fingerprint, body.chunkHashes,
             body.includeRecordings, body.includePrivateResources),
        ).fetchone()
        return _import_receipt(db, row)


@router.get("/v1/profile-imports/{import_id}")
def get_import(import_id: UUID, session=Depends(require_session), db=Depends(get_db)):
    with db.transaction():
        lock_session_account(db, session)
        return _import_receipt(db, _import_record(db, session.account_id, import_id))


@router.put("/v1/profile-imports/{import_id}/chunks/{index}")
async def upload_chunk(import_id: UUID, index: int, request: Request,
                       sha256: Annotated[HASH, Header(alias="X-Chunk-SHA256")],
                       session=Depends(require_session), db=Depends(get_db)):
    _write_enabled(request)
    stream = bytearray()
    async for block in request.stream():
        if len(stream) + len(block) > MAX_CHUNK_BYTES:
            raise APIError(413, "IMPORT_CHUNK_TOO_LARGE")
        stream.extend(block)
    if digest(bytes(stream)).hex() != sha256:
        raise APIError(422, "IMPORT_CHUNK_HASH_MISMATCH")
    try:
        operations = IMPORT_OPERATIONS.validate_json(stream)
    except ValidationError as exc:
        raise APIError(422, "IMPORT_CHUNK_INVALID") from exc

    with db.transaction():
        lock_session_account(db, session)
        row = _import_record(db, session.account_id, import_id)
        hashes = row["chunk_hashes"]
        if not 0 <= index < len(hashes) or sha256 != hashes[index]:
            raise APIError(409, "IMPORT_CHUNK_CONFLICT")
        if row["status"] == "committed":
            return _import_receipt(db, row)
        db.execute(
            """INSERT INTO import_chunks(account_id,import_id,number,sha256,operations) VALUES(%s,%s,%s,%s,%s)
               ON CONFLICT(account_id,import_id,number) DO NOTHING""",
            (session.account_id, import_id, index, sha256, Jsonb([op.model_dump(mode="json") for op in operations])),
        )
        db.execute("UPDATE profile_imports SET status='uploading' WHERE account_id=%s AND id=%s", (session.account_id, import_id))
        row["status"] = "uploading"
        return _import_receipt(db, row)


@router.post("/v1/profile-imports/{import_id}/commit")
def commit_import(import_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    _write_enabled(request)
    with db.transaction():
        lock_session_account(db, session)
        head = lock_sync_head(db, session.account_id)
        row = _import_record(db, session.account_id, import_id)
        if row["status"] == "committed":
            return _import_receipt(db, row)
        parts = db.execute(
            "SELECT * FROM import_chunks WHERE account_id=%s AND import_id=%s ORDER BY number",
            (session.account_id, import_id),
        ).fetchall()
        if [part["sha256"] for part in parts] != row["chunk_hashes"]:
            raise APIError(409, "IMPORT_CHUNKS_INCOMPLETE")
        applied = 0
        processed, entities, completions, bases = set(), set(), [], []
        for part in parts:
            for op in IMPORT_OPERATIONS.validate_python(part["operations"]):
                entity = (op.entityType, op.entityID)
                private_resource = op.entityType == "resource" or op.payload.get("recordKind") in (
                    "resources.transcripts", "resourcesTranscripts",
                )
                if op.opID in processed or (private_resource and not row["include_private_resources"]):
                    raise APIError(409, "IMPORT_SCOPE_INVALID")
                if entity in entities:
                    raise APIError(409, "IMPORT_DUPLICATE_ENTITY")
                processed.add(op.opID)
                entities.add(entity)
                outcome = apply_operation(db, head, op, importing=True)
                if outcome["status"] not in {"applied", "duplicate"} and outcome.get("code") != "DRAFT_BRANCH_RETAINED":
                    raise APIError(409, "IMPORT_COMMAND_CONFLICT", details={"opID": str(op.opID), "code": outcome.get("code")})
                if outcome["status"] != "duplicate":
                    applied += 1
                bases.append({"opID": str(op.opID), "serverRevision": outcome["serverRevision"],
                              "draftRevisionID": op.payload.get("revisionID") if op.entityType in DRAFTS else None})
                if op.entityType == "completionEvent":
                    completions.append(op)
        for completion in completions:
            if _lesson_completion_check(db, session.account_id, completion) is None:
                _finish_lesson(db, head, completion, historical=True)
        receipt = {"itemCount": applied, "localSequence": row["local_sequence"], "highWatermark": head["committed_seq"],
                   "recordBases": bases}
        row = db.execute(
            "UPDATE profile_imports SET status='committed',receipt=%s WHERE account_id=%s AND id=%s RETURNING *",
            (Jsonb(receipt), session.account_id, import_id),
        ).fetchone()
        db.execute("DELETE FROM import_chunks WHERE account_id=%s AND import_id=%s", (session.account_id, import_id))
        return _import_receipt(db, row)


def purge_account_sync(db, account_id):
    for table in (
        "sync_records", "draft_revisions", "entity_graveyard", "sync_changes", "mutation_receipts",
        "client_states", "sync_snapshots", "profile_imports", "review_schedule_projections", "sync_heads",
    ):
        db.execute(f"DELETE FROM {table} WHERE account_id=%s", (account_id,))


def cleanup_sync(db):
    db.execute("DELETE FROM sync_snapshots WHERE expires_at < now()")
