from hashlib import sha256
from uuid import uuid4

import pytest

from test_m1_backend import auth, backend, command, login, pcm_audio, push


@pytest.mark.parametrize("entity,kind,operation", [
    ("lessonRun", "vocabularySessions", "upsert"),
    ("reviewCard", "vocabularyMemories", "upsert"),
    ("studyRevision", "vocabularyReviewLog", "append"),
    ("studyAnnotation", "vocabularySettings", "upsert"),
    ("lessonRun", "grammarRuns", "upsert"),
    ("reviewCard", "grammarReviews", "upsert"),
    ("lessonRun", "articlesProgress", "upsert"),
    ("lessonRun", "articlesRereads", "upsert"),
    ("studyAnnotation", "articlesSelfReviews", "upsert"),
])
def test_new_learning_records_sync_without_using_legacy_review_scheduler(backend, entity, kind, operation):
    client, settings, _ = backend
    session = login(client)
    entity_id = str(uuid4())
    payload = {"recordKind": kind, "value": {"id": entity_id, "profileID": session["accountID"],
                                            "entryID": "revise", "dueAt": 800_000_000}}
    change = command(entity, entityID=entity_id, command=operation, payload=payload)
    first = push(client, session, change)[0]
    assert first["status"] == "applied"
    assert push(client, session, change)[0]["status"] == "duplicate"
    # A vocabulary review event must never be reinterpreted as the old card scheduler's event.
    from mola_server.database import connect
    with connect(settings) as db:
        assert db.execute("SELECT count(*) AS n FROM review_schedule_projections").fetchone()["n"] == 0


def test_article_recording_media_keeps_ownership_and_deletion_rules(backend):
    client, _, _ = backend
    owner, outsider = login(client), login(client, "another-student")
    recording_id, media_id = str(uuid4()), str(uuid4())
    audio = pcm_audio()
    fingerprint = sha256(audio).hexdigest()
    attempt = command("attempt", entityID=recording_id, payload={
        "recordKind": "articlesRecordings",
        "value": {"id": recording_id, "profileID": owner["accountID"], "sha256": fingerprint},
    })
    result = push(client, owner, attempt)[0]
    assert result["status"] == "applied"
    request = {"mediaID": media_id, "attemptID": recording_id, "contentType": "audio/wav",
               "byteCount": len(audio), "sha256": fingerprint}
    assert client.post("/v1/media/uploads", headers=auth(outsider), json=request).status_code == 409
    pending = client.post("/v1/media/uploads", headers=auth(owner), json=request)
    assert pending.status_code == 200, pending.text
    assert client.put(pending.json()["uploadPath"], content=audio,
                      headers={"Content-Type": "audio/wav"}).status_code == 204
    assert client.post(f"/v1/media/{media_id}/complete", headers=auth(owner)).json()["status"] == "ready"
    ticket = client.get(f"/v1/media/{media_id}/download", headers=auth(owner)).json()
    assert client.get(ticket["downloadPath"]).content == audio
    assert client.get(f"/v1/media/{media_id}/download", headers=auth(outsider)).status_code == 404
    deletion = command("attempt", entityID=recording_id, command="delete",
                       baseRevision=result["serverRevision"], payload={})
    assert push(client, owner, deletion)[0]["status"] == "applied"
    assert client.get(ticket["downloadPath"]).status_code == 410
