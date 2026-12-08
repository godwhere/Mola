"""Private object uploads, verification, download tickets, and physical cleanup."""

from contextlib import suppress
from datetime import timedelta
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import tempfile
from typing import Literal
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Request, Response
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field, model_validator
from starlette.background import BackgroundTask

from .database import get_db
from .errors import APIError
from .identity import (
    assert_active_family, lock_active_account, lock_session_account, now, read_ticket, require_session,
    require_signing_configuration, sign_ticket,
)
from .sync import lock_sync_head, lookup_record, lookup_tombstone, publish_delete, publish_record, writes_enabled

router = APIRouter(tags=["media"])
MAX_UPLOAD_BYTES = 32 * 1_024 * 1_024
MAX_TEXT_BYTES = 2 * 1_024 * 1_024
ACCOUNT_BYTES = 512 * 1_024 * 1_024
UPLOAD_LIFETIME = timedelta(minutes=15)
DOWNLOAD_LIFETIME = timedelta(minutes=2)
TEXT_TYPES = {"text/plain", "application/json"}
RESOURCE_TYPES = {
    "original.m4a": {"audio/mp4", "audio/m4a"},
    "original.wav": {"audio/wav"},
    "original.mp3": {"audio/mpeg"},
    "original.txt": {"text/plain"},
    "original.json": {"application/json"},
    "transcript.txt": {"text/plain"},
}
ORIGINAL_FILENAMES = {
    "audio": {"original.m4a", "original.wav", "original.mp3"},
    "text": {"original.txt"},
    "studyPackage": {"original.json"},
}


class UploadBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    mediaID: UUID
    attemptID: UUID | None = None
    resourceID: UUID | None = None
    resourcePart: Literal["original", "transcript"] | None = None
    filename: str | None = Field(default=None, max_length=80)
    contentType: Literal["audio/mp4", "audio/m4a", "audio/wav", "audio/mpeg", "text/plain", "application/json"]
    byteCount: int = Field(strict=True, ge=1, le=2**63 - 1)
    sha256: str = Field(pattern=r"^[a-f0-9]{64}$")

    @model_validator(mode="after")
    def check_source(self):
        fields = (self.resourceID, self.resourcePart, self.filename)
        if self.attemptID is None and all(field is not None for field in fields):
            return self
        if self.attemptID is not None and all(field is None for field in fields) and self.contentType not in TEXT_TYPES:
            return self
        raise ValueError("Expected one attempt or one identified resource part")


def _settings(request):
    settings = request.app.state.settings
    if not settings.media_enabled:
        raise APIError(404, "MEDIA_DISABLED")
    return settings


def _record(db, account_id, media_id):
    return db.execute(
        "SELECT * FROM media_assets WHERE account_id=%s AND media_id=%s",
        (account_id, media_id),
    ).fetchone()


def _require_visible(row):
    if not row:
        raise APIError(404, "MEDIA_NOT_FOUND")
    if row["status"] in {"deleting", "deleted"}:
        raise APIError(410, "MEDIA_DELETED")
    return row


def _attempt(db, account_id, attempt_id):
    row = lookup_record(db, account_id, "attempt", attempt_id)
    if not row:
        raise APIError(409, "MEDIA_ATTEMPT_MISSING", retryable=True)
    envelope = row["payload"]
    value = envelope.get("value", {})
    if envelope.get("recordKind") not in {
        "speaking.attempts", "speakingAttempts", "articles.recordings", "articlesRecordings"
    } and value.get("kind") != "speaking":
        raise APIError(422, "MEDIA_ATTEMPT_TYPE_INVALID")
    expected = value.get("sha256")
    return str(expected).lower() if expected else None


def _public_media(row):
    value = {"mediaID": row["media_id"], "status": row["status"], "byteCount": row["byte_count"],
             "sha256": row["sha256"], "contentType": row["content_type"]}
    if row["attempt_id"] is not None:
        value["attemptID"] = row["attempt_id"]
    else:
        value.update(resourceID=row["resource_id"], resourcePart=row["resource_part"], filename=row["source_filename"])
    return value


def _validate_resource(db, account_id, resource_id, part, filename, content_type, byte_count, sha256):
    source = lookup_record(db, account_id, "resource", resource_id)
    if not source:
        if lookup_tombstone(db, account_id, "resource", resource_id):
            raise APIError(410, "MEDIA_RESOURCE_DELETED")
        raise APIError(409, "MEDIA_RESOURCE_MISSING", retryable=True)
    record = source["payload"].get("value", {})
    revision = record.get("transcriptOriginal" if part == "transcript" else "original")
    kind = record.get("kind")
    if part == "transcript":
        valid_kind = kind == "audio" and filename == "transcript.txt"
    else:
        valid_kind = isinstance(kind, str) and filename in ORIGINAL_FILENAMES.get(kind, set())
    if not valid_kind or content_type not in RESOURCE_TYPES.get(filename, set()) or not isinstance(revision, dict):
        raise APIError(422, "MEDIA_RESOURCE_PART_INVALID")
    if revision.get("filename") != filename or type(revision.get("byteCount")) is not int or \
            revision["byteCount"] != byte_count or revision.get("sha256") != sha256:
        raise APIError(422, "MEDIA_RESOURCE_METADATA_MISMATCH")


def _validate_binding(db, row):
    if row["resource_id"] is not None:
        _validate_resource(db, row["account_id"], row["resource_id"], row["resource_part"], row["source_filename"],
                           row["content_type"], row["byte_count"], row["sha256"])
    else:
        expected = _attempt(db, row["account_id"], row["attempt_id"])
        if expected and expected != row["sha256"]:
            raise APIError(422, "MEDIA_ATTEMPT_HASH_MISMATCH")


def _object_path(settings, row):
    return settings.media_root / "accounts" / str(row["account_id"]) / str(row["object_id"])


def _upload_staging(settings, row):
    return settings.media_root / "uploads" / str(row["account_id"]) / str(row["object_id"])


def _ticket(scope, row, session, expires):
    return sign_ticket(scope, {
        "account": str(row["account_id"]), "media": str(row["media_id"]), "assetGeneration": row["generation"],
        "session": str(session.session_id), "authEpoch": session.auth_epoch, "sessionGeneration": session.generation,
        "expires": int(expires.timestamp()),
    })


def _ticket_fields(scope, encoded):
    try:
        raw = read_ticket(scope, encoded)
        fields = {
            "account": UUID(raw["account"]), "media": UUID(raw["media"]), "asset_generation": int(raw["assetGeneration"]),
            "session": UUID(raw["session"]), "auth_epoch": int(raw["authEpoch"]),
            "session_generation": int(raw["sessionGeneration"]), "expires": int(raw["expires"]),
        }
        if now().timestamp() >= fields["expires"]:
            raise ValueError("expired")
        return fields
    except (ValueError, KeyError, TypeError, OverflowError) as exc:
        raise APIError(401, "MEDIA_TICKET_INVALID") from exc


def _ticket_asset(db, fields):
    lock_active_account(db, fields["account"])
    assert_active_family(db, fields["account"], fields["session"], fields["auth_epoch"], fields["session_generation"])
    row = _require_visible(_record(db, fields["account"], fields["media"]))
    if row["generation"] != fields["asset_generation"] or now().timestamp() >= fields["expires"]:
        raise APIError(401, "MEDIA_TICKET_INVALID")
    _validate_binding(db, row)
    return row


def _assert_quota(db, owner, media_id, new_size):
    reserved = db.execute(
        """SELECT coalesce(sum(byte_count),0) AS total FROM media_assets WHERE account_id=%s AND media_id<>%s
           AND (status='ready' OR (status IN ('uploadPending','uploadedUnverified') AND cleanup_at>now()))""",
        (owner, media_id),
    ).fetchone()["total"]
    if reserved + new_size > ACCOUNT_BYTES:
        raise APIError(413, "MEDIA_QUOTA_EXCEEDED")


@router.post("/v1/media/uploads")
def create_upload(body: UploadBody, request: Request, session=Depends(require_session), db=Depends(get_db)):
    settings = _settings(request)
    if not writes_enabled(settings):
        raise APIError(403, "SYNC_UPLOAD_DISABLED")
    require_signing_configuration()
    maximum = MAX_TEXT_BYTES if body.contentType in TEXT_TYPES else MAX_UPLOAD_BYTES
    if body.byteCount > maximum:
        raise APIError(413, "MEDIA_TOO_LARGE")
    account = session.account_id
    expiry = now() + UPLOAD_LIFETIME
    with db.transaction():
        lock_session_account(db, session)
        binding = {
            "account_id": account, "attempt_id": body.attemptID, "resource_id": body.resourceID,
            "resource_part": body.resourcePart, "source_filename": body.filename,
            "content_type": body.contentType, "byte_count": body.byteCount, "sha256": body.sha256,
        }
        _validate_binding(db, binding)
        row = _record(db, account, body.mediaID)
        if row is not None:
            _require_visible(row)
            if any(row[key] != value for key, value in binding.items()):
                raise APIError(409, "MEDIA_ID_REUSED")
            if row["status"] == "ready":
                return {**_public_media(row), "uploadPath": None, "expiresAt": None}
        _assert_quota(db, account, body.mediaID, body.byteCount)
        if body.resourceID and row is None:
            existing = db.execute(
                """SELECT media_id FROM media_assets WHERE account_id=%s AND resource_id=%s AND resource_part=%s
                   AND status IN ('uploadPending','uploadedUnverified','ready')""",
                (account, body.resourceID, body.resourcePart),
            ).fetchone()
            if existing:
                raise APIError(409, "MEDIA_RESOURCE_PART_TAKEN", details={"mediaID": str(existing["media_id"])})
        cleanup_time = expiry + timedelta(days=1)
        row = db.execute(
            """INSERT INTO media_assets(account_id,media_id,attempt_id,resource_id,resource_part,source_filename,
                                        object_id,content_type,byte_count,sha256,status,upload_expires_at,cleanup_at)
               VALUES(%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,'uploadPending',%s,%s)
               ON CONFLICT(account_id,media_id) DO UPDATE SET upload_expires_at=excluded.upload_expires_at,
                 cleanup_at=excluded.cleanup_at,updated_at=now() RETURNING *""",
            (account, body.mediaID, body.attemptID, body.resourceID, body.resourcePart, body.filename, uuid4(),
             body.contentType, body.byteCount, body.sha256, expiry, cleanup_time),
        ).fetchone()
    token = _ticket("media-upload", row, session, expiry)
    return {**_public_media(row), "uploadPath": f"/v1/media/object-upload/{token}", "expiresAt": expiry}


def _open_file(path):
    descriptor = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    contents = os.fdopen(descriptor, "rb")
    file_info = os.fstat(contents.fileno())
    if not stat.S_ISREG(file_info.st_mode):
        contents.close()
        raise APIError(409, "MEDIA_OBJECT_INVALID")
    return contents, file_info.st_size


def _atoms(contents, start, end):
    position = start
    while position + 8 <= end:
        contents.seek(position)
        header = contents.read(8)
        if len(header) != 8:
            return
        length, kind = struct.unpack(">I4s", header)
        offset = position + 8
        if length == 1:
            extended = contents.read(8)
            if len(extended) != 8:
                return
            length = struct.unpack(">Q", extended)[0]
            offset += 8
        elif length == 0:
            length = end - position
        next_position = position + length
        if next_position < offset or next_position > end:
            return
        yield kind, offset, next_position
        position = next_position


def _is_audio_mp4(contents, size):
    ftyp = False
    data = False
    handlers = set()
    for kind, start, end in _atoms(contents, 0, size):
        if kind == b"ftyp" and end - start >= 8:
            ftyp = True
        elif kind == b"mdat" and end > start:
            data = True
        elif kind == b"moov":
            for track_type, track_start, track_end in _atoms(contents, start, end):
                if track_type != b"trak":
                    continue
                for media_type, media_start, media_end in _atoms(contents, track_start, track_end):
                    if media_type != b"mdia":
                        continue
                    for handler_type, handler_start, handler_end in _atoms(contents, media_start, media_end):
                        if handler_type == b"hdlr" and handler_end - handler_start >= 12:
                            contents.seek(handler_start + 8)
                            handlers.add(contents.read(4))
    return ftyp and data and b"soun" in handlers and b"vide" not in handlers


def _is_wav(contents, size):
    header = contents.read(12)
    if len(header) != 12 or header[:4] != b"RIFF" or header[8:12] != b"WAVE":
        return False
    declared_end = struct.unpack("<I", header[4:8])[0] + 8
    if declared_end > size:
        return False
    kinds = set()
    position = 12
    while position + 8 <= declared_end:
        contents.seek(position)
        header = contents.read(8)
        if len(header) != 8:
            break
        kind, chunk_size = struct.unpack("<4sI", header)
        if position + 8 + chunk_size > declared_end:
            return False
        if kind == b"data" and chunk_size > 0 or kind == b"fmt " and chunk_size >= 16:
            kinds.add(kind)
        position += 8 + chunk_size + chunk_size % 2
        if kinds == {b"data", b"fmt "}:
            return True
    return False


def _is_mp3(contents, size):
    header = contents.read(10)
    if header[:3] == b"ID3":
        if len(header) < 10 or any(value > 127 for value in header[6:]):
            return False
        tag_bytes = sum(value << (7 * (3 - index)) for index, value in enumerate(header[6:]))
        contents.seek(10 + tag_bytes + (10 if header[5] & 16 else 0))
        header = contents.read(4)
    return size > 4 and len(header) >= 4 and header[0] == 255 and header[1] & 224 == 224


def _invalid_json_constant(_constant):
    raise ValueError("nonfinite JSON value")


def _is_text(contents, content_type):
    try:
        text = contents.read(MAX_TEXT_BYTES + 1).decode("utf-8-sig")
        if not text.strip() or "\x00" in text:
            return False
        if content_type == "application/json":
            return isinstance(json.loads(text, parse_constant=_invalid_json_constant), dict)
        return True
    except (UnicodeError, ValueError, RecursionError):
        return False


def _verify_bytes(path, row):
    try:
        file, size = _open_file(path)
    except OSError as exc:
        raise APIError(409, "MEDIA_OBJECT_MISSING", retryable=True) from exc
    with file:
        if size != row["byte_count"] or hashlib.file_digest(file, "sha256").hexdigest() != row["sha256"]:
            raise APIError(422, "MEDIA_CONTENT_MISMATCH")
        file.seek(0)
        content_type = row["content_type"]
        if content_type in TEXT_TYPES:
            valid = _is_text(file, content_type)
        elif content_type == "audio/wav":
            valid = _is_wav(file, size)
        elif content_type == "audio/mpeg":
            valid = _is_mp3(file, size)
        else:
            valid = _is_audio_mp4(file, size)
        if not valid:
            raise APIError(422, "MEDIA_FORMAT_MISMATCH")


@router.put("/v1/media/object-upload/{ticket}", status_code=204)
async def upload_object(ticket: str, request: Request, db=Depends(get_db)):
    settings = _settings(request)
    fields = _ticket_fields("media-upload", ticket)
    with db.transaction():
        row = _ticket_asset(db, fields)
        if row["status"] == "ready":
            return Response(status_code=204)
        content_type = request.headers.get("content-type", "").split(";", 1)[0].strip().lower()
        if content_type != row["content_type"]:
            raise APIError(422, "MEDIA_CONTENT_TYPE_MISMATCH")
        raw_length = request.headers.get("content-length")
        if raw_length is not None and (not raw_length.isascii() or not raw_length.isdecimal()
                                       or len(raw_length) > 10 or int(raw_length) != row["byte_count"]):
            raise APIError(422, "MEDIA_CONTENT_MISMATCH")
        stage_dir = _upload_staging(settings, row)
        stage_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        temporary = tempfile.NamedTemporaryFile(dir=stage_dir, prefix="part-", delete=False)
    staged = Path(temporary.name)
    try:
        size = 0
        with temporary:
            async for block in request.stream():
                size += len(block)
                if size > row["byte_count"]:
                    raise APIError(413, "MEDIA_TOO_LARGE")
                temporary.write(block)
            temporary.flush()
            os.fsync(temporary.fileno())
        _verify_bytes(staged, row)

        with db.transaction():
            current = _ticket_asset(db, fields)
            if current["status"] == "ready":
                return Response(status_code=204)
            destination = _object_path(settings, current)
            destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            os.replace(staged, destination)
            db.execute(
                """UPDATE media_assets SET status='uploadedUnverified',updated_at=now()
                   WHERE account_id=%s AND media_id=%s""", (current["account_id"], current["media_id"]),
            )
        return Response(status_code=204)
    finally:
        with suppress(FileNotFoundError):
            staged.unlink()


@router.post("/v1/media/{media_id}/complete")
def complete_upload(media_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    settings = _settings(request)
    owner = session.account_id
    with db.transaction():
        lock_session_account(db, session)
        prior = _require_visible(_record(db, owner, media_id))
        if prior["status"] == "ready":
            return _public_media(prior)
        if prior["status"] != "uploadedUnverified":
            raise APIError(409, "MEDIA_UPLOAD_INCOMPLETE", retryable=True)
    _verify_bytes(_object_path(settings, prior), prior)
    with db.transaction():
        lock_session_account(db, session)
        head = lock_sync_head(db, owner)
        row = _require_visible(_record(db, owner, media_id))
        if row["status"] == "ready":
            return _public_media(row)
        if prior["generation"] != row["generation"] or row["status"] != "uploadedUnverified":
            raise APIError(409, "MEDIA_UPLOAD_CHANGED", retryable=True)
        _validate_binding(db, row)
        row = db.execute(
            """UPDATE media_assets SET status='ready',cleanup_at=NULL,updated_at=now()
               WHERE account_id=%s AND media_id=%s RETURNING *""", (owner, media_id),
        ).fetchone()
        payload = _public_media(row)
        normalized = {key: str(value) if isinstance(value, UUID) else value for key, value in payload.items()}
        publish_record(db, head, "mediaAsset", media_id, normalized)
        return payload


@router.get("/v1/media/{media_id}")
def media_status(media_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    _settings(request)
    with db.transaction():
        lock_session_account(db, session)
        row = _require_visible(_record(db, session.account_id, media_id))
        if row["status"] == "ready":
            _validate_binding(db, row)
        return _public_media(row)


@router.get("/v1/media/{media_id}/download")
def download_ticket(media_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    _settings(request)
    expiry = min(session.access_expires_at, now() + DOWNLOAD_LIFETIME)
    with db.transaction():
        lock_session_account(db, session)
        row = _require_visible(_record(db, session.account_id, media_id))
        if row["status"] != "ready":
            raise APIError(409, "MEDIA_NOT_READY", retryable=True)
        _validate_binding(db, row)
        token = _ticket("media-download", row, session, expiry)
    return {"downloadPath": f"/v1/media/object-download/{token}", "expiresAt": expiry}


def _file_chunks(contents):
    with contents:
        while chunk := contents.read(131_072):
            yield chunk


@router.get("/v1/media/object-download/{ticket}")
def download_object(ticket: str, request: Request, db=Depends(get_db)):
    settings = _settings(request)
    fields = _ticket_fields("media-download", ticket)
    with db.transaction():
        row = _ticket_asset(db, fields)
        if row["status"] != "ready":
            raise APIError(409, "MEDIA_NOT_READY", retryable=True)
        try:
            contents, size = _open_file(_object_path(settings, row))
        except OSError as exc:
            raise APIError(409, "MEDIA_OBJECT_MISSING", retryable=True) from exc
        if size != row["byte_count"]:
            contents.close()
            raise APIError(409, "MEDIA_OBJECT_INVALID")
    return StreamingResponse(_file_chunks(contents), media_type=row["content_type"],
                             headers={"Content-Length": str(size)}, background=BackgroundTask(contents.close))


def _begin_delete(db, head, row):
    if row["status"] in {"deleting", "deleted"}:
        return
    owner, media_id = row["account_id"], row["media_id"]
    db.execute(
        """UPDATE media_assets SET status='deleting',generation=generation+1,cleanup_at=now(),updated_at=now()
           WHERE account_id=%s AND media_id=%s""", (owner, media_id),
    )
    published = lookup_record(db, owner, "mediaAsset", media_id)
    publish_delete(db, head, "mediaAsset", media_id, previous=published)


@router.delete("/v1/media/{media_id}", status_code=202)
def delete_media(media_id: UUID, request: Request, session=Depends(require_session), db=Depends(get_db)):
    _settings(request)
    with db.transaction():
        lock_session_account(db, session)
        head = lock_sync_head(db, session.account_id)
        row = _record(db, session.account_id, media_id)
        if not row:
            raise APIError(404, "MEDIA_NOT_FOUND")
        _begin_delete(db, head, row)
    return {"mediaID": media_id, "status": "deleted" if row["status"] == "deleted" else "deleting"}


def mark_attempt_media_deleted(db, head, attempt_id):
    rows = db.execute(
        "SELECT * FROM media_assets WHERE account_id=%s AND attempt_id=%s ORDER BY media_id",
        (head["account_id"], attempt_id),
    ).fetchall()
    for row in rows:
        _begin_delete(db, head, row)


def mark_resource_media_deleted(db, head, resource_id):
    rows = db.execute(
        "SELECT * FROM media_assets WHERE account_id=%s AND resource_id=%s ORDER BY media_id",
        (head["account_id"], resource_id),
    ).fetchall()
    for row in rows:
        _begin_delete(db, head, row)


def _remove_tree(root):
    try:
        shutil.rmtree(root)
    except FileNotFoundError:
        return


def cleanup_account_objects(settings, account_id):
    _remove_tree(settings.media_root / "accounts" / str(account_id))
    _remove_tree(settings.media_root / "uploads" / str(account_id))


def run_media_cleanup(db, settings) -> bool:
    candidate = db.execute(
        """SELECT m.account_id,m.media_id FROM media_assets m JOIN accounts a ON a.id=m.account_id
           WHERE a.status='active' AND m.cleanup_at<=now() ORDER BY m.cleanup_at LIMIT 1""",
    ).fetchone()
    if not candidate:
        return False
    owner, media_id = candidate["account_id"], candidate["media_id"]
    with db.transaction():
        try:
            lock_active_account(db, owner)
        except APIError as exc:
            if exc.status in {401, 410}:
                return True
            raise
        row = _record(db, owner, media_id)
        if not row or row["cleanup_at"] is None or row["cleanup_at"] > now():
            return True
        try:
            _object_path(settings, row).unlink(missing_ok=True)
            _remove_tree(_upload_staging(settings, row))
        except OSError:
            delay = min(3_600, 30 * 2 ** min(row["cleanup_attempts"], 7))
            db.execute(
                """UPDATE media_assets SET cleanup_attempts=cleanup_attempts+1,cleanup_at=now()+(%s * interval '1 second')
                   WHERE account_id=%s AND media_id=%s""", (delay, owner, media_id),
            )
        else:
            db.execute(
                """UPDATE media_assets SET status=%s,generation=generation+1,cleanup_at=NULL,updated_at=now()
                   WHERE account_id=%s AND media_id=%s""",
                ("deleted" if row["status"] == "deleting" else "uploadPending", owner, media_id),
            )
    return True
