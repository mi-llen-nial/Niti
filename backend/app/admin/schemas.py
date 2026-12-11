from datetime import datetime
from typing import Generic, Literal, TypeVar
from uuid import UUID
from pydantic import BaseModel, ConfigDict, Field


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class ReportInput(Input):
    target_type: Literal["case", "comment", "hint", "claim", "message", "thanks", "user"]
    target_id: UUID
    reason: Literal["personal_data", "harassment", "minor", "false_hint", "spam", "abuse", "other"]
    details: str = Field(default="", max_length=1000)


class AppealInput(Input):
    body: str = Field(min_length=5, max_length=1500)


class DeletionInput(Input):
    reauth_proof: str = Field(min_length=20, max_length=200)


class VoteInput(Input):
    vote: Literal["violation", "no_violation", "insufficient_context"]


T = TypeVar("T")


class Page(BaseModel, Generic[T]):
    items: list[T]
    next_cursor: str | None = None
    has_more: bool = False


class ReportOut(BaseModel):
    id: UUID
    target_type: str
    target_id: UUID
    reason: str
    status: str
    created_at: datetime


class OwnReportOut(ReportOut):
    details: str | None


class ActionOut(BaseModel):
    id: UUID
    action: str
    reason: str
    created_at: datetime


class AppealCreated(BaseModel):
    id: UUID
    status: str
    created_at: datetime


class AppealOut(AppealCreated):
    body: str | None = None
    moderation_action_id: UUID
    decision: str | None


class DeletionReceipt(BaseModel):
    receipt: str
    status: str


class DeletionState(BaseModel):
    status: str
    progress: int
    completed_at: datetime | None


class ReviewTaskOut(BaseModel):
    id: UUID
    excerpt: str


class Ok(BaseModel):
    ok: bool
