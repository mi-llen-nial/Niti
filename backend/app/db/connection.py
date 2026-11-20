"""Accept provider PostgreSQL URLs while retaining verified TLS for asyncpg."""

import ssl
from sqlalchemy.engine import make_url
from sqlalchemy.exc import ArgumentError


def connection_options(raw_url: str):
    try:
        url = make_url(raw_url)
    except ArgumentError:
        raise ValueError("Invalid PostgreSQL connection configuration") from None
    if url.drivername not in {"postgres", "postgresql", "postgresql+asyncpg"}:
        raise ValueError("A PostgreSQL connection URL is required")
    query = dict(url.query)
    ssl_mode = query.pop("sslmode", query.pop("ssl", None))
    # asyncpg has no libpq channel_binding argument. Verified TLS checks the CA and
    # hostname instead; never downgrade to certificate-less encryption.
    channel_binding = query.pop("channel_binding", None)
    options = {}
    if ssl_mode in {"require", "verify-ca", "verify-full"}:
        options["ssl"] = ssl.create_default_context()
    elif ssl_mode not in {None, "disable"}:
        raise ValueError("Use verified TLS or an explicitly local connection")
    if channel_binding and "ssl" not in options:
        raise ValueError("Channel binding URL requires a verified TLS connection")
    if ssl_mode == "disable":
        options["ssl"] = False
    return url.set(drivername="postgresql+asyncpg", query=query), options
