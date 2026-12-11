"""Store only decoded and re-encoded photographs. Original metadata never leaves ingestion."""

import base64
import binascii
from io import BytesIO

from PIL import Image, ImageOps
from sqlalchemy import select

from app.core.errors import AppError
from .models import Case

MAX_BYTES = 192 * 1024


def clean_photo(encoded: str, *, square: bool = False) -> bytes:
    try:
        if len(encoded) > 4 * ((MAX_BYTES + 2) // 3):
            raise ValueError()
        raw = base64.b64decode(encoded, validate=True)
        if not raw or len(raw) > MAX_BYTES:
            raise ValueError()
        with Image.open(BytesIO(raw), formats=["JPEG"]) as source:
            if max(source.size) > 1600:
                raise ValueError()
            image = ImageOps.exif_transpose(source).convert("RGB")
            if square:
                side = min(512, *image.size)
                image = ImageOps.fit(image, (side, side), method=Image.Resampling.LANCZOS)
            image.info.clear()
            output = BytesIO()
            for quality in (83, 68, 48, 32):
                output.seek(0)
                output.truncate()
                image.save(output, format="JPEG", quality=quality)
                if output.tell() <= MAX_BYTES:
                    return output.getvalue()
            raise ValueError()
    except (ValueError, OSError, SyntaxError, binascii.Error, Image.DecompressionBombError) as error:
        raise AppError(422, "invalid_photo", "Не удалось прочитать фото. Выберите другой снимок.") from error


def clean_photos(photos: list[str], existing: list[str] | None = None) -> list[str]:
    # Reordering a previously sanitized JPEG must not recompress it.
    stored = set(existing or ())
    return [
        encoded if encoded in stored else base64.b64encode(clean_photo(encoded)).decode("ascii")
        for encoded in photos
    ]


def encode_preview(image: Image.Image, tables, *, optimize=False) -> bytes:
    output = BytesIO()
    image.save(output, format="JPEG", qtables=tables, optimize=optimize)
    return output.getvalue()


def thumbnail(encoded: str) -> str:
    raw = base64.b64decode(encoded)
    with Image.open(BytesIO(raw), formats=["JPEG"]) as source:
        if max(source.size) <= 640:
            return encoded
        # Reuse the sanitized source's JPEG tables. Increasing quality here would
        # spend bytes on compression artifacts when the source is already lossy.
        tables = source.quantization
        source.thumbnail((640, 640), Image.Resampling.LANCZOS)
        source.load()
        source.info.clear()
        result = encode_preview(source, tables)
        if len(result) > len(raw):
            # Keep all 640 pixels on the first retry, and allow smaller previews
            # only if a coarser, optimized encoding still exceeds the original.
            tables = {key: [min(255, q + max(1, q // 3)) for q in row] for key, row in tables.items()}
            result = encode_preview(source, tables, optimize=True)
            while len(result) > len(raw):
                if max(source.size) == 1:
                    # A valid baseline JPEG from clean_photo is larger than an optimized 1 px preview.
                    raise AppError(422, "invalid_photo", "Не удалось прочитать фото.")
                smaller = (max(1, source.width // 2), max(1, source.height // 2))
                source.thumbnail(smaller, Image.Resampling.LANCZOS)
                result = encode_preview(source, tables, optimize=True)
        return base64.b64encode(result).decode("ascii")


async def case_photos(db, case):
    if not case or not case.photo_count:
        return []
    return (await db.scalar(select(Case.photos).where(Case.id == case.id))) or []
