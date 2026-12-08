"""Sign read-only links to the vocabulary assets published with an app build."""

import os
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Request
from pydantic import BaseModel, Field, StringConstraints

from .errors import APIError
from .identity import Session, require_session
from .vocabulary_cos_signing import make_signer, release_objects, sign_links

router = APIRouter(prefix="/v1/vocabulary")
ObjectName = Annotated[str, StringConstraints(min_length=1, max_length=200)]


class LinkRequest(BaseModel):
    version: Annotated[str, StringConstraints(min_length=1, max_length=121)]
    objects: list[ObjectName] = Field(min_length=1, max_length=64)


def from_environment():
    index_path = os.environ.get("MOLA_VOCAB_COS_INDEX")
    if not index_path:
        return None
    account = os.environ.get("MOLA_VOCAB_COS_ACCOUNT_ID")
    return make_signer(
        os.environ.get("MOLA_VOCAB_COS_BUCKET", ""), os.environ.get("MOLA_VOCAB_COS_REGION", ""),
        release_objects(index_path), os.environ.get("MOLA_VOCAB_COS_SECRET_ID"),
        os.environ.get("MOLA_VOCAB_COS_SECRET_KEY"), os.environ.get("MOLA_VOCAB_COS_TOKEN") or None,
        UUID(account) if account else None,
    )


@router.post("/media-links")
def links(body: LinkRequest, request: Request, session: Session = Depends(require_session)):
    config = request.app.state.vocabulary_cos
    if config is None:
        raise APIError(503, "VOCABULARY_COS_UNAVAILABLE", retryable=True)
    if config.account_id is not None and config.account_id != session.account_id:
        raise APIError(403, "VOCABULARY_COS_FORBIDDEN")
    return sign_links(config, body.version, body.objects)
