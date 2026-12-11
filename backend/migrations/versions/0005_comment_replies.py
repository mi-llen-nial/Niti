"""Keep the direct parent of a public comment without duplicating its contents."""
from alembic import op
import sqlalchemy as sa

revision = "0005_comment_replies"
down_revision = "0004_case_photos"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("comments", sa.Column("reply_to_id", sa.Uuid(), nullable=True))
    op.create_foreign_key("fk_comments_reply_to_id_comments", "comments", "comments",
                          ["reply_to_id"], ["id"], ondelete="SET NULL")


def downgrade():
    op.drop_constraint("fk_comments_reply_to_id_comments", "comments", type_="foreignkey")
    op.drop_column("comments", "reply_to_id")
