from contextlib import contextmanager
from collections.abc import Iterator

import psycopg
from psycopg.rows import dict_row
from fastapi import Request

from .config import Settings


@contextmanager
def connect(settings: Settings) -> Iterator[psycopg.Connection]:
    """Use explicit transaction boundaries for business writes and row locks."""
    with psycopg.connect(
        settings.database_url, connect_timeout=5, autocommit=True, row_factory=dict_row
    ) as db:
        yield db


def get_db(request: Request) -> Iterator[psycopg.Connection]:
    with connect(request.app.state.settings) as db:
        yield db
