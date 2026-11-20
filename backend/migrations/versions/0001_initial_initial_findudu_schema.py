"""Initial Findudu schema

Revision ID: 0001_initial
Revises:
"""

from typing import Sequence, Union
from uuid import UUID
from alembic import op
import sqlalchemy as sa
from geoalchemy2 import Geography
from sqlalchemy.dialects import postgresql

revision: str = "0001_initial"
down_revision: Union[str, Sequence[str], None] = None
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("CREATE EXTENSION IF NOT EXISTS postgis")
    op.execute("CREATE EXTENSION IF NOT EXISTS pg_trgm")
    op.execute("CREATE SEQUENCE case_number_seq START WITH 1001")
    # Frozen schema generated from reviewed models; no live metadata imports.
    op.create_table(
        "cities",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("name", sa.String(length=100), nullable=False),
        sa.Column("timezone", sa.String(length=64), nullable=False),
        sa.Column("latitude", sa.Float(), nullable=False),
        sa.Column("longitude", sa.Float(), nullable=False),
        sa.Column("active", sa.Boolean(), nullable=False),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_cities")),
        sa.UniqueConstraint("name", name=op.f("uq_cities_name")),
    )
    op.create_table(
        "rate_limit_buckets",
        sa.Column("key", sa.String(length=150), nullable=False),
        sa.Column("count", sa.Integer(), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.PrimaryKeyConstraint("key", name=op.f("pk_rate_limit_buckets")),
    )
    op.create_index(
        op.f("ix_rate_limit_buckets_expires_at"), "rate_limit_buckets", ["expires_at"], unique=False
    )
    op.create_table(
        "worker_heartbeats",
        sa.Column("name", sa.String(length=100), nullable=False),
        sa.Column("last_seen_at", sa.DateTime(timezone=True), nullable=False),
        sa.PrimaryKeyConstraint("name", name=op.f("pk_worker_heartbeats")),
    )
    op.create_table(
        "districts",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("city_id", sa.Uuid(), nullable=False),
        sa.Column("name", sa.String(length=100), nullable=False),
        sa.Column("latitude", sa.Float(), nullable=False),
        sa.Column("longitude", sa.Float(), nullable=False),
        sa.ForeignKeyConstraint(["city_id"], ["cities.id"], name=op.f("fk_districts_city_id_cities")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_districts")),
        sa.UniqueConstraint("city_id", "name", name=op.f("uq_districts_city_id")),
    )
    op.create_index(op.f("ix_districts_city_id"), "districts", ["city_id"], unique=False)
    op.create_table(
        "users",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("email", sa.String(length=320), nullable=True),
        sa.Column("username", sa.String(length=24), nullable=True),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("role", sa.String(length=20), nullable=False),
        sa.Column("city_id", sa.Uuid(), nullable=True),
        sa.Column("district_id", sa.Uuid(), nullable=True),
        sa.Column("district_changed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("onboarding_completed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("adult_confirmed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("terms_version", sa.String(length=32), nullable=True),
        sa.Column("terms_accepted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("settings", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("is_test", sa.Boolean(), nullable=False),
        sa.CheckConstraint("role IN ('user','moderator','admin')", name="role"),
        sa.CheckConstraint("status IN ('active','banned','deleting','deleted')", name="status"),
        sa.ForeignKeyConstraint(["city_id"], ["cities.id"], name=op.f("fk_users_city_id_cities")),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_users_district_id_districts")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_users")),
        sa.UniqueConstraint("email", name=op.f("uq_users_email")),
        sa.UniqueConstraint("username", name=op.f("uq_users_username")),
    )
    op.create_index(op.f("ix_users_status"), "users", ["status"], unique=False)
    op.create_table(
        "auth_sessions",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("family_id", sa.Uuid(), nullable=False),
        sa.Column("scope", sa.String(length=24), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("revoked_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("auth_time", sa.DateTime(timezone=True), nullable=False),
        sa.Column("device_label", sa.String(length=80), nullable=False),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_auth_sessions_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_auth_sessions")),
    )
    op.create_index(op.f("ix_auth_sessions_user_id"), "auth_sessions", ["user_id"], unique=False)
    op.create_table(
        "blocks",
        sa.Column("blocker_id", sa.Uuid(), nullable=False),
        sa.Column("blocked_id", sa.Uuid(), nullable=False),
        sa.Column("context_label", sa.String(length=100), nullable=False),
        sa.Column("hide_identity", sa.Boolean(), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("blocker_id != blocked_id", name=op.f("ck_blocks_de1a0fd4")),
        sa.ForeignKeyConstraint(["blocked_id"], ["users.id"], name=op.f("fk_blocks_blocked_id_users")),
        sa.ForeignKeyConstraint(["blocker_id"], ["users.id"], name=op.f("fk_blocks_blocker_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_blocks")),
        sa.UniqueConstraint("blocker_id", "blocked_id", name=op.f("uq_blocks_blocker_id")),
    )
    op.create_table(
        "cases",
        sa.Column(
            "public_number",
            sa.Integer(),
            server_default=sa.text("nextval('case_number_seq')"),
            nullable=False,
        ),
        sa.Column("owner_user_id", sa.Uuid(), nullable=False),
        sa.Column("category", sa.String(length=30), nullable=False),
        sa.Column("lost_direction", sa.String(length=10), nullable=True),
        sa.Column("lost_kind", sa.String(length=10), nullable=True),
        sa.Column("city_id", sa.Uuid(), nullable=False),
        sa.Column("district_id", sa.Uuid(), nullable=False),
        sa.Column("story", sa.Text(), nullable=False),
        sa.Column("signs", sa.Text(), nullable=False),
        sa.Column("place_label", sa.String(length=160), nullable=False),
        sa.Column("occurred_label", sa.String(length=120), nullable=False),
        sa.Column("latitude", sa.Float(), nullable=False),
        sa.Column("longitude", sa.Float(), nullable=False),
        sa.Column(
            "public_location",
            Geography(geometry_type="POINT", srid=4326, spatial_index=False),
            nullable=False,
        ),
        sa.Column("question", sa.String(length=200), nullable=True),
        sa.Column("answer_hmac", sa.String(length=128), nullable=True),
        sa.Column("question_version", sa.Integer(), nullable=False),
        sa.Column("is_anonymous", sa.Boolean(), nullable=False),
        sa.Column("adult_search_confirmed", sa.Boolean(), nullable=False),
        sa.Column("respects_refusal", sa.Boolean(), nullable=False),
        sa.Column("lifecycle", sa.String(length=20), nullable=False),
        sa.Column("moderation_status", sa.String(length=20), nullable=False),
        sa.Column("archived_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("published_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("is_complex", sa.Boolean(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "(category='lost' AND lost_direction IN ('lost','found') AND lost_kind IN ('item','pet')) OR (category!='lost' AND lost_direction IS NULL AND lost_kind IS NULL)",
            name=op.f("ck_cases_fa72a6f5"),
        ),
        sa.CheckConstraint(
            "category IN ('meeting','old_friends','witnesses','lost')", name=op.f("ck_cases_8e606036")
        ),
        sa.CheckConstraint("lifecycle IN ('open','solved','closed')", name=op.f("ck_cases_ce163a22")),
        sa.CheckConstraint(
            "moderation_status IN ('published','pending_review','rejected','removed')",
            name=op.f("ck_cases_fa2afdc8"),
        ),
        sa.CheckConstraint(
            "latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180", name=op.f("ck_cases_ed625aef")
        ),
        sa.ForeignKeyConstraint(["city_id"], ["cities.id"], name=op.f("fk_cases_city_id_cities")),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_cases_district_id_districts")
        ),
        sa.ForeignKeyConstraint(["owner_user_id"], ["users.id"], name=op.f("fk_cases_owner_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_cases")),
        sa.UniqueConstraint("public_number", name=op.f("uq_cases_public_number")),
    )
    op.create_index(
        "idx_cases_public_location", "cases", ["public_location"], unique=False, postgresql_using="gist"
    )
    op.create_index(
        "ix_case_feed",
        "cases",
        ["city_id", "district_id", "moderation_status", "lifecycle", "created_at", "id"],
        unique=False,
    )
    op.create_index(op.f("ix_cases_owner_user_id"), "cases", ["owner_user_id"], unique=False)
    op.create_table(
        "deletion_jobs",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("receipt_hash", sa.String(length=64), nullable=False),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("requested_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("completed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("progress", sa.Integer(), nullable=False),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_deletion_jobs_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_deletion_jobs")),
        sa.UniqueConstraint("receipt_hash", name=op.f("uq_deletion_jobs_receipt_hash")),
        sa.UniqueConstraint("user_id", name=op.f("uq_deletion_jobs_user_id")),
    )
    op.create_table(
        "monthly_titles",
        sa.Column("month", sa.String(length=7), nullable=False),
        sa.Column("district_id", sa.Uuid(), nullable=False),
        sa.Column("winner_user_id", sa.Uuid(), nullable=True),
        sa.Column("score", sa.Integer(), nullable=False),
        sa.Column("awarded_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_monthly_titles_district_id_districts")
        ),
        sa.ForeignKeyConstraint(
            ["winner_user_id"], ["users.id"], name=op.f("fk_monthly_titles_winner_user_id_users")
        ),
        sa.PrimaryKeyConstraint("month", "district_id", name=op.f("pk_monthly_titles")),
    )
    op.create_table(
        "outbox_jobs",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("dedupe_key", sa.String(length=240), nullable=False),
        sa.Column("kind", sa.String(length=50), nullable=False),
        sa.Column("payload_cipher", sa.Text(), nullable=True),
        sa.Column("reference_id", sa.Uuid(), nullable=True),
        sa.Column("user_id", sa.Uuid(), nullable=True),
        sa.Column("state", sa.String(length=20), nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("next_attempt_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("lease_until", sa.DateTime(timezone=True), nullable=True),
        sa.Column("lease_owner", sa.Uuid(), nullable=True),
        sa.Column("lease_version", sa.Integer(), nullable=False),
        sa.Column("last_error_code", sa.String(length=80), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("finished_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_outbox_jobs_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_outbox_jobs")),
        sa.UniqueConstraint("dedupe_key", name=op.f("uq_outbox_jobs_dedupe_key")),
    )
    op.create_index(op.f("ix_outbox_jobs_kind"), "outbox_jobs", ["kind"], unique=False)
    op.create_index(op.f("ix_outbox_jobs_next_attempt_at"), "outbox_jobs", ["next_attempt_at"], unique=False)
    op.create_index(op.f("ix_outbox_jobs_reference_id"), "outbox_jobs", ["reference_id"], unique=False)
    op.create_index(op.f("ix_outbox_jobs_state"), "outbox_jobs", ["state"], unique=False)
    op.create_table(
        "product_idempotency",
        sa.Column("actor_id", sa.Uuid(), nullable=False),
        sa.Column("route", sa.String(length=160), nullable=False),
        sa.Column("key", sa.String(length=100), nullable=False),
        sa.Column("request_hash", sa.String(length=64), nullable=False),
        sa.Column("result_type", sa.String(length=40), nullable=True),
        sa.Column("result_id", sa.Uuid(), nullable=True),
        sa.Column("encrypted_result", sa.Text(), nullable=True),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["actor_id"], ["users.id"], name=op.f("fk_product_idempotency_actor_id_users")
        ),
        sa.PrimaryKeyConstraint("actor_id", "route", "key", name=op.f("pk_product_idempotency")),
    )
    op.create_table(
        "reports",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("reporter_id", sa.Uuid(), nullable=False),
        sa.Column("target_type", sa.String(length=20), nullable=False),
        sa.Column("target_id", sa.Uuid(), nullable=False),
        sa.Column("target_owner_id", sa.Uuid(), nullable=False),
        sa.Column("reason", sa.String(length=30), nullable=False),
        sa.Column("details_cipher", sa.Text(), nullable=True),
        sa.Column("status", sa.String(length=30), nullable=False),
        sa.Column("request_key", sa.String(length=100), nullable=False),
        sa.Column("request_hash", sa.String(length=64), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("resolved_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(["reporter_id"], ["users.id"], name=op.f("fk_reports_reporter_id_users")),
        sa.ForeignKeyConstraint(
            ["target_owner_id"], ["users.id"], name=op.f("fk_reports_target_owner_id_users")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_reports")),
        sa.UniqueConstraint("reporter_id", "request_key", name=op.f("uq_reports_reporter_id")),
    )
    op.create_index(op.f("ix_reports_reporter_id"), "reports", ["reporter_id"], unique=False)
    op.create_index(op.f("ix_reports_target_id"), "reports", ["target_id"], unique=False)
    op.create_table(
        "user_badges",
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("key", sa.String(length=30), nullable=False),
        sa.Column("district_id", sa.Uuid(), nullable=True),
        sa.Column("earned_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("revoked_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_user_badges_district_id_districts")
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_user_badges_user_id_users")),
        sa.PrimaryKeyConstraint("user_id", "key", name=op.f("pk_user_badges")),
    )
    op.create_table(
        "audit_entries",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("actor_id", sa.Uuid(), nullable=True),
        sa.Column("action", sa.String(length=50), nullable=False),
        sa.Column("target_type", sa.String(length=30), nullable=False),
        sa.Column("target_id", sa.Uuid(), nullable=False),
        sa.Column("report_id", sa.Uuid(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["actor_id"], ["users.id"], name=op.f("fk_audit_entries_actor_id_users")),
        sa.ForeignKeyConstraint(
            ["report_id"], ["reports.id"], name=op.f("fk_audit_entries_report_id_reports")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_audit_entries")),
    )
    op.create_table(
        "auth_challenges",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("email", sa.String(length=320), nullable=True),
        sa.Column("purpose", sa.String(length=32), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=True),
        sa.Column("session_id", sa.Uuid(), nullable=True),
        sa.Column("code_hmac", sa.String(length=64), nullable=True),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("delivery_state", sa.String(length=20), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("used_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("terminal_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(
            ["session_id"], ["auth_sessions.id"], name=op.f("fk_auth_challenges_session_id_auth_sessions")
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_auth_challenges_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_auth_challenges")),
    )
    op.create_index(
        "ix_auth_challenge_email_purpose", "auth_challenges", ["email", "purpose", "created_at"], unique=False
    )
    op.create_table(
        "auth_idempotency_records",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("scope", sa.String(length=40), nullable=False),
        sa.Column("actor", sa.String(length=64), nullable=False),
        sa.Column("key", sa.String(length=128), nullable=False),
        sa.Column("request_hash", sa.String(length=64), nullable=False),
        sa.Column("response_cipher", sa.Text(), nullable=False),
        sa.Column("session_id", sa.Uuid(), nullable=True),
        sa.Column("user_id", sa.Uuid(), nullable=True),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["session_id"],
            ["auth_sessions.id"],
            name=op.f("fk_auth_idempotency_records_session_id_auth_sessions"),
        ),
        sa.ForeignKeyConstraint(
            ["user_id"], ["users.id"], name=op.f("fk_auth_idempotency_records_user_id_users")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_auth_idempotency_records")),
        sa.UniqueConstraint("scope", "actor", "key", name=op.f("uq_auth_idempotency_records_scope")),
    )
    op.create_index(
        op.f("ix_auth_idempotency_records_expires_at"),
        "auth_idempotency_records",
        ["expires_at"],
        unique=False,
    )
    op.create_table(
        "case_check_attempts",
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.Column("window_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_case_check_attempts_case_id_cases")),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_case_check_attempts_user_id_users")),
        sa.PrimaryKeyConstraint("user_id", "case_id", name=op.f("pk_case_check_attempts")),
    )
    op.create_table(
        "case_check_proofs",
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("question_version", sa.Integer(), nullable=False),
        sa.Column("token_hash", sa.String(length=128), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("consumed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_case_check_proofs_case_id_cases")),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_case_check_proofs_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_case_check_proofs")),
        sa.UniqueConstraint("token_hash", name=op.f("uq_case_check_proofs_token_hash")),
    )
    op.create_table(
        "case_contact_closures",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("pair_key", sa.String(length=80), nullable=False),
        sa.Column("reason", sa.String(length=40), nullable=False),
        sa.Column("closed_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["case_id"], ["cases.id"], name=op.f("fk_case_contact_closures_case_id_cases")
        ),
        sa.PrimaryKeyConstraint("case_id", "pair_key", name=op.f("pk_case_contact_closures")),
    )
    op.create_table(
        "case_follows",
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_case_follows_case_id_cases")),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_case_follows_user_id_users")),
        sa.PrimaryKeyConstraint("user_id", "case_id", name=op.f("pk_case_follows")),
    )
    op.create_table(
        "comments",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("author_id", sa.Uuid(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("district_id", sa.Uuid(), nullable=True),
        sa.Column("moderation_status", sa.String(length=20), nullable=False),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("helpful_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["author_id"], ["users.id"], name=op.f("fk_comments_author_id_users")),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_comments_case_id_cases")),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_comments_district_id_districts")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_comments")),
    )
    op.create_index(op.f("ix_comments_case_id"), "comments", ["case_id"], unique=False)
    op.create_table(
        "community_review_tasks",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("owner_id", sa.Uuid(), nullable=False),
        sa.Column("excerpt", sa.String(length=1500), nullable=False),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["case_id"], ["cases.id"], name=op.f("fk_community_review_tasks_case_id_cases")
        ),
        sa.ForeignKeyConstraint(
            ["owner_id"], ["users.id"], name=op.f("fk_community_review_tasks_owner_id_users")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_community_review_tasks")),
    )
    op.create_table(
        "device_tokens",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("device_id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("session_id", sa.Uuid(), nullable=False),
        sa.Column("token", sa.String(length=512), nullable=False),
        sa.Column("environment", sa.String(length=20), nullable=False),
        sa.Column("topic", sa.String(length=180), nullable=False),
        sa.Column("enabled", sa.Boolean(), nullable=False),
        sa.ForeignKeyConstraint(
            ["session_id"], ["auth_sessions.id"], name=op.f("fk_device_tokens_session_id_auth_sessions")
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_device_tokens_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_device_tokens")),
        sa.UniqueConstraint("token", "environment", "topic", name=op.f("uq_device_tokens_token")),
    )
    op.create_index(op.f("ix_device_tokens_device_id"), "device_tokens", ["device_id"], unique=False)
    op.create_index(op.f("ix_device_tokens_session_id"), "device_tokens", ["session_id"], unique=False)
    op.create_index(op.f("ix_device_tokens_user_id"), "device_tokens", ["user_id"], unique=False)
    op.create_table(
        "hints",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("helper_id", sa.Uuid(), nullable=False),
        sa.Column("source", sa.String(length=20), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("delivery_state", sa.String(length=20), nullable=False),
        sa.Column("review_status", sa.String(length=25), nullable=False),
        sa.Column("removed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("viewed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("helpful_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("district_id", sa.Uuid(), nullable=True),
        sa.Column("case_district_id", sa.Uuid(), nullable=False),
        sa.Column("is_local", sa.Boolean(), nullable=False),
        sa.Column("is_cold", sa.Boolean(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "review_status IN ('unreviewed','helpful','not_helpful','confirmed_abuse')",
            name=op.f("ck_hints_8dc71cad"),
        ),
        sa.CheckConstraint(
            "source IN ('firsthand','nearby','personal','elsewhere')", name=op.f("ck_hints_6e3d7b0b")
        ),
        sa.ForeignKeyConstraint(
            ["case_district_id"], ["districts.id"], name=op.f("fk_hints_case_district_id_districts")
        ),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_hints_case_id_cases")),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_hints_district_id_districts")
        ),
        sa.ForeignKeyConstraint(["helper_id"], ["users.id"], name=op.f("fk_hints_helper_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_hints")),
    )
    op.create_index(op.f("ix_hints_case_id"), "hints", ["case_id"], unique=False)
    op.create_index(op.f("ix_hints_helper_id"), "hints", ["helper_id"], unique=False)
    op.create_table(
        "moderation_actions",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("actor_id", sa.Uuid(), nullable=True),
        sa.Column("affected_user_id", sa.Uuid(), nullable=True),
        sa.Column("report_id", sa.Uuid(), nullable=True),
        sa.Column("action", sa.String(length=40), nullable=False),
        sa.Column("target_type", sa.String(length=30), nullable=False),
        sa.Column("target_id", sa.Uuid(), nullable=False),
        sa.Column("reason", sa.String(length=500), nullable=False),
        sa.Column("changes", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("request_key", sa.String(length=100), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["actor_id"], ["users.id"], name=op.f("fk_moderation_actions_actor_id_users")
        ),
        sa.ForeignKeyConstraint(
            ["affected_user_id"], ["users.id"], name=op.f("fk_moderation_actions_affected_user_id_users")
        ),
        sa.ForeignKeyConstraint(
            ["report_id"], ["reports.id"], name=op.f("fk_moderation_actions_report_id_reports")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_moderation_actions")),
        sa.UniqueConstraint("actor_id", "request_key", name=op.f("uq_moderation_actions_actor_id")),
    )
    op.create_index(
        op.f("ix_moderation_actions_affected_user_id"),
        "moderation_actions",
        ["affected_user_id"],
        unique=False,
    )
    op.create_index(
        op.f("ix_moderation_actions_target_id"), "moderation_actions", ["target_id"], unique=False
    )
    op.create_table(
        "notifications",
        sa.Column("recipient_id", sa.Uuid(), nullable=False),
        sa.Column("type", sa.String(length=50), nullable=False),
        sa.Column("title", sa.String(length=200), nullable=False),
        sa.Column("case_id", sa.Uuid(), nullable=True),
        sa.Column("entity_id", sa.Uuid(), nullable=True),
        sa.Column("source_event", sa.String(length=180), nullable=False),
        sa.Column("read_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_notifications_case_id_cases")),
        sa.ForeignKeyConstraint(
            ["recipient_id"], ["users.id"], name=op.f("fk_notifications_recipient_id_users")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_notifications")),
        sa.UniqueConstraint(
            "recipient_id", "type", "source_event", name=op.f("uq_notifications_recipient_id")
        ),
    )
    op.create_index(op.f("ix_notifications_recipient_id"), "notifications", ["recipient_id"], unique=False)
    op.create_table(
        "points_ledger",
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("case_id", sa.Uuid(), nullable=True),
        sa.Column("award_id", sa.Uuid(), nullable=False),
        sa.Column("entry_kind", sa.String(length=20), nullable=False),
        sa.Column("reason", sa.String(length=40), nullable=False),
        sa.Column("amount", sa.Integer(), nullable=False),
        sa.Column("source_event_id", sa.String(length=180), nullable=False),
        sa.Column("district_id", sa.Uuid(), nullable=True),
        sa.Column("case_district_id", sa.Uuid(), nullable=True),
        sa.Column("is_local", sa.Boolean(), nullable=False),
        sa.Column("is_cold", sa.Boolean(), nullable=False),
        sa.Column("effective_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("ranking_month", sa.String(length=7), nullable=False),
        sa.Column("adjustment_of", sa.Uuid(), nullable=True),
        sa.Column("moderation_action_id", sa.Uuid(), nullable=True),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["adjustment_of"], ["points_ledger.id"], name=op.f("fk_points_ledger_adjustment_of_points_ledger")
        ),
        sa.ForeignKeyConstraint(
            ["case_district_id"], ["districts.id"], name=op.f("fk_points_ledger_case_district_id_districts")
        ),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_points_ledger_case_id_cases")),
        sa.ForeignKeyConstraint(
            ["district_id"], ["districts.id"], name=op.f("fk_points_ledger_district_id_districts")
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_points_ledger_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_points_ledger")),
        sa.UniqueConstraint("adjustment_of", name=op.f("uq_points_ledger_adjustment_of")),
        sa.UniqueConstraint("award_id", "moderation_action_id", name=op.f("uq_points_ledger_award_id")),
        sa.UniqueConstraint("source_event_id", name=op.f("uq_points_ledger_source_event_id")),
    )
    op.create_index(op.f("ix_points_ledger_award_id"), "points_ledger", ["award_id"], unique=False)
    op.create_index(op.f("ix_points_ledger_user_id"), "points_ledger", ["user_id"], unique=False)
    op.create_index(
        "uq_contact_award",
        "points_ledger",
        ["case_id"],
        unique=True,
        postgresql_where=sa.text("entry_kind='award' AND reason='contact'"),
    )
    op.create_index(
        "uq_helpful_award",
        "points_ledger",
        ["case_id", "user_id", "reason"],
        unique=True,
        postgresql_where=sa.text("entry_kind='award' AND reason IN ('helpful_hint','helpful_comment')"),
    )
    op.create_index(
        "uq_solve_award",
        "points_ledger",
        ["case_id"],
        unique=True,
        postgresql_where=sa.text("entry_kind='award' AND reason='solve'"),
    )
    op.create_table(
        "reauth_proofs",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("token_hash", sa.String(length=64), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("session_id", sa.Uuid(), nullable=False),
        sa.Column("operation", sa.String(length=40), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("consumed_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(
            ["session_id"], ["auth_sessions.id"], name=op.f("fk_reauth_proofs_session_id_auth_sessions")
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_reauth_proofs_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_reauth_proofs")),
        sa.UniqueConstraint("token_hash", name=op.f("uq_reauth_proofs_token_hash")),
    )
    op.create_index(op.f("ix_reauth_proofs_user_id"), "reauth_proofs", ["user_id"], unique=False)
    op.create_table(
        "refresh_tokens",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("session_id", sa.Uuid(), nullable=False),
        sa.Column("token_hash", sa.String(length=64), nullable=False),
        sa.Column("issued_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("used_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("replaced_by", sa.Uuid(), nullable=True),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["session_id"], ["auth_sessions.id"], name=op.f("fk_refresh_tokens_session_id_auth_sessions")
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_refresh_tokens")),
        sa.UniqueConstraint("token_hash", name=op.f("uq_refresh_tokens_token_hash")),
    )
    op.create_index(op.f("ix_refresh_tokens_session_id"), "refresh_tokens", ["session_id"], unique=False)
    op.create_table(
        "staff_sessions",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("auth_session_id", sa.Uuid(), nullable=False),
        sa.Column("token_hash", sa.String(length=64), nullable=False),
        sa.Column("csrf_hash", sa.String(length=64), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["auth_session_id"],
            ["auth_sessions.id"],
            name=op.f("fk_staff_sessions_auth_session_id_auth_sessions"),
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_staff_sessions_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_staff_sessions")),
        sa.UniqueConstraint("token_hash", name=op.f("uq_staff_sessions_token_hash")),
    )
    op.create_table(
        "thanks",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("from_user_id", sa.Uuid(), nullable=False),
        sa.Column("to_user_id", sa.Uuid(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("moderation_status", sa.String(length=20), nullable=False),
        sa.Column("publication_consent", sa.String(length=12), nullable=False),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_thanks_case_id_cases")),
        sa.ForeignKeyConstraint(["from_user_id"], ["users.id"], name=op.f("fk_thanks_from_user_id_users")),
        sa.ForeignKeyConstraint(["to_user_id"], ["users.id"], name=op.f("fk_thanks_to_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_thanks")),
    )
    op.create_index(op.f("ix_thanks_to_user_id"), "thanks", ["to_user_id"], unique=False)
    op.create_table(
        "appeals",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("moderation_action_id", sa.Uuid(), nullable=False),
        sa.Column("body_cipher", sa.Text(), nullable=True),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("decision", sa.String(length=500), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("resolved_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(
            ["moderation_action_id"],
            ["moderation_actions.id"],
            name=op.f("fk_appeals_moderation_action_id_moderation_actions"),
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_appeals_user_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_appeals")),
        sa.UniqueConstraint("user_id", "moderation_action_id", name=op.f("uq_appeals_user_id")),
    )
    op.create_index(op.f("ix_appeals_user_id"), "appeals", ["user_id"], unique=False)
    op.create_table(
        "claims",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("claimant_id", sa.Uuid(), nullable=False),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("question_version", sa.Integer(), nullable=False),
        sa.Column("check_status", sa.String(length=25), nullable=False),
        sa.Column("context", sa.Text(), nullable=False),
        sa.Column("desired_contact", sa.Boolean(), nullable=False),
        sa.Column("attribution_hint_id", sa.Uuid(), nullable=True),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("invalidation_reason", sa.String(length=60), nullable=True),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["attribution_hint_id"], ["hints.id"], name=op.f("fk_claims_attribution_hint_id_hints")
        ),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_claims_case_id_cases")),
        sa.ForeignKeyConstraint(["claimant_id"], ["users.id"], name=op.f("fk_claims_claimant_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_claims")),
    )
    op.create_index(op.f("ix_claims_case_id"), "claims", ["case_id"], unique=False)
    op.create_index(op.f("ix_claims_claimant_id"), "claims", ["claimant_id"], unique=False)
    op.create_index(
        "uq_active_claim",
        "claims",
        ["case_id", "claimant_id"],
        unique=True,
        postgresql_where=sa.text("status IN ('pending','accepted')"),
    )
    op.create_table(
        "community_votes",
        sa.Column("task_id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("vote", sa.String(length=30), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["task_id"],
            ["community_review_tasks.id"],
            name=op.f("fk_community_votes_task_id_community_review_tasks"),
        ),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], name=op.f("fk_community_votes_user_id_users")),
        sa.PrimaryKeyConstraint("task_id", "user_id", name=op.f("pk_community_votes")),
    )
    op.create_table(
        "invitations",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("hint_id", sa.Uuid(), nullable=False),
        sa.Column("token_hash", sa.String(length=128), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("revoked_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_invitations_case_id_cases")),
        sa.ForeignKeyConstraint(["hint_id"], ["hints.id"], name=op.f("fk_invitations_hint_id_hints")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_invitations")),
        sa.UniqueConstraint("token_hash", name=op.f("uq_invitations_token_hash")),
    )
    op.create_table(
        "chats",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("claim_id", sa.Uuid(), nullable=False),
        sa.Column("pair_key", sa.String(length=80), nullable=False),
        sa.Column("owner_id", sa.Uuid(), nullable=False),
        sa.Column("claimant_id", sa.Uuid(), nullable=False),
        sa.Column("status", sa.String(length=20), nullable=False),
        sa.Column("last_message_seq", sa.Integer(), nullable=False),
        sa.Column("owner_read_seq", sa.Integer(), nullable=False),
        sa.Column("claimant_read_seq", sa.Integer(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_chats_case_id_cases")),
        sa.ForeignKeyConstraint(["claim_id"], ["claims.id"], name=op.f("fk_chats_claim_id_claims")),
        sa.ForeignKeyConstraint(["claimant_id"], ["users.id"], name=op.f("fk_chats_claimant_id_users")),
        sa.ForeignKeyConstraint(["owner_id"], ["users.id"], name=op.f("fk_chats_owner_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_chats")),
        sa.UniqueConstraint("case_id", "pair_key", name=op.f("uq_chats_case_id")),
        sa.UniqueConstraint("claim_id", name=op.f("uq_chats_claim_id")),
    )
    op.create_index(op.f("ix_chats_claimant_id"), "chats", ["claimant_id"], unique=False)
    op.create_index(op.f("ix_chats_owner_id"), "chats", ["owner_id"], unique=False)
    op.create_table(
        "consents",
        sa.Column("claim_id", sa.Uuid(), nullable=False),
        sa.Column("side", sa.String(length=12), nullable=False),
        sa.Column("actor_id", sa.Uuid(), nullable=False),
        sa.Column("status", sa.String(length=12), nullable=False),
        sa.Column("policy_version", sa.String(length=20), nullable=False),
        sa.Column("changed_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("side IN ('owner','claimant')", name=op.f("ck_consents_758ffa5f")),
        sa.CheckConstraint(
            "status IN ('unknown','granted','declined','revoked')", name=op.f("ck_consents_1d9f9fb8")
        ),
        sa.ForeignKeyConstraint(["actor_id"], ["users.id"], name=op.f("fk_consents_actor_id_users")),
        sa.ForeignKeyConstraint(["claim_id"], ["claims.id"], name=op.f("fk_consents_claim_id_claims")),
        sa.PrimaryKeyConstraint("claim_id", "side", name=op.f("pk_consents")),
    )
    op.create_table(
        "resolutions",
        sa.Column("case_id", sa.Uuid(), nullable=False),
        sa.Column("status", sa.String(length=30), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("outcome", sa.String(length=30), nullable=False),
        sa.Column("verification_kind", sa.String(length=30), nullable=False),
        sa.Column("claim_id", sa.Uuid(), nullable=True),
        sa.Column("decisive_hint_id", sa.Uuid(), nullable=True),
        sa.Column("helper_id", sa.Uuid(), nullable=True),
        sa.Column("owner_confirmed", sa.Boolean(), nullable=False),
        sa.Column("participant_confirmed", sa.Boolean(), nullable=False),
        sa.Column("confirmed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("history", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["case_id"], ["cases.id"], name=op.f("fk_resolutions_case_id_cases")),
        sa.ForeignKeyConstraint(["claim_id"], ["claims.id"], name=op.f("fk_resolutions_claim_id_claims")),
        sa.ForeignKeyConstraint(
            ["decisive_hint_id"], ["hints.id"], name=op.f("fk_resolutions_decisive_hint_id_hints")
        ),
        sa.ForeignKeyConstraint(["helper_id"], ["users.id"], name=op.f("fk_resolutions_helper_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_resolutions")),
        sa.UniqueConstraint("case_id", name=op.f("uq_resolutions_case_id")),
    )
    op.create_table(
        "messages",
        sa.Column("chat_id", sa.Uuid(), nullable=False),
        sa.Column("sender_id", sa.Uuid(), nullable=False),
        sa.Column("client_message_id", sa.Uuid(), nullable=False),
        sa.Column("seq", sa.Integer(), nullable=False),
        sa.Column("body", sa.Text(), nullable=True),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("seq > 0", name=op.f("ck_messages_b88193d6")),
        sa.ForeignKeyConstraint(["chat_id"], ["chats.id"], name=op.f("fk_messages_chat_id_chats")),
        sa.ForeignKeyConstraint(["sender_id"], ["users.id"], name=op.f("fk_messages_sender_id_users")),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_messages")),
        sa.UniqueConstraint("chat_id", "seq", name=op.f("uq_messages_chat_id")),
        sa.UniqueConstraint("sender_id", "client_message_id", name=op.f("uq_messages_sender_id")),
    )
    op.create_index(op.f("ix_messages_chat_id"), "messages", ["chat_id"], unique=False)
    # Display centers are approximate UI defaults, not verified district boundaries.
    cities = sa.table(
        "cities",
        sa.column("id", sa.Uuid()),
        sa.column("name", sa.String()),
        sa.column("timezone", sa.String()),
        sa.column("latitude", sa.Float()),
        sa.column("longitude", sa.Float()),
        sa.column("active", sa.Boolean()),
    )
    op.bulk_insert(
        cities,
        [
            {
                "id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Алматы",
                "timezone": "Asia/Almaty",
                "latitude": 43.2389,
                "longitude": 76.8897,
                "active": True,
            }
        ],
    )
    districts = sa.table(
        "districts",
        sa.column("id", sa.Uuid()),
        sa.column("city_id", sa.Uuid()),
        sa.column("name", sa.String()),
        sa.column("latitude", sa.Float()),
        sa.column("longitude", sa.Float()),
    )
    op.bulk_insert(
        districts,
        [
            {
                "id": UUID("27560259-9298-5652-9079-2075def87cb6"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Алатауский",
                "latitude": 43.3,
                "longitude": 76.85,
            },
            {
                "id": UUID("41535ab9-95ae-52bb-b954-cd91cd61d6ff"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Алмалинский",
                "latitude": 43.25,
                "longitude": 76.9,
            },
            {
                "id": UUID("13b55b5a-43da-5cbf-80e3-a2c74b7ff707"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Ауэзовский",
                "latitude": 43.23,
                "longitude": 76.84,
            },
            {
                "id": UUID("e4be4b87-6f2d-5528-970c-1f178d88cd94"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Бостандыкский",
                "latitude": 43.2,
                "longitude": 76.9,
            },
            {
                "id": UUID("0e817128-2456-5ae8-b563-7e3ab2443366"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Жетысуский",
                "latitude": 43.3,
                "longitude": 76.93,
            },
            {
                "id": UUID("13379ce2-7ea7-5c02-8e85-6eb0bd60eb73"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Медеуский",
                "latitude": 43.2,
                "longitude": 76.99,
            },
            {
                "id": UUID("6370d514-c7c5-5c74-a8a5-c5ff459a57fb"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Наурызбайский",
                "latitude": 43.19,
                "longitude": 76.78,
            },
            {
                "id": UUID("b0cd13bb-3e40-525f-a40a-99f5438de136"),
                "city_id": UUID("d289f52b-746f-593b-aed5-8916c2c4985b"),
                "name": "Турксибский",
                "latitude": 43.33,
                "longitude": 76.97,
            },
        ],
    )
    # ### end Alembic commands ###


def downgrade() -> None:
    # ### commands auto generated by Alembic - please adjust! ###
    op.drop_index(op.f("ix_messages_chat_id"), table_name="messages")
    op.drop_table("messages")
    op.drop_table("resolutions")
    op.drop_table("consents")
    op.drop_index(op.f("ix_chats_owner_id"), table_name="chats")
    op.drop_index(op.f("ix_chats_claimant_id"), table_name="chats")
    op.drop_table("chats")
    op.drop_table("invitations")
    op.drop_table("community_votes")
    op.drop_index(
        "uq_active_claim", table_name="claims", postgresql_where=sa.text("status IN ('pending','accepted')")
    )
    op.drop_index(op.f("ix_claims_claimant_id"), table_name="claims")
    op.drop_index(op.f("ix_claims_case_id"), table_name="claims")
    op.drop_table("claims")
    op.drop_index(op.f("ix_appeals_user_id"), table_name="appeals")
    op.drop_table("appeals")
    op.drop_index(op.f("ix_thanks_to_user_id"), table_name="thanks")
    op.drop_table("thanks")
    op.drop_table("staff_sessions")
    op.drop_index(op.f("ix_refresh_tokens_session_id"), table_name="refresh_tokens")
    op.drop_table("refresh_tokens")
    op.drop_index(op.f("ix_reauth_proofs_user_id"), table_name="reauth_proofs")
    op.drop_table("reauth_proofs")
    op.drop_index(
        "uq_solve_award",
        table_name="points_ledger",
        postgresql_where=sa.text("entry_kind='award' AND reason='solve'"),
    )
    op.drop_index(
        "uq_helpful_award",
        table_name="points_ledger",
        postgresql_where=sa.text("entry_kind='award' AND reason IN ('helpful_hint','helpful_comment')"),
    )
    op.drop_index(
        "uq_contact_award",
        table_name="points_ledger",
        postgresql_where=sa.text("entry_kind='award' AND reason='contact'"),
    )
    op.drop_index(op.f("ix_points_ledger_user_id"), table_name="points_ledger")
    op.drop_index(op.f("ix_points_ledger_award_id"), table_name="points_ledger")
    op.drop_table("points_ledger")
    op.drop_index(op.f("ix_notifications_recipient_id"), table_name="notifications")
    op.drop_table("notifications")
    op.drop_index(op.f("ix_moderation_actions_target_id"), table_name="moderation_actions")
    op.drop_index(op.f("ix_moderation_actions_affected_user_id"), table_name="moderation_actions")
    op.drop_table("moderation_actions")
    op.drop_index(op.f("ix_hints_helper_id"), table_name="hints")
    op.drop_index(op.f("ix_hints_case_id"), table_name="hints")
    op.drop_table("hints")
    op.drop_index(op.f("ix_device_tokens_user_id"), table_name="device_tokens")
    op.drop_index(op.f("ix_device_tokens_session_id"), table_name="device_tokens")
    op.drop_index(op.f("ix_device_tokens_device_id"), table_name="device_tokens")
    op.drop_table("device_tokens")
    op.drop_table("community_review_tasks")
    op.drop_index(op.f("ix_comments_case_id"), table_name="comments")
    op.drop_table("comments")
    op.drop_table("case_follows")
    op.drop_table("case_contact_closures")
    op.drop_table("case_check_proofs")
    op.drop_table("case_check_attempts")
    op.drop_index(op.f("ix_auth_idempotency_records_expires_at"), table_name="auth_idempotency_records")
    op.drop_table("auth_idempotency_records")
    op.drop_index("ix_auth_challenge_email_purpose", table_name="auth_challenges")
    op.drop_table("auth_challenges")
    op.drop_table("audit_entries")
    op.drop_table("user_badges")
    op.drop_index(op.f("ix_reports_target_id"), table_name="reports")
    op.drop_index(op.f("ix_reports_reporter_id"), table_name="reports")
    op.drop_table("reports")
    op.drop_table("product_idempotency")
    op.drop_index(op.f("ix_outbox_jobs_state"), table_name="outbox_jobs")
    op.drop_index(op.f("ix_outbox_jobs_reference_id"), table_name="outbox_jobs")
    op.drop_index(op.f("ix_outbox_jobs_next_attempt_at"), table_name="outbox_jobs")
    op.drop_index(op.f("ix_outbox_jobs_kind"), table_name="outbox_jobs")
    op.drop_table("outbox_jobs")
    op.drop_table("monthly_titles")
    op.drop_table("deletion_jobs")
    op.drop_index(op.f("ix_cases_owner_user_id"), table_name="cases")
    op.drop_index("ix_case_feed", table_name="cases")
    op.drop_index("idx_cases_public_location", table_name="cases", postgresql_using="gist")
    op.drop_table("cases")
    op.drop_table("blocks")
    op.drop_index(op.f("ix_auth_sessions_user_id"), table_name="auth_sessions")
    op.drop_table("auth_sessions")
    op.drop_index(op.f("ix_users_status"), table_name="users")
    op.drop_table("users")
    op.drop_index(op.f("ix_districts_city_id"), table_name="districts")
    op.drop_table("districts")
    op.drop_table("worker_heartbeats")
    op.drop_index(op.f("ix_rate_limit_buckets_expires_at"), table_name="rate_limit_buckets")
    op.drop_table("rate_limit_buckets")
    op.drop_table("cities")
    # ### end Alembic commands ###
    op.execute("DROP SEQUENCE case_number_seq")
