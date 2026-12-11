"""Persistent domain objects. Private text columns contain authenticated ciphertext."""

from datetime import datetime
from uuid import UUID, uuid4

from geoalchemy2 import Geography
from sqlalchemy import (
    Boolean,
    CheckConstraint,
    DateTime,
    Float,
    ForeignKey,
    Index,
    Integer,
    Sequence,
    String,
    Text,
    UniqueConstraint,
    text,
    literal_column,
)
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from app.db.base import Base, utcnow


class Identity:
    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


case_number_sequence = Sequence("case_number_seq", start=1001)


class Case(Identity, Base):
    __tablename__ = "cases"
    public_number: Mapped[int] = mapped_column(
        Integer, case_number_sequence, server_default=case_number_sequence.next_value(), unique=True
    )
    owner_user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    category: Mapped[str] = mapped_column(String(30))
    photos: Mapped[list[str] | None] = mapped_column(JSONB(none_as_null=True), deferred=True)
    photo_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    lost_direction: Mapped[str | None] = mapped_column(String(10))
    lost_kind: Mapped[str | None] = mapped_column(String(10))
    city_id: Mapped[UUID] = mapped_column(ForeignKey("cities.id"))
    district_id: Mapped[UUID] = mapped_column(ForeignKey("districts.id"))
    story: Mapped[str] = mapped_column(Text)
    signs: Mapped[str] = mapped_column(Text, default="")
    place_label: Mapped[str] = mapped_column(String(160))
    occurred_label: Mapped[str] = mapped_column(String(120))
    latitude: Mapped[float] = mapped_column(Float)
    longitude: Mapped[float] = mapped_column(Float)
    public_location: Mapped[object] = mapped_column(Geography(geometry_type="POINT", srid=4326))
    question: Mapped[str | None] = mapped_column(String(200))
    answer_hmac: Mapped[str | None] = mapped_column(String(128))
    question_version: Mapped[int] = mapped_column(Integer, default=1)
    is_anonymous: Mapped[bool] = mapped_column(Boolean, default=True)
    adult_search_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)
    respects_refusal: Mapped[bool] = mapped_column(Boolean, default=False)
    lifecycle: Mapped[str] = mapped_column(String(20), default="open")
    moderation_status: Mapped[str] = mapped_column(String(20), default="published")
    archived_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    published_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    is_complex: Mapped[bool] = mapped_column(Boolean, default=False)
    version: Mapped[int] = mapped_column(Integer, default=1)
    __table_args__ = (
        CheckConstraint("category IN ('meeting','old_friends','witnesses','lost')"),
        CheckConstraint("lifecycle IN ('open','solved','closed')"),
        CheckConstraint("moderation_status IN ('published','pending_review','rejected','removed')"),
        CheckConstraint("latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180"),
        CheckConstraint(
            "(category='lost' AND lost_direction IN ('lost','found') AND lost_kind IN ('item','pet')) OR (category!='lost' AND lost_direction IS NULL AND lost_kind IS NULL)"
        ),
        Index("ix_case_feed", "city_id", "district_id", "moderation_status", "lifecycle", "created_at", "id"),
        CheckConstraint("version > 0 AND question_version > 0", name="ck_cases_versions_positive"),
        Index(
            "ix_case_public_fts",
            text(
                "to_tsvector('russian'::regconfig, (((story || ' '::text) || signs) || ' '::text) || place_label::text)"
            ),
            postgresql_using="gin",
        ),
        Index(
            "ix_case_public_trgm",
            literal_column("((((story || ' '::text) || signs) || ' '::text) || place_label::text)").label(
                "public_text"
            ),
            postgresql_using="gin",
            postgresql_ops={"public_text": "gin_trgm_ops"},
        ),
    )


class Comment(Identity, Base):
    __tablename__ = "comments"
    __table_args__ = (Index("ix_comments_reply_created", "reply_to_id", "created_at", "id"),)
    photos: Mapped[list[str] | None] = mapped_column(JSONB(none_as_null=True), deferred=True)
    photo_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    reply_to_id: Mapped[UUID | None] = mapped_column(ForeignKey("comments.id", ondelete="SET NULL"))
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), index=True)
    author_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    body: Mapped[str] = mapped_column(Text)
    district_id: Mapped[UUID | None] = mapped_column(ForeignKey("districts.id"))
    moderation_status: Mapped[str] = mapped_column(String(20), default="published")
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    helpful_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    version: Mapped[int] = mapped_column(Integer, default=1)


class CommentReaction(Base):
    __tablename__ = "comment_reactions"
    comment_id: Mapped[UUID] = mapped_column(ForeignKey("comments.id", ondelete="CASCADE"), primary_key=True)
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True, index=True)
    reaction: Mapped[str] = mapped_column(String(7))
    __table_args__ = (CheckConstraint("reaction IN ('like','dislike')", name="ck_comment_reactions_value"),)


class CommentBookmark(Identity, Base):
    __tablename__ = "comment_bookmarks"
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"))
    comment_id: Mapped[UUID] = mapped_column(ForeignKey("comments.id", ondelete="CASCADE"))
    __table_args__ = (
        UniqueConstraint("user_id", "comment_id"),
        Index("ix_comment_bookmarks_user_created", "user_id", "created_at", "id"),
    )


class Hint(Identity, Base):
    __tablename__ = "hints"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), index=True)
    helper_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    source: Mapped[str] = mapped_column(String(20))
    body: Mapped[str] = mapped_column(Text)
    delivery_state: Mapped[str] = mapped_column(String(20), default="sent")
    review_status: Mapped[str] = mapped_column(String(25), default="unreviewed")
    removed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    viewed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    helpful_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    district_id: Mapped[UUID | None] = mapped_column(ForeignKey("districts.id"))
    case_district_id: Mapped[UUID] = mapped_column(ForeignKey("districts.id"))
    is_local: Mapped[bool] = mapped_column(Boolean)
    is_cold: Mapped[bool] = mapped_column(Boolean)
    version: Mapped[int] = mapped_column(Integer, default=1)
    __table_args__ = (
        CheckConstraint("source IN ('firsthand','nearby','personal','elsewhere')"),
        CheckConstraint("review_status IN ('unreviewed','helpful','not_helpful','confirmed_abuse')"),
        CheckConstraint(
            "delivery_state IN ('sent','viewed') AND version > 0", name="ck_hints_delivery_version"
        ),
    )


class Invitation(Identity, Base):
    __tablename__ = "invitations"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"))
    hint_id: Mapped[UUID] = mapped_column(ForeignKey("hints.id"))
    token_hash: Mapped[str] = mapped_column(String(128), unique=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class CheckProof(Identity, Base):
    __tablename__ = "case_check_proofs"
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"))
    question_version: Mapped[int] = mapped_column(Integer)
    token_hash: Mapped[str] = mapped_column(String(128), unique=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    consumed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class CheckAttempt(Base):
    __tablename__ = "case_check_attempts"
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), primary_key=True)
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), primary_key=True)
    attempts: Mapped[int] = mapped_column(Integer, default=0)
    window_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class Claim(Identity, Base):
    __tablename__ = "claims"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), index=True)
    claimant_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    status: Mapped[str] = mapped_column(String(20), default="pending")
    question_version: Mapped[int] = mapped_column(Integer)
    check_status: Mapped[str] = mapped_column(String(25))
    context: Mapped[str] = mapped_column(Text)
    desired_contact: Mapped[bool] = mapped_column(Boolean)
    attribution_hint_id: Mapped[UUID | None] = mapped_column(ForeignKey("hints.id"))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    version: Mapped[int] = mapped_column(Integer, default=1)
    invalidation_reason: Mapped[str | None] = mapped_column(String(60))
    __table_args__ = (
        CheckConstraint(
            "status IN ('pending','accepted','rejected','withdrawn','expired','invalidated')",
            name="ck_claims_status",
        ),
        CheckConstraint("check_status IN ('passed','not_configured')", name="ck_claims_check_status"),
        CheckConstraint("version > 0 AND question_version > 0", name="ck_claims_versions_positive"),
        Index(
            "uq_active_claim",
            "case_id",
            "claimant_id",
            unique=True,
            postgresql_where=text("status IN ('pending','accepted')"),
        ),
    )


class Consent(Base):
    __tablename__ = "consents"
    claim_id: Mapped[UUID] = mapped_column(ForeignKey("claims.id"), primary_key=True)
    side: Mapped[str] = mapped_column(String(12), primary_key=True)
    actor_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    status: Mapped[str] = mapped_column(String(12), default="unknown")
    policy_version: Mapped[str] = mapped_column(String(20), default="2026-11-18")
    changed_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    __table_args__ = (
        CheckConstraint("status IN ('unknown','granted','declined','revoked')"),
        CheckConstraint("side IN ('owner','claimant')"),
    )


class ContactClosure(Base):
    __tablename__ = "case_contact_closures"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), primary_key=True)
    pair_key: Mapped[str] = mapped_column(String(80), primary_key=True)
    reason: Mapped[str] = mapped_column(String(40))
    closed_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class Resolution(Identity, Base):
    __tablename__ = "resolutions"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), unique=True)
    status: Mapped[str] = mapped_column(String(30), default="pending_confirmation")
    version: Mapped[int] = mapped_column(Integer, default=1)
    outcome: Mapped[str] = mapped_column(String(30))
    verification_kind: Mapped[str] = mapped_column(String(30))
    claim_id: Mapped[UUID | None] = mapped_column(ForeignKey("claims.id"))
    decisive_hint_id: Mapped[UUID | None] = mapped_column(ForeignKey("hints.id"))
    helper_id: Mapped[UUID | None] = mapped_column(ForeignKey("users.id"))
    owner_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)
    participant_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)
    confirmed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    history: Mapped[list] = mapped_column(JSONB, default=list)
    __table_args__ = (
        CheckConstraint(
            "status IN ('pending_confirmation','confirmed','rejected','cancelled','reversed')",
            name="ck_resolutions_status",
        ),
        CheckConstraint(
            "verification_kind IN ('participant_confirmed','author_reported') AND version > 0",
            name="ck_resolutions_verification_version",
        ),
    )


class Chat(Identity, Base):
    __tablename__ = "chats"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"))
    claim_id: Mapped[UUID] = mapped_column(ForeignKey("claims.id"), unique=True)
    pair_key: Mapped[str] = mapped_column(String(80))
    owner_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    claimant_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    status: Mapped[str] = mapped_column(String(20), default="open")
    last_edit_seq: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    last_message_seq: Mapped[int] = mapped_column(Integer, default=0)
    owner_read_seq: Mapped[int] = mapped_column(Integer, default=0)
    claimant_read_seq: Mapped[int] = mapped_column(Integer, default=0)
    version: Mapped[int] = mapped_column(Integer, default=1)
    __table_args__ = (
        UniqueConstraint("case_id", "pair_key"),
        Index("ix_chats_pair_created", "pair_key", "created_at", "id"),
        CheckConstraint("status IN ('open','closed') AND version > 0", name="ck_chats_status_version"),
        CheckConstraint(
            "last_message_seq >= 0 AND owner_read_seq BETWEEN 0 AND last_message_seq "
            "AND claimant_read_seq BETWEEN 0 AND last_message_seq",
            name="ck_chats_sequence_bounds",
        ),
    )


class Message(Identity, Base):
    __tablename__ = "messages"
    chat_id: Mapped[UUID] = mapped_column(ForeignKey("chats.id"), index=True)
    sender_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    client_message_id: Mapped[UUID] = mapped_column()
    seq: Mapped[int] = mapped_column(Integer)
    edit_seq: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    edited_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    initial_body_hash: Mapped[str | None] = mapped_column(String(64))
    body: Mapped[str | None] = mapped_column(Text)
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (
        UniqueConstraint("sender_id", "client_message_id"),
        UniqueConstraint("chat_id", "seq"),
        Index("ix_messages_chat_created", "chat_id", "created_at", "id"),
        Index("ix_messages_chat_edit", "chat_id", "edit_seq", postgresql_where=text("edit_seq > 0")),
        CheckConstraint("seq > 0"),
    )


class Follow(Base):
    __tablename__ = "case_follows"
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), primary_key=True)
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"), primary_key=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class Notification(Identity, Base):
    __tablename__ = "notifications"
    recipient_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    type: Mapped[str] = mapped_column(String(50))
    title: Mapped[str] = mapped_column(String(200))
    case_id: Mapped[UUID | None] = mapped_column(ForeignKey("cases.id"))
    entity_id: Mapped[UUID | None] = mapped_column()
    source_event: Mapped[str] = mapped_column(String(180))
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    __table_args__ = (UniqueConstraint("recipient_id", "type", "source_event"),)


class Ledger(Identity, Base):
    __tablename__ = "points_ledger"
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    case_id: Mapped[UUID | None] = mapped_column(ForeignKey("cases.id"))
    award_id: Mapped[UUID] = mapped_column(default=uuid4, index=True)
    entry_kind: Mapped[str] = mapped_column(String(20), default="award")
    reason: Mapped[str] = mapped_column(String(40))
    amount: Mapped[int] = mapped_column(Integer)
    source_event_id: Mapped[str] = mapped_column(String(180), unique=True)
    district_id: Mapped[UUID | None] = mapped_column(ForeignKey("districts.id"))
    case_district_id: Mapped[UUID | None] = mapped_column(ForeignKey("districts.id"))
    is_local: Mapped[bool] = mapped_column(Boolean, default=False)
    is_cold: Mapped[bool] = mapped_column(Boolean, default=False)
    effective_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    ranking_month: Mapped[str] = mapped_column(String(7))
    adjustment_of: Mapped[UUID | None] = mapped_column(ForeignKey("points_ledger.id"), unique=True)
    moderation_action_id: Mapped[UUID | None] = mapped_column()
    __table_args__ = (
        CheckConstraint("entry_kind IN ('award','adjustment') AND amount != 0", name="ck_ledger_kind_amount"),
        CheckConstraint("ranking_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'", name="ck_ledger_month_format"),
        Index(
            "uq_helpful_award",
            "case_id",
            "user_id",
            "reason",
            unique=True,
            postgresql_where=text("entry_kind='award' AND reason IN ('helpful_hint','helpful_comment')"),
        ),
        Index(
            "uq_solve_award",
            "case_id",
            unique=True,
            postgresql_where=text("entry_kind='award' AND reason='solve'"),
        ),
        Index(
            "uq_contact_award",
            "case_id",
            unique=True,
            postgresql_where=text("entry_kind='award' AND reason='contact'"),
        ),
        UniqueConstraint("award_id", "moderation_action_id"),
    )


class Badge(Base):
    __tablename__ = "user_badges"
    user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), primary_key=True)
    key: Mapped[str] = mapped_column(String(30), primary_key=True)
    district_id: Mapped[UUID | None] = mapped_column(ForeignKey("districts.id"))
    earned_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class MonthlyTitle(Base):
    __tablename__ = "monthly_titles"
    month: Mapped[str] = mapped_column(String(7), primary_key=True)
    district_id: Mapped[UUID] = mapped_column(ForeignKey("districts.id"), primary_key=True)
    winner_user_id: Mapped[UUID | None] = mapped_column(ForeignKey("users.id"))
    score: Mapped[int] = mapped_column(Integer, default=0)
    awarded_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class Thanks(Identity, Base):
    __tablename__ = "thanks"
    case_id: Mapped[UUID] = mapped_column(ForeignKey("cases.id"))
    from_user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    to_user_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), index=True)
    body: Mapped[str] = mapped_column(Text)
    moderation_status: Mapped[str] = mapped_column(String(20), default="published")
    publication_consent: Mapped[str] = mapped_column(String(12), default="unknown")
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    version: Mapped[int] = mapped_column(Integer, default=1)


class Block(Identity, Base):
    __tablename__ = "blocks"
    blocker_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    blocked_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"))
    context_label: Mapped[str] = mapped_column(String(100))
    hide_identity: Mapped[bool] = mapped_column(Boolean, default=False)
    __table_args__ = (
        UniqueConstraint("blocker_id", "blocked_id"),
        CheckConstraint("blocker_id != blocked_id"),
    )


class ProductIdempotency(Base):
    __tablename__ = "product_idempotency"
    actor_id: Mapped[UUID] = mapped_column(ForeignKey("users.id"), primary_key=True)
    route: Mapped[str] = mapped_column(String(160), primary_key=True)
    key: Mapped[str] = mapped_column(String(100), primary_key=True)
    request_hash: Mapped[str] = mapped_column(String(64))
    result_type: Mapped[str | None] = mapped_column(String(40))
    result_id: Mapped[UUID | None] = mapped_column()
    encrypted_result: Mapped[str | None] = mapped_column(Text)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
