from datetime import timedelta
from zoneinfo import ZoneInfo
from sqlalchemy import select, delete
from app.db.base import utcnow
from app.modules.auth.models import District
from .models import Claim, CheckProof, Invitation, ProductIdempotency, Ledger, MonthlyTitle
from .services import lock_domain, notify
from .profiles import rank_rows


async def run_maintenance(db):
    await lock_domain(db)
    now = utcnow()
    claims = (await db.scalars(select(Claim).where(Claim.status == "pending", Claim.expires_at <= now))).all()
    for claim in claims:
        claim.status = "expired"
        claim.version += 1
        await notify(
            db,
            claim.claimant_id,
            "claim_expired",
            "Срок отклика истек",
            f"expire:{claim.id}",
            claim.case_id,
            claim.id,
        )
    await db.execute(delete(CheckProof).where(CheckProof.expires_at < now - timedelta(days=1)))
    await db.execute(delete(ProductIdempotency).where(ProductIdempotency.expires_at < now))
    expired = (
        await db.scalars(
            select(Invitation).where(Invitation.expires_at <= now, Invitation.revoked_at.is_(None))
        )
    ).all()
    for row in expired:
        row.revoked_at = now
    current = now.astimezone(ZoneInfo("Asia/Almaty")).strftime("%Y-%m")
    months = list(
        (
            await db.scalars(select(Ledger.ranking_month).where(Ledger.ranking_month < current).distinct())
        ).all()
    )
    previous = (now.astimezone(ZoneInfo("Asia/Almaty")).replace(day=1) - timedelta(days=1)).strftime("%Y-%m")
    if previous not in months:
        months.append(previous)
    districts = (await db.scalars(select(District))).all()
    for month in months:
        for district in districts:
            rows = await rank_rows(db, district.id, month, 1)
            winner = rows[0] if rows else None
            row = await db.get(MonthlyTitle, (month, district.id))
            if not row:
                row = MonthlyTitle(month=month, district_id=district.id)
                db.add(row)
            next_winner = winner["user_id"] if winner else None
            next_score = winner["score"] if winner else 0
            if row.winner_user_id != next_winner or row.score != next_score:
                from app.admin.models import ModerationAction
                from uuid import uuid4

                db.add(
                    ModerationAction(
                        actor_id=None,
                        affected_user_id=next_winner,
                        action="monthly_title_recalculated",
                        target_type="district",
                        target_id=district.id,
                        reason="Перерасчет месячного результата",
                        request_key=str(uuid4()),
                        changes={
                            "month": month,
                            "previous_winner": str(row.winner_user_id) if row.winner_user_id else None,
                            "previous_score": row.score or 0,
                            "winner": str(next_winner) if next_winner else None,
                            "score": next_score,
                        },
                    )
                )
            row.winner_user_id = next_winner
            row.score = next_score
