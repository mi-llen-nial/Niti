"""Store only decoded and re-encoded photographs. Original metadata never leaves ingestion."""
import base64
import binascii
from io import BytesIO

from PIL import Image, ImageOps
from sqlalchemy import select

from app.core.errors import AppError
from .models import Case

MAX_BYTES = 192 * 1024


def clean_photos(category: str, photos: list[str]) -> list[str]:
    if photos and category != "lost":
        raise AppError(422, "photos_unavailable", "Фото доступны для пропаж и находок.")
    result = []
    for encoded in photos:
        try:
            raw = base64.b64decode(encoded, validate=True)
            if len(raw) > MAX_BYTES:
                raise ValueError()
            with Image.open(BytesIO(raw), formats=["JPEG"]) as source:
                if max(source.size) > 1600:
                    raise ValueError()
                image = ImageOps.exif_transpose(source).convert("RGB")
                image.info.clear()
                output = BytesIO()
                for quality in (83, 68, 48, 32):
                    output.seek(0)
                    output.truncate()
                    image.save(output, format="JPEG", quality=quality)
                    if output.tell() <= MAX_BYTES:
                        break
                else:
                    raise ValueError()
            result.append(base64.b64encode(output.getvalue()).decode("ascii"))
        except (ValueError, OSError, SyntaxError, binascii.Error, Image.DecompressionBombError) as error:
            raise AppError(422, "invalid_photo", "Не удалось прочитать фото. Выберите другой снимок.") from error
    return result


async def case_photos(db, case):
    if not case or not case.photo_count:
        return []
    return (await db.scalar(select(Case.photos).where(Case.id == case.id))) or []

