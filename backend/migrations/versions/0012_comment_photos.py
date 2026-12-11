"""Store sanitized attachments separately from the lightweight comment representation."""

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

revision = "0012_comment_photos"
down_revision = "0011_comment_interactions"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("comments", sa.Column("photos", postgresql.JSONB(), nullable=True))
    op.add_column("comments", sa.Column("photo_count", sa.Integer(), nullable=False, server_default="0"))


def downgrade():
    op.drop_column("comments", "photo_count")
    op.drop_column("comments", "photos")
