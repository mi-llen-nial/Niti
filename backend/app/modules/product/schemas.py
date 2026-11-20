from typing import Literal
from uuid import UUID
from pydantic import BaseModel, ConfigDict, Field, model_validator

Category = Literal["meeting", "old_friends", "witnesses", "lost"]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Version(Input):
    expected_version: int = Field(ge=1)


PhotoList = list[str]


class CaseCreate(Input):
    photos: PhotoList = Field(default_factory=list, max_length=3)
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
    photos: PhotoList | None = Field(default=None, max_length=3)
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


class CommentCreate(Input):
    body: str = Field(min_length=1, max_length=1000)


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


class ReadCursor(Input):
    last_read_seq: int = Field(ge=0)


class ThanksCreate(Input):
    body: str = Field(min_length=1, max_length=500)
    to_user_id: UUID


class PublicationConsent(Version):
    status: Literal["granted", "declined", "revoked"]
