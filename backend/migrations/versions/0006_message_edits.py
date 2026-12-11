"""Separate chat edit cursors from message order and read receipts."""
from alembic import op
import sqlalchemy as sa

revision = "0006_message_edits"
down_revision = "0005_comment_replies"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("chats", sa.Column("last_edit_seq", sa.Integer(), server_default="0", nullable=False))
    op.add_column("messages", sa.Column("edit_seq", sa.Integer(), server_default="0", nullable=False))
    op.add_column("messages", sa.Column("edited_at", sa.DateTime(timezone=True)))
    op.add_column("messages", sa.Column("initial_body_hash", sa.String(64)))
    op.create_index("ix_messages_chat_edit", "messages", ["chat_id", "edit_seq"],
                    postgresql_where=sa.text("edit_seq > 0"))


def downgrade():
    op.drop_index("ix_messages_chat_edit", table_name="messages")
    op.drop_column("messages", "initial_body_hash")
    op.drop_column("messages", "edited_at")
    op.drop_column("messages", "edit_seq")
    op.drop_column("chats", "last_edit_seq")
