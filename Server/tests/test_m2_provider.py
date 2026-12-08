import asyncio
import json
from uuid import UUID, uuid4

import httpx

from mola_server import worker
from mola_server.assessment.models import input_hash
from mola_server.assessment.provider import Dispatch, openai_assess, validate_feedback
from mola_server.config import Settings


def dispatch_fixture():
    return Dispatch(
        job_id=uuid4(), account_id=uuid4(), lease_epoch=1, environment="sandbox", task_kind="speaking",
        recipient_id="openai", model="local-mock-model", input_hash="0" * 64,
        upstream_key="mola-assessment-local-stub", prompt_version=1, rubric_version=1,
        prompt="Describe a habit.", text="I returned the book. My friend helped me.",
    )


def report_fixture():
    return {
        "schemaVersion": 1,
        "notes": [
            {"dimension": "organization", "evidence": "I returned the book", "observation": "交代了动作",
             "nextAction": "补充归还图书时的对话"},
            {"dimension": "vocabulary", "evidence": "My friend helped me", "observation": "交代了人物",
             "nextAction": "说明朋友具体做了什么"},
        ],
    }


def test_exact_utf8_hash_matches_known_cross_platform_vector():
    result = input_hash(task_kind="writing", attempt_id=UUID("12345678-abcd-4444-9999-111111111111"),
                        content_id="reading.sample", content_version=3, revision_id=None,
                        prompt="写作🌱", text="  A\r\ne\u0301  ")
    assert result == "b54d363dc641c0203c5920dafc208a1f00ea3e4c2b0f5d7a8c8b96d12df926d7"


def test_adapter_sends_permitted_text_only_and_parses_usage():
    work = dispatch_fixture()
    calls = []

    def response(request):
        calls.append(request)
        assert request.method == "POST"
        assert str(request.url) == "https://api.openai.com/v1/chat/completions"
        assert request.headers["Authorization"] == "Bearer unused-local-fixture-key"
        assert request.headers["X-Client-Request-Id"] == work.upstream_key
        body = json.loads(request.content)
        assert body["store"] is False and body["stream"] is False
        assert set(json.loads(body["messages"][1]["content"])) == {"text", "prompt"}
        return httpx.Response(200, headers={"x-request-id": "req_test"}, json={
            "choices": [{"finish_reason": "stop", "message": {"content": json.dumps(report_fixture())}}],
            "usage": {"prompt_tokens": 40, "completion_tokens": 70, "prompt_tokens_details": {"cached_tokens": 16}},
        })

    result = asyncio.run(openai_assess(work, "unused-local-fixture-key", transport=httpx.MockTransport(response)))
    assert len(calls) == 1 and result.state == "succeeded"
    assert (result.provider_request_id, result.input_tokens, result.output_tokens) == ("req_test", 40, 70)
    assert result.cached_input_tokens == 16
    assert validate_feedback(result.payload, work.task_kind, work.text)


def test_adapter_does_not_follow_redirects_or_retry_uncertain_requests():
    work = dispatch_fixture()
    for code, expected in ((302, "failed"), (429, "failed"), (500, "outcomeUnknown")):
        attempts = []

        def response(request):
            attempts.append(str(request.url))
            return httpx.Response(code, headers={"Location": "https://example.invalid"})

        result = asyncio.run(openai_assess(work, "unused-fixture", transport=httpx.MockTransport(response)))
        assert result.state == expected
        assert attempts == ["https://api.openai.com/v1/chat/completions"]

    def lost(request):
        raise httpx.ReadTimeout("local fixture", request=request)

    assert asyncio.run(openai_assess(work, "unused-fixture", transport=httpx.MockTransport(lost))).state == "outcomeUnknown"


def test_evidence_dimensional_and_official_score_checks_reject_invalid_report():
    work = dispatch_fixture()
    for field, replacement in (
        ("dimension", "pronunciation"), ("evidence", "unknown quotation"),
        ("observation", "IELTS band 9"),
    ):
        report = report_fixture()
        report["notes"][0][field] = replacement
        assert validate_feedback(report, work.task_kind, work.text) is None


def test_unified_worker_runs_other_subsystems_after_an_exception_with_assessment_disabled(monkeypatch, tmp_path):
    settings = Settings(database_url="unused", media_root=tmp_path, assessment_enabled=False)
    calls = []

    def recording_task(name, *, fail=False):
        def run(actual_settings):
            assert actual_settings is settings
            calls.append(name)
            if fail:
                raise RuntimeError("fixture error")
            return name == "commerce"
        return run

    monkeypatch.setattr(worker, "_run_account_deletion", recording_task("delete", fail=True))
    monkeypatch.setattr(worker, "_run_media_cleanup", recording_task("media"))
    monkeypatch.setattr(worker, "_run_commerce", recording_task("commerce"))
    monkeypatch.setattr(worker, "_run_assessment", recording_task("assessment", fail=True))
    monkeypatch.setattr(worker, "_compact_identity", recording_task("identity retention"))
    monkeypatch.setattr(worker, "_compact_sync", recording_task("sync retention"))
    assert worker.run_worker_iteration(settings, maintenance=True)
    assert calls == ["delete", "media", "commerce", "assessment", "identity retention", "sync retention"]
