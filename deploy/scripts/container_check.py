"""Dependency checks run inside the API container by healthcheck.sh (piped to `python -`).

Read-only. Prints the exception type only, because messages can contain connection details.
"""

import asyncio
import sys

import redis.asyncio as redis
from alembic.config import Config
from alembic.script import ScriptDirectory
from app.core.config import settings
from sqlalchemy import text
from sqlalchemy.ext.asyncio import create_async_engine


async def check_postgres() -> bool:
    engine = create_async_engine(settings.DATABASE_URL)
    try:
        async with engine.connect() as conn:
            exists = (await conn.execute(text("SELECT to_regclass('alembic_version')"))).scalar()
            rows = await conn.execute(text("SELECT version_num FROM alembic_version")) if exists else []
            current = {row[0] for row in rows}
    except Exception as exc:
        print(f"FAIL PostgreSQL: {type(exc).__name__}")
        return False
    finally:
        await engine.dispose()
    print("ok   PostgreSQL: connected")

    scripts = ScriptDirectory.from_config(Config("alembic.ini"))
    known = {revision.revision for revision in scripts.walk_revisions()}
    if current == set(scripts.get_heads()):
        print(f"ok   schema: at the latest revision ({', '.join(sorted(current))})")
        return True
    if current and not current <= known:
        # Expected after rolling the application back to an image older than the schema.
        print("WARN schema: newer than this image")
        return True
    print("FAIL schema: migrations are pending (deploy/scripts/migrate.sh)")
    return False


async def check_redis() -> bool:
    client = redis.from_url(settings.REDIS_URL, socket_connect_timeout=5)
    try:
        await client.ping()
    except Exception as exc:
        print(f"FAIL Redis: {type(exc).__name__}")
        return False
    finally:
        await client.aclose()
    print("ok   Redis: connected")
    return True


async def main() -> int:
    results = [await check_postgres(), await check_redis()]
    return 0 if all(results) else 1


sys.exit(asyncio.run(main()))
