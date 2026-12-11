"""Public comment reactions and private bookmarks."""

from alembic import op
import sqlalchemy as sa

revision = "0011_comment_interactions"
down_revision = "0010_city_locations"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "comment_reactions",
        sa.Column(
            "comment_id", sa.Uuid(), sa.ForeignKey("comments.id", ondelete="CASCADE"), primary_key=True
        ),
        sa.Column("user_id", sa.Uuid(), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("reaction", sa.String(7), nullable=False),
        sa.CheckConstraint("reaction IN ('like','dislike')", name="ck_comment_reactions_value"),
    )
    op.create_index("ix_comment_reactions_user_id", "comment_reactions", ["user_id"])
    op.create_table(
        "comment_bookmarks",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("user_id", sa.Uuid(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("comment_id", sa.Uuid(), sa.ForeignKey("comments.id", ondelete="CASCADE"), nullable=False),
        sa.UniqueConstraint("user_id", "comment_id"),
    )
    op.create_index("ix_comment_bookmarks_user_created", "comment_bookmarks", ["user_id", "created_at", "id"])
    op.create_index("ix_comments_reply_created", "comments", ["reply_to_id", "created_at", "id"])


def downgrade():
    op.drop_index("ix_comments_reply_created", table_name="comments")
    op.drop_table("comment_bookmarks")
    op.drop_table("comment_reactions")
