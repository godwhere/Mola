"""Observe signing, using COS when configured or substituting a loopback object origin."""

import json
import os
import threading
from pathlib import Path

from fastapi import HTTPException
from fastapi.responses import FileResponse

from mola_server.api import create_app as create_managed_app
from mola_server.errors import APIError


def create_app():
    root = Path(os.environ["MOLA_VOCAB_FIXTURE_ROOT"]).resolve()
    origin = os.environ["MOLA_VOCAB_FIXTURE_ORIGIN"]
    index = json.loads((root / "VocabularyRemotePilot.json").read_text())
    app = create_managed_app()
    cos_origin = app.state.vocabulary_cos
    lock = threading.Lock()
    state = {"offline": False, "sign": 0, "clip": 0, "pack": 0}

    class FixtureCOS:
        version = index["version"]
        objects = {f"clips/{name}" for name in index["clips"]} | {f"packs/{name}.zip" for name in index["packs"]}
        account_id = cos_origin.account_id if cos_origin else None

        def link(self, name):
            with lock:
                state["sign"] += 1
                if state["offline"]:
                    raise APIError(503, "VOCABULARY_COS_UNAVAILABLE", retryable=True)
            if cos_origin:
                return cos_origin.link(name)
            return f"{origin}/vocab/{self.version}/{name}?fixture=vocabulary"

    cos = FixtureCOS()
    app.state.vocabulary_cos = cos

    @app.get("/vocab/{version}/{name:path}")
    def download(version: str, name: str, fixture: str):
        if version != cos.version or name not in cos.objects or fixture != "vocabulary":
            raise HTTPException(404)
        with lock:
            state["clip" if name.startswith("clips/") else "pack"] += 1
            if state["offline"]:
                raise HTTPException(503)
        return FileResponse(root / "vocab" / version / name)

    @app.post("/fixture/vocabulary-network")
    def network(offline: bool):
        with lock:
            state["offline"] = offline
            return dict(state)

    return app
