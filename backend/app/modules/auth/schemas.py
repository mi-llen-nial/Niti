import re
from datetime import datetime
from typing import Literal
from uuid import UUID
from pydantic import BaseModel, ConfigDict, EmailStr, Field, SecretStr, field_validator


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class EmailRequest(Input):
    email: EmailStr

    @field_validator("email")
    @classmethod
    def normalize_email(cls, value: str) -> str:
        return value.strip().casefold()


class VerifyRequest(Input):
    challenge_id: UUID
    code: str = Field(pattern=r"^\d{6}$", min_length=6, max_length=6)
    device_label: str = Field(default="iPhone", max_length=80)


class RefreshRequest(Input):
    refresh_token: str = Field(min_length=32, max_length=200)
    refresh_request_id: UUID


class ReauthRequest(Input):
    operation: Literal["delete_account", "change_password"] = "delete_account"


class PasswordLoginRequest(EmailRequest):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=False)
    password: SecretStr = Field(min_length=1, max_length=128)
    device_label: str = Field(default="iPhone", min_length=1, max_length=80)


class PasswordReauthRequest(ReauthRequest):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=False)
    password: SecretStr = Field(min_length=1, max_length=128)


class PasswordSetRequest(Input):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=False)
    password: SecretStr = Field(min_length=15, max_length=128)
    reauth_proof: str = Field(min_length=32, max_length=200)


class ReauthVerify(Input):
    challenge_id: UUID
    code: str = Field(pattern=r"^\d{6}$", min_length=6, max_length=6)


RESERVED_NAMES = {
    "admin",
    "administrator",
    "moderator",
    "support",
    "findudu",
    "deleted",
    "anonymous",
    "system",
}


def valid_username(value: str) -> str:
    value = value.strip().casefold()
    if not re.fullmatch(r"[a-z0-9_.]{3,24}", value) or value in RESERVED_NAMES:
        raise ValueError("Ник: 3–24 латинских символа, цифры, точка или подчеркивание")
    return value


class OnboardingRequest(Input):
    username: str
    city_id: UUID
    district_id: UUID
    adult_confirmed: bool
    terms_accepted: bool
    terms_version: str = Field(max_length=32)
    _username = field_validator("username")(valid_username)


class ProfilePatch(Input):
    username: str | None = None
    city_id: UUID | None = None
    district_id: UUID | None = None

    @field_validator("username")
    @classmethod
    def validate_name(cls, value):
        return valid_username(value) if value is not None else None


class SettingsPatch(Input):
    theme: Literal["system", "light", "dark"] | None = None
    notification_preferences: dict[str, bool] | None = None

    @field_validator("notification_preferences")
    @classmethod
    def allowed_categories(cls, value):
        allowed = {
            "hints",
            "comments",
            "claims",
            "chats",
            "rewards",
            "moderation",
            "district_cases",
            "thanks",
            "follows",
            "announcements",
        }
        if value is not None and not set(value).issubset(allowed):
            raise ValueError("Неизвестная категория уведомлений")
        return value


class DeviceRequest(Input):
    token: str = Field(pattern=r"^[A-Fa-f0-9]{32,512}$")
    environment: Literal["sandbox", "production"]


class UserDTO(BaseModel):
    id: UUID
    avatar_version: UUID | None = None
    username: str | None
    email: str | None
    city_id: UUID | None
    district_id: UUID | None
    onboarding_completed: bool
    role: str
    status: str
    settings: dict
    terms_version: str | None
    district_changed_at: datetime | None
    has_password: bool


class ChallengeDTO(BaseModel):
    challenge_id: UUID
    expires_at: datetime
    resend_available_at: datetime
    delivery_state: str


class AuthDTO(BaseModel):
    access_token: str
    refresh_token: str
    expires_in: int
    scope: str
    user: UserDTO


class SessionDTO(BaseModel):
    scope: str
    user: UserDTO
    terms_version: str


class ReauthDTO(BaseModel):
    reauth_proof: str
    expires_at: datetime
    operation: str


class GeographyDTO(BaseModel):
    id: UUID
    name: str
    latitude: float
    longitude: float
    city_id: UUID | None = None
    timezone: str | None = None


class GeographyListDTO(BaseModel):
    items: list[GeographyDTO]
    next_cursor: str | None = None
    has_more: bool = False
