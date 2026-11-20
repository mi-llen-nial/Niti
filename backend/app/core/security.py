import hashlib
import asyncio
import hmac
import json
import secrets
import unicodedata
from datetime import timedelta
from concurrent.futures import ThreadPoolExecutor
from uuid import UUID
import jwt
from cryptography.fernet import Fernet
from app.core.config import settings
from app.db.base import utcnow

# OWASP's equivalent scrypt profile: 32 MiB, N=2^15, r=8, p=3.
# Two KDF threads cap memory and keep password work off the request event loop.
PASSWORD_N, PASSWORD_R, PASSWORD_P = 32768, 8, 3
_password_workers = ThreadPoolExecutor(max_workers=2, thread_name_prefix="password-kdf")


def _password_key(password: str, salt: bytes) -> bytes:
    return hashlib.scrypt(
        password.encode("utf-8"),
        salt=salt,
        n=PASSWORD_N,
        r=PASSWORD_R,
        p=PASSWORD_P,
        dklen=64,
        maxmem=64 * 1024 * 1024,
    )


def hash_password(password: str) -> str:
    if not 15 <= len(password) <= 128:
        raise ValueError("Password must contain 15 to 128 characters")
    salt = secrets.token_bytes(16)
    derived = _password_key(password, salt)
    return f"scrypt$32768$8$3${salt.hex()}${derived.hex()}"


def verify_password(password: str, encoded: str | None) -> bool:
    # The absent/invalid hash path performs the same KDF to avoid account enumeration.
    valid = False
    salt, expected = bytes(16), bytes(64)
    if encoded:
        try:
            algorithm, n, r, p, salt_hex, digest_hex = encoded.split("$")
            supplied_salt, supplied_digest = bytes.fromhex(salt_hex), bytes.fromhex(digest_hex)
            if (
                (algorithm, n, r, p) == ("scrypt", "32768", "8", "3")
                and len(supplied_salt) == 16
                and len(supplied_digest) == 64
            ):
                salt, expected, valid = supplied_salt, supplied_digest, True
        except (ValueError, TypeError):
            pass
    actual = _password_key(password, salt)
    return hmac.compare_digest(actual, expected) and valid


async def password_hash_async(password: str) -> str:
    return await asyncio.get_running_loop().run_in_executor(_password_workers, hash_password, password)


async def password_verify_async(password: str, encoded: str | None) -> bool:
    return await asyncio.get_running_loop().run_in_executor(
        _password_workers, verify_password, password, encoded
    )


def token_hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def opaque_token() -> str:
    return secrets.token_urlsafe(32)


def encrypt(value: str) -> str:
    return "v1:" + Fernet(settings.private_data_encryption_key.encode()).encrypt(value.encode()).decode()


def decrypt(value: str) -> str:
    if not value.startswith("v1:"):
        raise ValueError("Unsupported encryption key version")
    return Fernet(settings.private_data_encryption_key.encode()).decrypt(value[3:].encode()).decode()


def encrypt_payload(value: dict) -> str:
    payload = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    return "v1:" + Fernet(settings.outbox_encryption_key.encode()).encrypt(payload).decode()


def decrypt_payload(value: str) -> dict:
    if not value.startswith("v1:"):
        raise ValueError("Unsupported encryption key version")
    return json.loads(Fernet(settings.outbox_encryption_key.encode()).decrypt(value[3:].encode()))


def normalize_answer(value: str) -> str:
    value = unicodedata.normalize("NFKC", value).strip().replace("\u0451", "е").replace("\u0401", "Е")
    return " ".join(value.casefold().split())


def answer_hash(case_id: UUID, version: int, answer: str) -> str:
    message = f"{case_id}:{version}:{normalize_answer(answer)}"
    return hmac.new(settings.answer_pepper.encode(), message.encode(), hashlib.sha256).hexdigest()


def otp_hash(purpose: str, challenge_id: UUID, email: str, code: str) -> str:
    message = f"{purpose}:{challenge_id}:{email}:{code}"
    return hmac.new(settings.otp_pepper.encode(), message.encode(), hashlib.sha256).hexdigest()


def safe_request_hash(payload: dict) -> str:
    encoded = json.dumps(payload, sort_keys=True, separators=(",", ":"), default=str).encode()
    return hmac.new(settings.jwt_signing_key.encode(), encoded, hashlib.sha256).hexdigest()


def access_token(user_id: UUID, session_id: UUID) -> str:
    now = utcnow()
    return jwt.encode(
        {
            "sub": str(user_id),
            "sid": str(session_id),
            "iat": now,
            "exp": now + timedelta(seconds=settings.access_ttl_seconds),
            "iss": settings.jwt_issuer,
            "aud": settings.jwt_audience,
        },
        settings.jwt_signing_key,
        algorithm="HS256",
    )


def decode_access(value: str) -> dict:
    return jwt.decode(
        value,
        settings.jwt_signing_key,
        algorithms=["HS256"],
        issuer=settings.jwt_issuer,
        audience=settings.jwt_audience,
        options={"require": ["sub", "sid", "iat", "exp", "iss", "aud"]},
    )
