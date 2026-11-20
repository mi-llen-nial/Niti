"""Optional password authentication for ordinary accounts.

Revision ID: 0003_password_auth
Revises: 0002_domain_integrity
"""

from alembic import op
import sqlalchemy as sa

revision = "0003_password_auth"
down_revision = "0002_domain_integrity"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("users", sa.Column("password_hash", sa.Text(), nullable=True))


def downgrade() -> None:
    op.drop_column("users", "password_hash")
