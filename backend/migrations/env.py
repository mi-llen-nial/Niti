import asyncio
from alembic import context
from sqlalchemy import pool
from sqlalchemy.ext.asyncio import create_async_engine
from geoalchemy2 import Geography
from app.core.config import settings
from app.db.base import Base
from app.db.connection import connection_options
from app.modules.auth import models as auth_models  # noqa: F401
from app.modules.product import models as product_models  # noqa: F401
from app.admin import models as admin_models  # noqa: F401

config = context.config
config.set_main_option("sqlalchemy.url", settings.database_url.replace("%", "%%"))
target_metadata = Base.metadata


def offline():
    context.configure(
        url=settings.database_url,
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
    )
    with context.begin_transaction():
        context.run_migrations()


def include_object(obj, name, type_, reflected, compare_to):
    # Do not propose deletion of extension-owned or unrelated tables.
    return not (type_ == "table" and reflected and name not in target_metadata.tables)


def render_item(kind, obj, autogen_context):
    if kind == "type" and isinstance(obj, Geography):
        autogen_context.imports.add("from geoalchemy2 import Geography")
        return "Geography(geometry_type='POINT', srid=4326, spatial_index=False)"
    return False


def do_migrations(connection):
    context.configure(
        connection=connection,
        target_metadata=target_metadata,
        include_object=include_object,
        render_item=render_item,
        compare_type=True,
    )
    with context.begin_transaction():
        context.run_migrations()


async def online():
    url, connect_args = connection_options(settings.database_url)
    engine = create_async_engine(url, connect_args=connect_args, poolclass=pool.NullPool)
    async with engine.connect() as connection:
        await connection.run_sync(do_migrations)
    await engine.dispose()


if context.is_offline_mode():
    offline()
else:
    asyncio.run(online())
