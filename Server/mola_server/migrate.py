import hashlib
from pathlib import Path
from .config import Settings
from .database import connect

MIGRATION_PATH = Path(__file__).resolve().parents[1] / "migrations"
MIGRATION_LOCK = 869203536140144917


def migrate(settings: Settings) -> list[str]:
    applied = []
    with connect(settings) as db:
        db.execute("SELECT pg_advisory_lock(%s)", (MIGRATION_LOCK,))
        db.execute("""
            CREATE TABLE IF NOT EXISTS schema_migrations (
                name text PRIMARY KEY,
                digest text NOT NULL,
                applied_at timestamptz NOT NULL DEFAULT now()
            )
        """)
        for path in sorted(MIGRATION_PATH.glob("*.sql")):
            content = path.read_bytes()
            digest = hashlib.sha256(content).hexdigest()
            with db.transaction():
                previous = db.execute(
                    "SELECT digest FROM schema_migrations WHERE name = %s", (path.name,)
                ).fetchone()
                if previous is not None:
                    if previous["digest"] != digest:
                        raise ValueError(f"Applied migration has changed: {path.name}")
                    continue
                db.execute(content.decode("utf-8"), prepare=False)
                db.execute(
                    "INSERT INTO schema_migrations (name, digest) VALUES (%s, %s)",
                    (path.name, digest),
                )
                applied.append(path.name)
    return applied


if __name__ == "__main__":
    for name in migrate(Settings.from_env()):
        print(name)
