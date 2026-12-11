"""Explicit development fixtures. No tokens, passwords or OTP bypass are created."""

import asyncio
from datetime import timedelta
from uuid import UUID, uuid5

from sqlalchemy import select

from app.core.config import settings
from app.core.security import encrypt, answer_hash
from app.db.base import utcnow
from app.db.session import SessionLocal
from app.modules.auth.models import User, City, District
from app.modules.product.models import (
    Case,
    Hint,
    Claim,
    Consent,
    Resolution,
    Message,
    Thanks,
    Comment,
    Follow,
    Notification,
)
from app.modules.product.services import approximate_point, award, maybe_open_chat, lock_domain, close_contact
from app.modules.product.agreements import finalize_resolution

NAMESPACE = UUID("5b3160c2-aa86-49b4-a398-7b528bf1f641")


def stable(value):
    return uuid5(NAMESPACE, value)


STORIES = [
    (
        "meeting",
        "У кофейни на углу",
        "В субботу утром",
        "Обсуждали любимые книги за соседними столиками. Я торопился и не успел спросить, как продолжить разговор. Если узнаете эту встречу, буду рад отклику.",
    ),
    (
        "old_friends",
        "Летний лагерь",
        "Лето 2004 года",
        "Ищу взрослого друга из нашей смены. Мы вместе готовили сценку к последнему вечеру. Спустя годы хочется узнать, как сложилась жизнь.",
    ),
    (
        "witnesses",
        "У входа в городской парк",
        "Вчера около полудня",
        "Ищу очевидцев столкновения велосипедов у входа в парк. Если вы видели событие и готовы поделиться обстоятельствами, оставьте отклик.",
    ),
    (
        "lost",
        "Рядом со сквером",
        "Вчера вечером",
        "Потерял связку ключей в темном тканевом чехле по пути через сквер. На кольце небольшой деревянный брелок. Буду благодарен за любую информацию.",
    ),
    (
        "meeting",
        "На книжной ярмарке",
        "В прошлое воскресенье",
        "Вы посоветовали сборник рассказов у стенда независимого издательства. Книга оказалась замечательной. Хотелось бы поблагодарить и продолжить беседу.",
    ),
    (
        "old_friends",
        "Школьный двор",
        "Выпуск 2009 года",
        "Собираем встречу взрослых одноклассников. Потеряли связь с другом, который помогал нам готовить школьные концерты. Передайте ему ссылку, если узнаете историю.",
    ),
    (
        "witnesses",
        "Остановка у площади",
        "Позавчера днем",
        "На остановке оставили футляр с музыкальным инструментом. Ищу тех, кто видел, кому его передали. Личные данные владельца публично не нужны.",
    ),
    (
        "lost",
        "Аллея возле парка",
        "Вчера после дождя",
        "Нашел рыжего кота с белыми лапами. Сейчас он в безопасности. Хозяин сможет описать отличительные приметы в приватном отклике.",
    ),
]


async def seed():
    if (
        settings.app_env != "development"
        or not settings.dev_seed_enabled
        or settings.email_provider != "smtp"
    ):
        raise RuntimeError(
            "Seed разрешен только в development с DEV_SEED_ENABLED=true и локальной SMTP-почтой"
        )
    async with SessionLocal() as db:
        await lock_domain(db)
        city = await db.scalar(select(City).where(City.name == "Алматы"))
        if not city:
            raise RuntimeError("Сначала примените миграции со справочниками")
        districts = (
            await db.scalars(select(District).where(District.city_id == city.id, District.id != District.city_id).order_by(District.name))
        ).all()
        if len(districts) != 8:
            raise RuntimeError("Ожидается справочник восьми районов Алматы")
        names = [
            ("anna", "anna@example.com"),
            ("timur", "timur@example.com"),
            ("alina", "alina@example.com"),
            ("daniyar", "daniyar@example.com"),
            ("aigerim", "aigerim@example.com"),
            ("miras", "miras@example.com"),
            ("dina", "dina@example.com"),
            ("serik", "serik@example.com"),
            ("moderator", "moderator@example.com"),
        ]
        users = []
        for index, (name, email) in enumerate(names):
            uid = stable("user:" + name)
            u = await db.get(User, uid)
            if not u:
                if await db.scalar(select(User.id).where(User.email == email)):
                    raise RuntimeError(
                        "Fixture email уже принадлежит другому аккаунту; seed не перезаписывает его"
                    )
                now = utcnow()
                u = User(
                    id=uid,
                    email=email,
                    username=name + "_demo",
                    city_id=city.id,
                    district_id=districts[index % 8].id,
                    status="active",
                    role="admin" if name == "moderator" else "user",
                    onboarding_completed_at=now,
                    adult_confirmed_at=now,
                    terms_accepted_at=now,
                    terms_version=settings.terms_version,
                    is_test=True,
                )
                db.add(u)
            users.append(u)
        await db.flush()
        created = []
        for index in range(32):
            cid = stable("case:" + str(index))
            c = await db.get(Case, cid)
            if c:
                continue
            category, place, occurred, story = STORIES[index % 8]
            d = districts[index % 8]
            lat, lon = approximate_point(d.latitude, d.longitude)
            age = (
                timedelta(days=45 + index)
                if index in (12, 16, 20, 24, 28)
                else timedelta(hours=index * 2 + 1)
            )
            published = utcnow() - age
            question = "Какую книгу мы обсуждали?" if category == "meeting" else None
            c = Case(
                id=cid,
                owner_user_id=users[index % 8].id,
                city_id=city.id,
                district_id=d.id,
                category=category,
                lost_direction=("found" if index % 8 == 7 else "lost") if category == "lost" else None,
                lost_kind=("pet" if index % 8 == 7 else "item") if category == "lost" else None,
                story=story,
                signs="",
                place_label=place,
                occurred_label=occurred,
                latitude=lat,
                longitude=lon,
                public_location=f"SRID=4326;POINT({lon} {lat})",
                question=question,
                answer_hmac=answer_hash(cid, 1, "Лунный сад") if question else None,
                is_anonymous=index % 3 != 1,
                adult_search_confirmed=category in ("meeting", "old_friends"),
                respects_refusal=True,
                created_at=published,
                published_at=published,
                moderation_status="pending_review" if index == 4 else "published",
                lifecycle="closed" if index == 8 else "open",
                is_complex=index in (16, 20),
            )
            if index == 4:
                c.published_at = None
            db.add(c)
            created.append(index)
        await db.flush()
        # A real consistent solved example. Fixed IDs make reruns non-destructive.
        if 0 in created:
            c = await db.get(Case, stable("case:0"))
            helper = users[1]
            claimant = users[2]
            h = Hint(
                id=stable("hint:0"),
                case_id=c.id,
                helper_id=helper.id,
                source="personal",
                body=encrypt("Узнал обстоятельства и передал знакомой ссылку. Она решила откликнуться сама."),
                delivery_state="viewed",
                review_status="helpful",
                viewed_at=utcnow(),
                helpful_at=utcnow(),
                district_id=helper.district_id,
                case_district_id=c.district_id,
                is_local=helper.district_id == c.district_id,
                is_cold=False,
            )
            db.add(h)
            await db.flush()
            await award(db, helper.id, c, "helpful_hint", 20, f"hint:{h.id}", hint=h)
            cl = Claim(
                id=stable("claim:0"),
                case_id=c.id,
                claimant_id=claimant.id,
                status="accepted",
                question_version=1,
                check_status="passed",
                context=encrypt("Помню наш разговор о книге."),
                desired_contact=True,
                attribution_hint_id=h.id,
                expires_at=utcnow() + timedelta(days=7),
            )
            db.add(cl)
            await db.flush()
            db.add_all(
                [
                    Consent(claim_id=cl.id, actor_id=c.owner_user_id, side="owner", status="granted"),
                    Consent(claim_id=cl.id, actor_id=claimant.id, side="claimant", status="granted"),
                ]
            )
            await db.flush()
            chat = await maybe_open_chat(db, c, cl)
            chat.last_message_seq = 2
            chat.owner_read_seq = 2
            chat.claimant_read_seq = 2
            db.add_all(
                [
                    Message(
                        id=stable("message:0"),
                        chat_id=chat.id,
                        sender_id=c.owner_user_id,
                        client_message_id=stable("client-message:0"),
                        seq=1,
                        body=encrypt("Привет! Рад, что ссылка дошла."),
                    ),
                    Message(
                        id=stable("message:1"),
                        chat_id=chat.id,
                        sender_id=claimant.id,
                        client_message_id=stable("client-message:1"),
                        seq=2,
                        body=encrypt("Привет! Я тоже помню эту встречу."),
                    ),
                ]
            )
            r = Resolution(
                id=stable("resolution:0"),
                case_id=c.id,
                outcome="found_contact",
                verification_kind="participant_confirmed",
                claim_id=cl.id,
                decisive_hint_id=h.id,
                status="pending_confirmation",
                owner_confirmed=True,
                participant_confirmed=False,
            )
            db.add(r)
            await db.flush()
            await finalize_resolution(db, c, r)
            db.add(
                Thanks(
                    id=stable("thanks:0"),
                    case_id=c.id,
                    from_user_id=c.owner_user_id,
                    to_user_id=helper.id,
                    body=encrypt("Спасибо, что передали ссылку. Мы смогли снова поговорить."),
                    moderation_status="published",
                    publication_consent="granted",
                )
            )
        if 1 in created:
            c = await db.get(Case, stable("case:1"))
            h = Hint(
                id=stable("hint:1"),
                case_id=c.id,
                helper_id=users[3].id,
                source="elsewhere",
                body=encrypt("Видел похожую историю в группе выпускников. Передам человеку ссылку на дело."),
                district_id=users[3].district_id,
                case_district_id=c.district_id,
                is_local=False,
                is_cold=False,
            )
            db.add(h)
            db.add(
                Comment(
                    id=stable("comment:1"),
                    case_id=c.id,
                    author_id=users[4].id,
                    district_id=users[4].district_id,
                    body="У нашей смены осталась общая фотография. Попробую найти знакомых.",
                )
            )
            db.add(Follow(user_id=users[0].id, case_id=c.id))
        # Independent stable fixtures can be added to an existing development seed.
        for index, responder, state in (
            (2, users[0], "rejected"), (3, users[0], "withdrawn"), (5, users[0], "pending"),
            # Two independent responders ask about the same set of lost keys.
            (3, users[1], "pending"), (3, users[7], "pending"),
        ):
            cid = stable(f"claim:{index}" if responder == users[0] else f"claim:{index}:{responder.id}")
            c = await db.get(Case, stable(f"case:{index}"))
            if c.lifecycle != "open" or await db.get(Claim, cid):
                continue
            if state == "pending" and await db.scalar(
                select(Claim.id).where(
                    Claim.case_id == c.id, Claim.claimant_id == responder.id, Claim.status.in_(("pending", "accepted"))
                )
            ):
                continue
            cl = Claim(
                id=cid,
                case_id=c.id,
                claimant_id=responder.id,
                status=state,
                question_version=c.question_version,
                check_status="not_configured",
                context=encrypt("Помню обстоятельства и готов уточнить детали."),
                desired_contact=True,
                expires_at=utcnow() + timedelta(days=7),
                version=1 if state == "pending" else 2,
            )
            db.add(cl)
            await db.flush()
            db.add_all(
                [
                    Consent(claim_id=cl.id, actor_id=c.owner_user_id, side="owner", status="unknown"),
                    Consent(claim_id=cl.id, actor_id=responder.id, side="claimant", status="granted"),
                ]
            )
            await db.flush()
            if state != "pending":
                await close_contact(
                    db, c, cl, state, responder.id if state == "withdrawn" else c.owner_user_id
                )
        if not await db.get(Hint, stable("hint:2")):
            c = await db.get(Case, stable("case:2"))
            db.add(
                Hint(
                    id=stable("hint:2"),
                    case_id=c.id,
                    helper_id=users[0].id,
                    source="nearby",
                    body=encrypt("Вспомнил похожее событие, но оказалось, что это был другой день."),
                    delivery_state="viewed",
                    review_status="not_helpful",
                    viewed_at=utcnow(),
                    version=2,
                    district_id=users[0].district_id,
                    case_district_id=c.district_id,
                    is_local=users[0].district_id == c.district_id,
                    is_cold=False,
                )
            )
        # Two listings, opposite roles, one conversation in the development inbox.
        for index, responder, message in (
            (6, users[7], "Футляр передали на остановке."),
            (7, users[6], "У кота белые передние лапы."),
        ):
            listing = await db.get(Case, stable(f"case:{index}"))
            if listing.lifecycle != "open" or await db.scalar(select(Claim.id).where(Claim.case_id == listing.id)):
                continue
            claim = Claim(
                id=stable(f"conversation-claim:{index}"), case_id=listing.id,
                claimant_id=responder.id, status="accepted", check_status="not_configured",
                question_version=listing.question_version, desired_contact=True,
                context=encrypt(message), expires_at=utcnow() + timedelta(days=7),
            )
            db.add(claim)
            await db.flush()
            db.add_all([
                Consent(claim_id=claim.id, actor_id=listing.owner_user_id, side="owner", status="granted"),
                Consent(claim_id=claim.id, actor_id=responder.id, side="claimant", status="granted"),
            ])
            await db.flush()
            context = await maybe_open_chat(db, listing, claim)
            context.last_message_seq = 1
            db.add(Message(
                id=stable(f"conversation-message:{index}"), chat_id=context.id, sender_id=responder.id,
                client_message_id=stable(f"conversation-client:{index}"),
                seq=1, body=encrypt(message),
            ))
            await db.flush()
        hint_notice_id = stable("notification:hint:2")
        if not await db.get(Notification, hint_notice_id):
            db.add(Notification(
                id=hint_notice_id, recipient_id=users[2].id, type="hint",
                title="Новая подсказка", source_event="seed:hint:2",
                case_id=stable("case:2"), entity_id=stable("hint:2"),
            ))
        for recipient, key in [(users[0], "announcement"), (users[1], "announcement:timur")]:
            notice_id = stable("notification:" + key)
            if not await db.get(Notification, notice_id):
                db.add(Notification(
                    id=notice_id, recipient_id=recipient.id, type="announcement",
                    title="Проверка уведомлений", source_event="seed:" + key,
                ))
        await db.commit()
        print(
            f"Development fixtures: {len(created)} новых дел, 9 аккаунтов. Вход через обычный email-код в Mailpit."
        )
        print("anna@example.com · timur@example.com · alina@example.com · moderator@example.com")


if __name__ == "__main__":
    asyncio.run(seed())
