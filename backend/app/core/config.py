from functools import lru_cache
from email.utils import parseaddr
from typing import Literal
from urllib.parse import urlsplit
from cryptography.fernet import Fernet
from email_validator import validate_email
from pydantic import Field, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=("../.env", ".env"), extra="ignore", case_sensitive=False)
    app_env: Literal["development", "test", "staging", "production"] = "development"
    database_url: str = "postgresql+asyncpg://findudu:findudu@localhost:5432/findudu"
    realtime_database_url: str = ""
    database_pool_size: int = Field(default=5, ge=1, le=20)
    database_max_overflow: int = Field(default=5, ge=0, le=20)
    test_database_url: str = "postgresql+asyncpg://findudu:findudu@localhost:5432/findudu_test"
    jwt_signing_key: str
    # Issuer/audience are token contracts; changing them would invalidate sessions.
    jwt_issuer: str = "findudu"
    jwt_audience: str = "findudu-ios"
    otp_pepper: str
    answer_pepper: str
    outbox_encryption_key: str
    private_data_encryption_key: str
    email_provider: Literal["smtp", "resend", "brevo"] = "smtp"
    resend_api_key: str = ""
    brevo_api_key: str = ""
    email_from: str = "Niti <noreply@findudu.local>"
    smtp_host: str = "localhost"
    smtp_port: int = 1025
    public_web_url: str = "http://localhost:8000"
    api_public_url: str = "http://localhost:8000"
    support_email: str = "support@example.invalid"
    publisher_user_id: str = ""
    legal_operator_name: str = ""
    legal_operator_address: str = ""
    default_city: str = "Алматы"
    business_timezone: str = "Asia/Almaty"
    terms_version: str = "2026-11-18"
    apns_enabled: bool = False
    apns_key_id: str = ""
    apns_team_id: str = ""
    apns_private_key_path: str = ""
    apns_topic: str = ""
    apns_environment: Literal["sandbox", "production", "both"] = "sandbox"
    apple_team_id: str = ""
    ios_bundle_id: str = ""
    ios_application_identifier: str = ""
    app_store_url: str = ""
    dev_seed_enabled: bool = False
    otp_ttl_seconds: int = 600
    otp_resend_seconds: int = 60
    otp_max_attempts: int = 5
    otp_email_hour_limit: int = 5
    otp_email_day_limit: int = 20
    otp_ip_hour_limit: int = 30
    token_retry_seconds: int = Field(default=300, ge=180, le=900)
    access_ttl_seconds: int = 900
    session_ttl_days: int = 30
    worker_poll_seconds: float = 1.0
    worker_lease_seconds: int = 60
    worker_max_attempts: int = 8
    deletion_journal_path: str = "../.local/deletion-journal.jsonl"
    deletion_journal_database_url: str = ""
    hosting_mode: Literal["standard", "free_preview"] = "standard"

    @property
    def apns_environments(self) -> tuple[str, ...]:
        if self.apns_environment == "both":
            return ("sandbox", "production")
        return (self.apns_environment,)

    @model_validator(mode="after")
    def secure_configuration(self):
        for name in ("jwt_signing_key", "otp_pepper", "answer_pepper"):
            if len(getattr(self, name)) < 32:
                raise ValueError(f"{name} must have at least 32 random characters")
        Fernet(self.outbox_encryption_key.encode())
        Fernet(self.private_data_encryption_key.encode())
        if self.app_env in {"staging", "production"}:
            provider_keys = {"resend": self.resend_api_key, "brevo": self.brevo_api_key}
            if not provider_keys.get(self.email_provider):
                raise ValueError("External environments require transactional email credentials")
            for url in (self.public_web_url, self.api_public_url):
                parsed = urlsplit(url)
                if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password:
                    raise ValueError("External URLs must use HTTPS without embedded credentials")
            for configured in (self.email_from, self.support_email):
                address = parseaddr(configured)[1]
                try:
                    validated = validate_email(address, check_deliverability=False)
                except ValueError:
                    raise ValueError("Valid sender and support addresses are required") from None
                if validated.domain.lower() in {"example.com", "example.net", "example.org"}:
                    raise ValueError("Real sender and support addresses are required")
            if not self.support_email or self.dev_seed_enabled:
                raise ValueError("Support is required; development seeding must be disabled")
            if not self.legal_operator_name.strip():
                raise ValueError("Operator name is required")
        if self.apns_enabled and not all(
            (self.apns_key_id, self.apns_team_id, self.apns_private_key_path, self.apns_topic)
        ):
            raise ValueError("APNs enabled without credentials")
        if self.hosting_mode == "free_preview":
            if self.app_env != "staging":
                raise ValueError("Free preview hosting is restricted to staging")
            if not self.deletion_journal_database_url:
                raise ValueError("Free preview requires a separate durable deletion journal database")
            from sqlalchemy.engine import make_url

            primary = make_url(self.database_url)
            journal = make_url(self.deletion_journal_database_url)
            if primary.host == journal.host:
                raise ValueError("Deletion journal must use a separate provider project")
            for url in (primary, journal):
                if "-pooler." in (url.host or ""):
                    raise ValueError("Use direct connections for migrations and the deletion journal")
                if url.query.get("sslmode") not in {"require", "verify-ca", "verify-full"}:
                    raise ValueError("Free preview databases require verified TLS")
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()


settings = get_settings()
