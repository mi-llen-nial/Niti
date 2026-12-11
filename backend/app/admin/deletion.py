"""Account erasure with a separate durable journal of authorized deletion intentions."""

import json
import os
from pathlib import Path
from uuid import uuid4

from sqlalchemy import delete, or_, select, update

from app.core.config import settings
from app.core.security import encrypt, opaque_token, token_hash
from app.db.base import utcnow
from app.modules.auth import models as a
from app.modules.auth.service import consume_reauth, revoke_sessions
from app.modules.product import models as p
from app.modules.product import services as domain
from .models import (
    Appeal,
    AuditEntry,
    CommunityTask,
    CommunityVote,
    DeletionJob,
    ModerationAction,
    Report,
    StaffSession,
)
from .service import case_stop


async def journal_intention(job):
    if settings.deletion_journal_database_url:
        from app.integrations.deletion_journal import record_intention

        await record_intention(job)
        return
    path = Path(settings.deletion_journal_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    record = (
        json.dumps(
            {"user_id": str(job.user_id), "job_id": str(job.id), "requested_at": job.requested_at.isoformat()}
        )
        + "\n"
    )
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.write(fd, record.encode())
        os.fsync(fd)
    finally:
        os.close(fd)


async def start_deletion(db, user, session, proof):
    await domain.lock_domain(db)
    await consume_reauth(db, user, session, proof, "delete_account")
    receipt = opaque_token()
    job = DeletionJob(
        id=uuid4(),
        user_id=user.id,
        receipt_hash=token_hash(receipt),
        requested_at=utcnow(),
        status="pending",
        progress=0,
    )
    db.add(job)
    await db.flush()
    # A restore must also honor an authorized request whose API response was lost.
    await journal_intention(job)
    user.status = "deleting"
    user.password_hash = None
    await revoke_sessions(db, user.id)
    await db.execute(delete(StaffSession).where(StaffSession.user_id == user.id))
    await db.execute(
        update(p.Block)
        .where(p.Block.blocked_id == user.id)
        .values(context_label="Пользователь удален", hide_identity=True)
    )
    await db.execute(
        update(CommunityTask).where(CommunityTask.owner_id == user.id).values(status="closed", excerpt="")
    )
    for case in (await db.scalars(select(p.Case).where(p.Case.owner_user_id == user.id))).all():
        case.moderation_status = "removed"
        case.version += 1
        await case_stop(db, case, "account_deleted")
    for chat in (
        await db.scalars(select(p.Chat).where(or_(p.Chat.owner_id == user.id, p.Chat.claimant_id == user.id)))
    ).all():
        await domain.close_contact(
            db,
            await db.get(p.Case, chat.case_id),
            await db.get(p.Claim, chat.claim_id),
            "account_deleted",
            user.id,
        )
    db.add(
        a.OutboxJob(
            dedupe_key=f"delete_account/{user.id}",
            kind="delete_account",
            reference_id=job.id,
            user_id=user.id,
        )
    )
    return {"receipt": receipt, "status": "pending"}


async def purge_account(db, job):
    await domain.lock_domain(db)
    if job.status == "completed":
        return
    user = await db.get(a.User, job.user_id)
    if user is None:
        return
    await journal_intention(job)
    now = utcnow()
    uid, email = user.id, user.email
    case_ids = list((await db.scalars(select(p.Case.id).where(p.Case.owner_user_id == uid))).all())
    hint_ids = list(
        (
            await db.scalars(
                select(p.Hint.id).where(or_(p.Hint.helper_id == uid, p.Hint.case_id.in_(case_ids)))
            )
        ).all()
    )
    claim_ids = list(
        (
            await db.scalars(
                select(p.Claim.id).where(or_(p.Claim.claimant_id == uid, p.Claim.case_id.in_(case_ids)))
            )
        ).all()
    )
    session_ids = list((await db.scalars(select(a.AuthSession.id).where(a.AuthSession.user_id == uid))).all())
    challenges = list(
        (
            await db.scalars(
                select(a.AuthChallenge).where(
                    or_(
                        a.AuthChallenge.user_id == uid,
                        a.AuthChallenge.email == email if email else a.AuthChallenge.user_id == uid,
                    )
                )
            )
        ).all()
    )
    challenge_ids = [row.id for row in challenges]
    for row in challenges:
        row.email = None
        row.code_hmac = None
        row.status = "invalidated"
    await revoke_sessions(db, uid)
    await db.execute(update(a.AuthSession).where(a.AuthSession.user_id == uid).values(device_label=""))
    await db.execute(delete(p.Block).where(or_(p.Block.blocker_id == uid, p.Block.blocked_id == uid)))
    await db.execute(delete(a.RefreshToken).where(a.RefreshToken.session_id.in_(session_ids)))
    await db.execute(delete(a.ReauthProof).where(a.ReauthProof.user_id == uid))
    await db.execute(delete(a.DeviceToken).where(a.DeviceToken.user_id == uid))
    await db.execute(
        delete(a.AuthIdempotency).where(
            or_(a.AuthIdempotency.user_id == uid, a.AuthIdempotency.session_id.in_(session_ids))
        )
    )
    if email:
        await db.execute(
            delete(a.AuthIdempotency).where(a.AuthIdempotency.actor == token_hash(email + ":login:"))
        )
    await db.execute(
        update(a.OutboxJob)
        .where(or_(a.OutboxJob.user_id == uid, a.OutboxJob.reference_id.in_(challenge_ids)))
        .values(payload_cipher=None)
    )
    erased_comments = select(p.Comment.id).where(or_(p.Comment.author_id == uid, p.Comment.case_id.in_(case_ids)))
    for interaction in (p.CommentReaction, p.CommentBookmark):
        await db.execute(delete(interaction).where(or_(interaction.user_id == uid, interaction.comment_id.in_(erased_comments))))
    await db.execute(delete(p.ProductIdempotency).where(p.ProductIdempotency.actor_id == uid))
    await db.execute(
        delete(p.CheckProof).where(or_(p.CheckProof.user_id == uid, p.CheckProof.case_id.in_(case_ids)))
    )
    await db.execute(
        delete(p.CheckAttempt).where(or_(p.CheckAttempt.user_id == uid, p.CheckAttempt.case_id.in_(case_ids)))
    )
    await db.execute(
        delete(p.Invitation).where(
            or_(p.Invitation.case_id.in_(case_ids), p.Invitation.hint_id.in_(hint_ids))
        )
    )
    for case in (await db.scalars(select(p.Case).where(p.Case.id.in_(case_ids)))).all():
        case.photos = None
        case.photo_count = 0
        case.story = case.signs = case.place_label = case.occurred_label = ""
        case.question = case.answer_hmac = None
        case.latitude = case.longitude = 0.0
        case.public_location = "SRID=4326;POINT(0 0)"
        case.moderation_status = "removed"
    await db.execute(
        update(p.Comment)
        .where(p.Comment.author_id == uid)
        .values(body="", photos=None, photo_count=0, moderation_status="removed", deleted_at=now)
    )
    await db.execute(update(p.Hint).where(p.Hint.id.in_(hint_ids)).values(body=encrypt(""), removed_at=now))
    await db.execute(update(p.Claim).where(p.Claim.id.in_(claim_ids)).values(context=encrypt("")))
    await db.execute(
        update(p.Claim)
        .where(p.Claim.id.in_(claim_ids), p.Claim.status == "pending")
        .values(status="invalidated", invalidation_reason="account_deleted")
    )
    await db.execute(
        update(p.Message).where(p.Message.sender_id == uid).values(body=None, initial_body_hash=None, deleted_at=now)
    )
    await db.execute(
        update(p.Thanks)
        .where(or_(p.Thanks.from_user_id == uid, p.Thanks.to_user_id == uid, p.Thanks.case_id.in_(case_ids)))
        .values(body=encrypt(""), deleted_at=now, publication_consent="revoked", moderation_status="removed")
    )
    await db.execute(
        delete(p.Notification).where(
            or_(p.Notification.recipient_id == uid, p.Notification.case_id.in_(case_ids))
        )
    )
    await db.execute(delete(p.Follow).where(or_(p.Follow.user_id == uid, p.Follow.case_id.in_(case_ids))))
    await db.execute(delete(p.Badge).where(p.Badge.user_id == uid))
    await db.execute(delete(CommunityVote).where(CommunityVote.user_id == uid))
    await db.execute(
        update(CommunityTask).where(CommunityTask.owner_id == uid).values(excerpt="", status="closed")
    )
    for report in (
        await db.scalars(select(Report).where(or_(Report.reporter_id == uid, Report.target_owner_id == uid)))
    ).all():
        report.details_cipher = None
    action_ids = list(
        (
            await db.scalars(
                select(ModerationAction.id).where(
                    or_(ModerationAction.affected_user_id == uid, ModerationAction.actor_id == uid)
                )
            )
        ).all()
    )
    await db.execute(
        update(Appeal)
        .where(or_(Appeal.user_id == uid, Appeal.moderation_action_id.in_(action_ids)))
        .values(body_cipher=None, decision=None)
    )
    await db.execute(
        update(ModerationAction)
        .where(ModerationAction.id.in_(action_ids))
        .values(reason="Данные удалены", changes={})
    )
    await db.execute(update(AuditEntry).where(AuditEntry.actor_id == uid).values(actor_id=None))
    user.email = user.username = None
    user.avatar_image = user.avatar_version = None
    user.password_hash = None
    user.city_id = user.district_id = None
    user.terms_version = None
    user.terms_accepted_at = user.adult_confirmed_at = user.district_changed_at = None
    user.onboarding_completed_at = None
    user.settings = {}
    user.role = "user"
    user.status = "deleted"
    job.status = "completed"
    job.progress = 100
    job.completed_at = now
