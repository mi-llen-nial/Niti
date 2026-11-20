"""Domain state integrity and public search indexes.

Revision ID: 0002_domain_integrity
Revises: 0001_initial
"""

from alembic import op
import sqlalchemy as sa

revision = "0002_domain_integrity"
down_revision = "0001_initial"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_check_constraint("ck_cases_versions_positive", "cases", "version > 0 AND question_version > 0")
    op.create_check_constraint(
        "ck_chats_sequence_bounds",
        "chats",
        "last_message_seq >= 0 AND owner_read_seq BETWEEN 0 AND last_message_seq AND claimant_read_seq BETWEEN 0 AND last_message_seq",
    )
    op.create_check_constraint(
        "ck_chats_status_version", "chats", "status IN ('open','closed') AND version > 0"
    )
    op.create_check_constraint(
        "ck_claims_check_status", "claims", "check_status IN ('passed','not_configured')"
    )
    op.create_check_constraint(
        "ck_claims_status",
        "claims",
        "status IN ('pending','accepted','rejected','withdrawn','expired','invalidated')",
    )
    op.create_check_constraint(
        "ck_claims_versions_positive", "claims", "version > 0 AND question_version > 0"
    )
    op.create_check_constraint(
        "ck_hints_delivery_version", "hints", "delivery_state IN ('sent','viewed') AND version > 0"
    )
    op.create_check_constraint(
        "ck_ledger_kind_amount", "points_ledger", "entry_kind IN ('award','adjustment') AND amount != 0"
    )
    op.create_check_constraint(
        "ck_ledger_month_format", "points_ledger", "ranking_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'"
    )
    op.create_check_constraint(
        "ck_resolutions_status",
        "resolutions",
        "status IN ('pending_confirmation','confirmed','rejected','cancelled','reversed')",
    )
    op.create_check_constraint(
        "ck_resolutions_verification_version",
        "resolutions",
        "verification_kind IN ('participant_confirmed','author_reported') AND version > 0",
    )
    op.create_index(
        "ix_case_public_fts",
        "cases",
        [sa.text("to_tsvector('russian'::regconfig, story || ' ' || signs || ' ' || place_label)")],
        postgresql_using="gin",
    )
    op.create_index(
        "ix_case_public_trgm",
        "cases",
        [sa.literal_column("(story || ' ' || signs || ' ' || place_label)").label("public_text")],
        postgresql_using="gin",
        postgresql_ops={"public_text": "gin_trgm_ops"},
    )


def downgrade() -> None:
    op.drop_index("ix_case_public_trgm", table_name="cases")
    op.drop_index("ix_case_public_fts", table_name="cases")
    op.drop_constraint("ck_resolutions_verification_version", "resolutions", type_="check")
    op.drop_constraint("ck_resolutions_status", "resolutions", type_="check")
    op.drop_constraint("ck_ledger_month_format", "points_ledger", type_="check")
    op.drop_constraint("ck_ledger_kind_amount", "points_ledger", type_="check")
    op.drop_constraint("ck_hints_delivery_version", "hints", type_="check")
    op.drop_constraint("ck_claims_versions_positive", "claims", type_="check")
    op.drop_constraint("ck_claims_status", "claims", type_="check")
    op.drop_constraint("ck_claims_check_status", "claims", type_="check")
    op.drop_constraint("ck_chats_status_version", "chats", type_="check")
    op.drop_constraint("ck_chats_sequence_bounds", "chats", type_="check")
    op.drop_constraint("ck_cases_versions_positive", "cases", type_="check")
