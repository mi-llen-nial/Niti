"""Optional profile avatars for active users."""

from alembic import op
import sqlalchemy as sa

revision = "0007_profile_avatars"
down_revision = "0006_message_edits"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("users", sa.Column("avatar_version", sa.Uuid(), nullable=True))
    op.add_column("users", sa.Column("avatar_image", sa.LargeBinary(), nullable=True))


def downgrade():
    op.drop_column("users", "avatar_image")
    op.drop_column("users", "avatar_version")
