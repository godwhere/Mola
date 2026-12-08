from dataclasses import dataclass
import os
from pathlib import Path


def env_flag(name: str, default: bool = False) -> bool:
    value = os.getenv(name)
    if value is None:
        return default
    if value.lower() not in {"0", "1", "false", "true"}:
        raise ValueError(f"{name} must be true or false")
    return value.lower() in {"1", "true"}


@dataclass(frozen=True, slots=True)
class Settings:
    database_url: str
    media_root: Path
    environment: str = "local"
    identity_enabled: bool = False
    sync_enabled: bool = False
    media_enabled: bool = False
    assessment_enabled: bool = False
    commerce_enabled: bool = False
    packs_enabled: bool = False

    @classmethod
    def from_env(cls) -> "Settings":
        environment = os.getenv("MOLA_ENV", "local")
        if environment not in {"local", "staging", "production"}:
            raise ValueError("MOLA_ENV must be local, staging or production")
        url = os.environ.get("MOLA_DATABASE_URL", "")
        if not url:
            raise ValueError("MOLA_DATABASE_URL is required")
        return cls(
            database_url=url,
            environment=environment,
            media_root=Path(os.environ.get("MOLA_MEDIA_ROOT", "./var/media")).resolve(),
            identity_enabled=env_flag("MOLA_IDENTITY_ENABLED"),
            sync_enabled=env_flag("MOLA_SYNC_ENABLED"),
            media_enabled=env_flag("MOLA_MEDIA_ENABLED"),
            assessment_enabled=env_flag("MOLA_ASSESSMENT_ENABLED"),
            commerce_enabled=env_flag("MOLA_COMMERCE_ENABLED"),
            packs_enabled=env_flag("MOLA_AI_PACKS_ENABLED"),
        )
