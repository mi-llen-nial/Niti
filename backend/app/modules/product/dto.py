"""Public response contracts; ORM rows are never serialized directly."""

from datetime import datetime
from typing import Any, Generic, Literal, TypeVar
from uuid import UUID
from pydantic import BaseModel, ConfigDict

from .schemas import CommentReactionValue

T = TypeVar("T")


class DTO(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Page(DTO, Generic[T]):
    items: list[T]
    next_cursor: str | None = None
    has_more: bool = False


class OK(DTO):
    ok: bool


class Brief(DTO):
    id: UUID
    avatar_version: UUID | None = None
    username: str
    rank: str


class CasePhotoDTO(DTO):
    image: str


class CaseDTO(DTO):
    photo_count: int
    id: UUID
    public_number: int
    category: str
    lost_direction: str | None
    lost_kind: str | None
    city_id: UUID
    district_id: UUID
    district_name: str
    author: Brief | None
    author_display_name: str
    is_mine: bool
    is_anonymous: bool
    story: str
    signs: str
    place_label: str
    occurred_label: str
    latitude: float
    longitude: float
    question: str | None
    question_version: int
    lifecycle: str
    moderation_status: str
    is_complex: bool
    version: int
    created_at: datetime
    published_at: datetime | None
    comment_count: int
    hint_count: int
    is_followed: bool
    distance_m: float | None


class MapPage(Page[CaseDTO]):
    truncated: bool


class CommentQuoteDTO(DTO):
    id: UUID
    author_display_name: str
    body: str


class CommentDTO(DTO):
    like_count: int
    dislike_count: Literal[0]
    reply_count: int
    is_case_author: bool
    can_react: bool
    viewer_saved: bool
    viewer_reaction: CommentReactionValue | None
    photo_count: int = 0
    reply_to: CommentQuoteDTO | None
    is_reply: bool
    can_reply: bool
    id: UUID
    case_id: UUID
    author: Brief | None
    author_display_name: str
    body: str
    created_at: datetime
    helpful: bool
    is_mine: bool
    version: int
    moderation_status: str


class CasePreviewDTO(DTO):
    id: UUID
    public_number: int
    category: str
    lost_direction: str | None
    lost_kind: str | None
    story: str
    place_label: str
    author_display_name: str


class SavedCommentDTO(DTO):
    comment: CommentDTO
    listing: CasePreviewDTO


class HintDTO(DTO):
    listing_unavailable: bool = False
    listing: CasePreviewDTO | None = None
    id: UUID
    case_id: UUID
    case_number: int
    source: str
    body: str
    status: str
    review_status: str
    delivery_state: str
    version: int
    created_at: datetime
    helper: Brief | None
    is_mine: bool
    awarded_points: int


class InvitationDTO(DTO):
    url: str
    token: str
    expires_at: datetime


class InvitationDestination(DTO):
    case_id: UUID
    public_number: int
    token: str


class ProofDTO(DTO):
    proof: str
    expires_at: datetime


class ClaimDTO(DTO):
    listing_unavailable: bool = False
    listing: CasePreviewDTO | None = None
    id: UUID
    case_id: UUID
    case_number: int
    status: str
    check_status: str
    desired_contact: bool
    version: int
    created_at: datetime
    expires_at: datetime
    invalidation_reason: str | None
    context: str
    owner_consent: str
    claimant_consent: str
    claimant: Brief | None
    is_mine: bool
    chat_id: UUID | None


class ResolutionDTO(DTO):
    id: UUID
    case_id: UUID
    status: str
    version: int
    outcome: str
    verification_kind: str
    claim_id: UUID | None
    decisive_hint_id: UUID | None
    owner_confirmed: bool
    participant_confirmed: bool
    confirmed_at: datetime | None


class MessageDTO(DTO):
    id: UUID
    chat_id: UUID
    sender_id: UUID | None
    client_message_id: UUID
    seq: int
    edit_seq: int
    edited_at: datetime | None
    created_at: datetime
    body: str
    is_mine: bool


class ChatDTO(DTO):
    id: UUID
    case_id: UUID
    case_number: int
    title: str
    status: str
    counterparty: Brief | None
    last_message: MessageDTO | None
    unread_count: int
    last_read_seq: int
    counterparty_read_seq: int
    last_edit_seq: int
    version: int


class NotificationDTO(DTO):
    message_id: UUID | None = None
    listing: CasePreviewDTO | None = None
    id: UUID
    type: str
    title: str
    case_id: UUID | None
    entity_id: UUID | None
    created_at: datetime
    read_at: datetime | None


class CountDTO(DTO):
    count: int
    snapshot_at: datetime | None = None
    latest: NotificationDTO | None = None


class BlockDTO(DTO):
    id: UUID
    label: str
    user: Brief | None


class BadgeDTO(DTO):
    key: str
    title: str
    earned_at: datetime


class ProgressionDTO(DTO):
    current_rank: str
    rank_key: str
    next_rank: str | None
    points: int
    confirmed_solved_count: int
    helpful_hint_count: int
    sent_hint_count: int
    reputation: int | None
    review_count: int
    progress: float
    remaining: int
    requirements: dict[str, Any]
    badges: list[BadgeDTO]
    monthly_title: str | None = None


class LedgerDTO(DTO):
    id: UUID
    amount: int
    reason: str
    case_id: UUID | None
    case_number: int | None
    created_at: datetime


class ThanksRecipientDTO(DTO):
    id: UUID
    name: str
    is_return_claim: bool


class ThanksDTO(DTO):
    id: UUID
    case_id: UUID
    case_number: int
    body: str
    from_user: Brief | None
    from_display_name: str
    to_user: Brief | None
    publication_consent: str
    moderation_status: str
    created_at: datetime
    is_recipient: bool
    is_mine: bool
    version: int


class ProfileDTO(DTO):
    id: UUID
    avatar_version: UUID | None = None
    username: str
    district_id: UUID
    rank: str
    points: int
    confirmed_solved_count: int
    helpful_hint_count: int
    reputation: int | None
    review_count: int
    badges: list[BadgeDTO]
    thanks: list[ThanksDTO]
    monthly_title: str | None = None


class DistrictRankingDTO(DTO):
    district_id: UUID
    name: str
    score: int
    place: int


class UserRankingDTO(DTO):
    user_id: UUID
    username: str
    score: int
    confirmed_solved_count: int
    place: int
    is_me: bool
