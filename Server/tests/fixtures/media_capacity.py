"""Loopback simulator fixture with a small shared budget for an account's originals."""

from mola_server import media
from mola_server.api import create_app
from mola_server.config import Settings


settings = Settings.from_env()
if settings.environment != "local" or not settings.media_enabled or not settings.sync_enabled:
    raise RuntimeError("Use a local test database with media and learning sync enabled")

media.ACCOUNT_BYTES = 1_024
app = create_app(settings)
