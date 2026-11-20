"""Optional photographs on lost and found cases."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import JSONB

revision = "0004_case_photos"
down_revision = "0003_password_auth"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("cases", sa.Column("photos", JSONB(), nullable=True))
    op.add_column("cases", sa.Column("photo_count", sa.Integer(), nullable=False, server_default="0"))


def downgrade():
    op.drop_column("cases", "photo_count")
    op.drop_column("cases", "photos")

