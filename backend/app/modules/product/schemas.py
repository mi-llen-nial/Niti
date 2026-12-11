from typing import Annotated, Literal
from uuid import UUID
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from app.core.errors import AppError

Category = Literal["meeting", "old_friends", "witnesses", "lost"]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Version(Input):
    expected_version: int = Field(ge=1)


class AvatarUpload(Input):
    image: str = Field(min_length=4, max_length=262144)


PhotoList = Annotated[list[Annotated[str, Field(min_length=4, max_length=262144)]], Field(max_length=5)]


class CaseCreate(Input):
    photos: PhotoList = Field(default_factory=list)
    category: Category
    city_id: UUID
    district_id: UUID
    story: str = Field(min_length=20, max_length=1500)
    signs: str = Field(default="", max_length=500)
    place_label: str = Field(min_length=2, max_length=160)
    occurred_label: str = Field(min_length=2, max_length=120)
    latitude: float = Field(ge=-90, le=90, allow_inf_nan=False)
    longitude: float = Field(ge=-180, le=180, allow_inf_nan=False)
    question: str | None = Field(default=None, min_length=2, max_length=200)
    answer: str | None = Field(default=None, min_length=2, max_length=200)
    is_anonymous: bool = True
    lost_direction: Literal["lost", "found"] | None = None
    lost_kind: Literal["item", "pet"] | None = None
    adult_search_confirmed: bool = False
    respects_refusal: bool = False

    @model_validator(mode="after")
    def validate_case(self):
        if bool(self.question) != bool(self.answer):
            raise ValueError("Заполните вопрос и ответ вместе")
        if self.category == "meeting" and not self.question:
            raise ValueError("Добавьте проверочный вопрос")
        if self.category in ("meeting", "old_friends") and not (
            self.adult_search_confirmed and self.respects_refusal
        ):
            raise ValueError("Подтвердите правила поиска человека")
        if self.category == "lost" and not (self.lost_direction and self.lost_kind):
            raise ValueError("Укажите, что потерялось или найдено")
        if self.category != "lost" and (self.lost_kind or self.lost_direction):
            raise ValueError("Подтип доступен только для потерянного")
        return self


class CaseEdit(Version):
    city_id: UUID | None = None
    photos: PhotoList | None = None
    story: str | None = Field(default=None, min_length=20, max_length=1500)
    signs: str | None = Field(default=None, max_length=500)
    place_label: str | None = Field(default=None, min_length=2, max_length=160)
    occurred_label: str | None = Field(default=None, min_length=2, max_length=120)
    district_id: UUID | None = None
    latitude: float | None = Field(default=None, ge=-90, le=90, allow_inf_nan=False)
    longitude: float | None = Field(default=None, ge=-180, le=180, allow_inf_nan=False)
    check_action: Literal["keep", "replace", "remove"] = "keep"
    question: str | None = Field(default=None, min_length=2, max_length=200)
    answer: str | None = Field(default=None, min_length=2, max_length=200)

    @model_validator(mode="after")
    def validate_pair(self):
        if (self.latitude is None) != (self.longitude is None):
            raise ValueError("Укажите обе координаты")
        if self.check_action == "replace" and not (self.question and self.answer):
            raise ValueError("Заполните новую пару вопрос/ответ")
        if self.check_action != "replace" and (self.question or self.answer):
            raise ValueError("Выберите замену проверки")
        return self


CommentReactionValue = Literal["like"]


class CommentReactionUpdate(Input):
    reaction: CommentReactionValue | None

    @field_validator("reaction", mode="before")
    @classmethod
    def reject_legacy_dislike(cls, value):
        if value == "dislike":
            raise AppError(
                422,
                "reaction_unavailable",
                "Дизлайки больше недоступны. Можно поставить лайк или убрать свою реакцию.",
                {"reaction": "Поставьте лайк или уберите свою реакцию"},
            )
        return value


class CommentCreate(Input):
    body: str = Field(default="", max_length=1000)
    photos: PhotoList = Field(default_factory=list)
    reply_to_id: UUID | None = None

    @model_validator(mode="after")
    def require_content(self):
        if not self.body and not self.photos:
            raise ValueError("Добавьте текст или фото")
        return self


class HintCreate(Input):
    body: str = Field(min_length=5, max_length=1500)
    source: Literal["firsthand", "nearby", "personal", "elsewhere"]
    own_contact_confirmed: bool = False


class HintEdit(Version):
    body: str = Field(min_length=5, max_length=1500)
    own_contact_confirmed: bool = False


class HintReview(Version):
    review: Literal["helpful", "not_helpful"]


class Answer(Input):
    answer: str = Field(min_length=1, max_length=200)


class InvitationResolve(Input):
    token: str = Field(min_length=20, max_length=200)


class ClaimCreate(Input):
    proof: str | None = Field(default=None, min_length=20, max_length=200)
    desired_contact: bool
    context: str = Field(default="", max_length=500)
    invitation_token: str | None = Field(default=None, min_length=20, max_length=200)


class AcceptClaim(Version):
    grant_contact: bool = False


class ConsentUpdate(Version):
    status: Literal["granted", "declined", "revoked"]


class ResolutionCreate(Version):
    outcome: Literal[
        "found_contact", "found_no_contact", "information_received", "item_returned", "pet_returned"
    ]
    verification_kind: Literal["participant_confirmed", "author_reported"] = "participant_confirmed"
    claim_id: UUID | None = None
    decisive_hint_id: UUID | None = None


class MessageCreate(Input):
    body: str = Field(min_length=1, max_length=4000)
    client_message_id: UUID
    own_contact_confirmed: bool = False


class MessageEdit(Input):
    body: str = Field(min_length=1, max_length=4000)
    expected_edit_seq: int = Field(ge=0)
    own_contact_confirmed: bool = False


class ReadCursor(Input):
    last_read_seq: int = Field(ge=0)


class ThanksCreate(Input):
    body: str = Field(min_length=1, max_length=500)
    to_user_id: UUID | None = None
    return_claim_id: UUID | None = None

    @model_validator(mode="after")
    def one_recipient(self):
        if (self.to_user_id is None) == (self.return_claim_id is None):
            raise ValueError("Выберите одного получателя")
        return self


class PublicationConsent(Version):
    status: Literal["granted", "declined", "revoked"]
