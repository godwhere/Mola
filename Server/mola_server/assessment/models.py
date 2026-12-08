from dataclasses import dataclass
from hashlib import sha256
import json
import os
import re
from typing import Annotated, Literal
from uuid import UUID

from fastapi import Header
from pydantic import BaseModel, ConfigDict, Field

from ..config import Settings
from ..errors import APIError
from ..usage import TEXT_ASSESSMENT


TaskKind = Literal["writing", "speaking"]
InputHash = Annotated[str, Field(pattern=r"^[0-9a-f]{64}$")]
PositiveVersion = Annotated[int, Field(strict=True, gt=0, le=2_147_483_647)]
MAX_PROMPT_BYTES = 4_000
MAX_TEXT_BYTES = 12_000
INPUT_RETENTION_HOURS = 24
FIELDS = ["prompt", "text"]
DIMENSIONS = {
    "writing": ("taskResponse", "coherence", "vocabulary", "grammar"),
    "speaking": ("organization", "vocabulary", "grammar"),
}
PURPOSE = {"writing": "writingFeedback", "speaking": "speakingFeedback"}
RUBRIC_VERSION = 1
PROMPT_VERSION = 1


class AssessmentBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    attemptID: UUID
    taskKind: TaskKind
    inputHash: InputHash
    policyVersion: PositiveVersion


class ConsentBody(AssessmentBody):
    recipientID: str = Field(min_length=1, max_length=80)
    purpose: str = Field(min_length=1, max_length=80)
    fields: list[str] = Field(max_length=8)
    mediaIDs: list[UUID] = Field(max_length=8)
    routingFingerprint: InputHash | None = None


class InputBody(AssessmentBody):
    consentID: UUID
    contentID: str = Field(pattern=r"^[A-Za-z0-9._:-]{1,160}$")
    contentVersion: PositiveVersion
    revisionID: UUID | None = None
    prompt: str = Field(min_length=1, max_length=MAX_PROMPT_BYTES)
    text: str = Field(min_length=1, max_length=MAX_TEXT_BYTES)
    mediaIDs: list[UUID] = Field(max_length=8)


class JobBody(AssessmentBody):
    inputID: UUID
    consentID: UUID


def idempotency_key(value: Annotated[str, Header(alias="Idempotency-Key")]) -> str:
    if not re.fullmatch(r"[A-Za-z0-9._-]{1,128}", value):
        raise APIError(422, "invalid_idempotency_key")
    return value


def request_fingerprint(body: BaseModel) -> str:
    values = body.model_dump(mode="json")
    if isinstance(body, ConsentBody) and body.routingFingerprint is None:
        # A retry for a consent accepted by an older client must still match its stored request.
        values.pop("routingFingerprint")
    encoded = json.dumps(values, sort_keys=True, ensure_ascii=True,
                         separators=(",", ":")).encode("ascii")
    return sha256(encoded).hexdigest()


def input_hash(*, task_kind, attempt_id, content_id, content_version, revision_id, prompt, text) -> str:
    """Hash the exact disclosed UTF-8 bytes using the client-compatible v1 format."""
    digest = sha256(b"MOLA-ASSESSMENT-TEXT-1\n")
    fields = (task_kind, str(attempt_id).lower(), content_id, str(content_version),
              str(revision_id).lower() if revision_id else "", prompt, text)
    for field in fields:
        encoded = field.encode("utf-8")
        digest.update(str(len(encoded)).encode("ascii"))
        digest.update(b":")
        digest.update(encoded)
    return digest.hexdigest()


def validate_input(body: InputBody, *, max_prompt_bytes: int, max_text_bytes: int) -> None:
    if body.mediaIDs:
        raise APIError(422, "media_not_supported")
    for value, maximum in ((body.prompt, max_prompt_bytes), (body.text, max_text_bytes)):
        try:
            length = len(value.encode("utf-8"))
        except UnicodeEncodeError:
            raise APIError(422, "invalid_assessment_text") from None
        if length > maximum or not value.strip() or "\x00" in value:
            raise APIError(422, "invalid_assessment_text")
    actual = input_hash(task_kind=body.taskKind, attempt_id=body.attemptID, content_id=body.contentID,
                        content_version=body.contentVersion, revision_id=body.revisionID,
                        prompt=body.prompt, text=body.text)
    if actual != body.inputHash:
        raise APIError(422, "input_hash_mismatch")


@dataclass(frozen=True, slots=True)
class AssessmentPolicy:
    recipient_id: str
    recipient_name: str
    model: str
    recipient_retention: str
    version: int
    daily_limit: int

    def option(self, task: TaskKind) -> dict:
        return {
            "taskKind": task,
            "mode": "textOnly",
            "recipientID": self.recipient_id,
            "recipientName": self.recipient_name,
            "purpose": PURPOSE[task],
            "fields": FIELDS,
            "mediaKinds": [],
            "retention": {"localInputHours": INPUT_RETENTION_HOURS, "recipient": self.recipient_retention},
            "policyVersion": self.version,
            "rubricVersion": RUBRIC_VERSION,
            "promptVersion": PROMPT_VERSION,
            "serviceKind": TEXT_ASSESSMENT,
            "units": 1,
            "maxTextBytes": MAX_TEXT_BYTES,
            "maxPromptBytes": MAX_PROMPT_BYTES,
            "dimensions": list(DIMENSIONS[task]),
        }

    def routing_fingerprint(self, task: TaskKind) -> str:
        disclosure = {"model": self.model, **self.option(task)}
        return sha256(json.dumps(disclosure, sort_keys=True, ensure_ascii=True,
                                 separators=(",", ":")).encode("ascii")).hexdigest()


def configured_policy(settings: Settings) -> AssessmentPolicy | None:
    if not settings.assessment_enabled:
        return None
    provider = os.environ.get("MOLA_ASSESSMENT_PROVIDER", "")
    if provider == "fixture" and settings.environment != "production":
        routing = ("mola-fixture", "雅思魔啦本地验证", "mola-fixture-v1", "本地验证服务，不经第三方。")
    elif provider == "openai":
        model = os.environ.get("MOLA_OPENAI_MODEL", "").strip()
        retention = os.environ.get("MOLA_OPENAI_RETENTION", "").strip()
        if (not re.fullmatch(r"[A-Za-z0-9._:-]{1,120}", model)
                or not retention or len(retention) > 500 or not os.environ.get("MOLA_OPENAI_API_KEY")):
            return None
        routing = ("openai", "OpenAI API", model, retention)
    else:
        return None
    try:
        version = _positive_setting("MOLA_ASSESSMENT_POLICY_VERSION", 1)
        daily_limit = _positive_setting("MOLA_ASSESSMENT_DAILY_REQUEST_LIMIT", 100)
    except ValueError:
        return None
    return AssessmentPolicy(*routing, version=version, daily_limit=daily_limit)


def _positive_setting(name: str, default: int) -> int:
    value = int(os.getenv(name, str(default)))
    if not 1 <= value <= 1_000_000:
        raise ValueError(f"Invalid {name}")
    return value
