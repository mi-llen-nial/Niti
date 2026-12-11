"""Release prompts are inactive until an administrator publishes a policy."""

from alembic import op
import sqlalchemy as sa

revision = "0008_app_update_policy"
down_revision = "0007_profile_avatars"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "ios_update_policies",
        sa.Column("channel", sa.String(20), primary_key=True),
        sa.Column("mode", sa.String(10), nullable=False),
        sa.Column("revision", sa.Integer(), nullable=False),
        sa.Column("version", sa.String(17)),
        sa.Column("build", sa.Integer()),
        sa.Column("url", sa.String(150)),
    )


def downgrade():
    op.drop_table("ios_update_policies")
