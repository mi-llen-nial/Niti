"""Cover existing consent contexts and their chronological conversation history."""

from alembic import op

revision = "0009_conversation_indexes"
down_revision = "0008_app_update_policy"
branch_labels = None
depends_on = None


def upgrade():
    op.create_index("ix_chats_pair_created", "chats", ["pair_key", "created_at", "id"])
    op.create_index("ix_messages_chat_created", "messages", ["chat_id", "created_at", "id"])


def downgrade():
    op.drop_index("ix_messages_chat_created", table_name="messages")
    op.drop_index("ix_chats_pair_created", table_name="chats")
