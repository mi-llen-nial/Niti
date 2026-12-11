"""Commit-scoped change notifications; no content or per-user event history is stored."""

from alembic import op

revision = "0013_realtime_changes"
down_revision = "0012_comment_photos"
branch_labels = None
depends_on = None

TABLES = ("cases", "comments", "comment_reactions", "comment_bookmarks", "case_follows",
          "chats", "messages", "notifications", "users", "auth_sessions", "blocks", "hints")

FUNCTION = r"""
CREATE OR REPLACE FUNCTION niti_change_notify() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE r record; p jsonb; c record;
BEGIN
  IF TG_OP = 'DELETE' THEN r := OLD; ELSE r := NEW; END IF;
  p := jsonb_build_object('table', TG_TABLE_NAME, 'operation', CASE WHEN TG_OP='DELETE' THEN 'remove' ELSE 'upsert' END);
  CASE TG_TABLE_NAME
  WHEN 'cases' THEN
    p := p || jsonb_build_object('id',r.id,'case_id',r.id,'city_id',r.city_id,'owner_id',r.owner_user_id);
    IF TG_OP='UPDATE' AND OLD.city_id IS DISTINCT FROM NEW.city_id THEN
      p := p || jsonb_build_object('previous_city_id',OLD.city_id);
    END IF;
  WHEN 'comments' THEN
    p := p || jsonb_build_object('id',r.id,'case_id',r.case_id);
    IF TG_OP<>'UPDATE' OR OLD.moderation_status IS DISTINCT FROM NEW.moderation_status
       OR OLD.deleted_at IS DISTINCT FROM NEW.deleted_at OR OLD.reply_to_id IS DISTINCT FROM NEW.reply_to_id THEN
      SELECT id,city_id,owner_user_id INTO c FROM cases WHERE id=r.case_id;
      IF FOUND THEN
        PERFORM pg_notify('niti_changes', jsonb_build_object('table','cases','operation','upsert',
          'id',c.id,'case_id',c.id,'city_id',c.city_id,'owner_id',c.owner_user_id)::text);
      END IF;
      IF r.reply_to_id IS NOT NULL THEN
        PERFORM pg_notify('niti_changes', jsonb_build_object('table','comments','operation','upsert',
          'id',r.reply_to_id,'case_id',r.case_id)::text);
      END IF;
      IF TG_OP='UPDATE' AND OLD.reply_to_id IS NOT NULL AND OLD.reply_to_id IS DISTINCT FROM NEW.reply_to_id THEN
        PERFORM pg_notify('niti_changes', jsonb_build_object('table','comments','operation','upsert',
          'id',OLD.reply_to_id,'case_id',OLD.case_id)::text);
      END IF;
    END IF;
  WHEN 'hints' THEN
    -- Hint text/identity remains private. Only the publicly visible count changes.
    IF TG_OP='UPDATE' AND OLD.removed_at IS NOT DISTINCT FROM NEW.removed_at THEN
      RETURN r;
    END IF;
    SELECT id,city_id,owner_user_id INTO c FROM cases WHERE id=r.case_id;
    IF NOT FOUND THEN RETURN r; END IF;
    p := jsonb_build_object('table','cases','operation','upsert',
      'id',c.id,'case_id',c.id,'city_id',c.city_id,'owner_id',c.owner_user_id);
  WHEN 'comment_reactions' THEN
    SELECT case_id INTO c FROM comments WHERE id=r.comment_id;
    p := p || jsonb_build_object('id',r.comment_id,'case_id',c.case_id);
  WHEN 'comment_bookmarks' THEN
    SELECT case_id INTO c FROM comments WHERE id=r.comment_id;
    p := p || jsonb_build_object('id',r.comment_id,'case_id',c.case_id,'users',jsonb_build_array(r.user_id));
  WHEN 'case_follows' THEN
    p := p || jsonb_build_object('id',r.case_id,'case_id',r.case_id,'users',jsonb_build_array(r.user_id));
  WHEN 'messages' THEN
    SELECT owner_id,claimant_id,case_id INTO c FROM chats WHERE id=r.chat_id;
    p := p || jsonb_build_object('id',r.id,'chat_id',r.chat_id,'case_id',c.case_id,'users',jsonb_build_array(c.owner_id,c.claimant_id));
  WHEN 'chats' THEN
    p := p || jsonb_build_object('id',r.id,'chat_id',r.id,'case_id',r.case_id,'users',jsonb_build_array(r.owner_id,r.claimant_id));
    IF TG_OP='UPDATE' AND (OLD.owner_read_seq IS DISTINCT FROM NEW.owner_read_seq OR OLD.claimant_read_seq IS DISTINCT FROM NEW.claimant_read_seq) THEN
      p := p || jsonb_build_object('operation','read');
    END IF;
  WHEN 'notifications' THEN
    p := p || jsonb_build_object('id',r.id,'users',jsonb_build_array(r.recipient_id));
  WHEN 'users' THEN
    p := p || jsonb_build_object('id',r.id,'users',jsonb_build_array(r.id));
    IF TG_OP='UPDATE' AND OLD.status IS DISTINCT FROM NEW.status THEN
      p := p || jsonb_build_object('visibility',true);
    END IF;
  WHEN 'auth_sessions' THEN
    p := p || jsonb_build_object('id',r.id,'users',jsonb_build_array(r.user_id));
  WHEN 'blocks' THEN
    p := p || jsonb_build_object('users',jsonb_build_array(r.blocker_id,r.blocked_id));
  END CASE;
  PERFORM pg_notify('niti_changes', p::text);
  RETURN r;
END $$
"""


def upgrade():
    op.execute(FUNCTION)
    for table in TABLES:
        op.execute(f"CREATE TRIGGER niti_change_insert_delete AFTER INSERT OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION niti_change_notify()")
        op.execute(f"CREATE TRIGGER niti_change_update AFTER UPDATE ON {table} FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*) EXECUTE FUNCTION niti_change_notify()")


def downgrade():
    for table in TABLES:
        op.execute(f"DROP TRIGGER IF EXISTS niti_change_insert_delete ON {table}")
        op.execute(f"DROP TRIGGER IF EXISTS niti_change_update ON {table}")
    op.execute("DROP FUNCTION IF EXISTS niti_change_notify()")
