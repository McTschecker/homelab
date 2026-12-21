"""Selected Wardrowbe reads for Hermes. Never create an application session."""

import os
import secrets
from pathlib import Path
from typing import Annotated, Literal
from uuid import UUID

from fastapi import Depends, FastAPI, Header, HTTPException, Query
from fastapi.responses import FileResponse
from sqlalchemy import text

from app.api.analytics import get_analytics
from app.database import async_session_maker
from app.models.user import User


app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, redirect_slashes=False)
OWNER = UUID(os.environ["HERMES_OWNER_ID"])
KEY = os.environ["HERMES_API_KEY"].encode()
if len(KEY) < 32:
    raise RuntimeError("Missing or short Hermes key")

WEAR_FIELDS = {"id", "name", "type", "primary_color", "wear_count", "last_worn_at"}
ANALYTICS_FIELDS = {
    "wardrobe": {
        "total_items", "items_by_status", "total_outfits", "outfits_this_week",
        "outfits_this_month", "acceptance_rate", "average_rating", "total_wears",
    },
    "color_distribution": {"__all__": {"color", "count", "percentage"}},
    "type_distribution": {"__all__": {"type", "count", "percentage"}},
    "most_worn": {"__all__": WEAR_FIELDS},
    "least_worn": {"__all__": WEAR_FIELDS},
    "never_worn": {"__all__": WEAR_FIELDS},
    "acceptance_trend": {
        "__all__": {"period_start", "total", "accepted", "rejected", "rate"}
    },
}

ITEMS = text("""
    SELECT id, name, type, subtype, colors, primary_color, pattern, material,
           style, formality, season, favorite, needs_wash, wear_count, last_worn_at
    FROM clothing_items
    WHERE user_id = :owner AND NOT is_archived AND status = 'ready'
    ORDER BY id
""")

OUTFITS = text("""
    SELECT o.id, o.name, o.occasion, o.scheduled_for, o.seasons, o.formality,
           o.status, o.source, o.created_at, f.rating, f.comfort_rating,
           f.style_rating, f.actually_worn, f.worn_at,
           ARRAY(
               SELECT i.id FROM outfit_items oi
               JOIN clothing_items i ON i.id = oi.item_id
               WHERE oi.outfit_id = o.id AND i.user_id = o.user_id
                 AND NOT i.is_archived AND i.status = 'ready'
               ORDER BY oi.position, i.id
           ) AS item_ids
    FROM outfits o
    LEFT JOIN user_feedback f ON f.outfit_id = o.id
    WHERE o.user_id = :owner
    ORDER BY o.created_at DESC, o.id
""")


@app.get("/health")
async def health():
    # Compose starts before migrations and the database grants on a new host.
    return {"status": "ok"}


async def reader(x_api_key: Annotated[str, Header()] = ""):
    if not secrets.compare_digest(x_api_key.encode(), KEY):
        raise HTTPException(403)
    async with async_session_maker() as db, db.begin():
        await db.execute(text("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY"))
        await db.execute(text("SET LOCAL statement_timeout = '10s'"))
        allowed = await db.scalar(text("""
            SELECT 1 FROM users u JOIN user_identities i ON i.user_id = u.id
            WHERE u.id = :owner AND u.is_active AND i.provider = 'oidc'
        """), {"owner": OWNER})
        if not allowed:
            raise HTTPException(403)
        yield db


@app.get("/api/v1/items")
async def items(db=Depends(reader)):
    rows = (await db.execute(ITEMS, {"owner": OWNER})).mappings()
    result = [
        {**row, "image_url": f"/api/v1/items/{row['id']}/image",
         "thumbnail_url": f"/api/v1/items/{row['id']}/thumbnail"}
        for row in rows
    ]
    return {"items": result, "total": len(result)}


@app.get("/api/v1/items/{item_id}/{variant}")
async def photo(item_id: UUID, variant: Literal["image", "thumbnail"], db=Depends(reader)):
    row = (await db.execute(text("""
        SELECT image_path, thumbnail_path FROM clothing_items
        WHERE id = :item AND user_id = :owner AND NOT is_archived AND status = 'ready'
    """), {"item": item_id, "owner": OWNER})).first()
    if not row:
        raise HTTPException(404)
    relative = row.thumbnail_path if variant == "thumbnail" else row.image_path
    if not relative:
        raise HTTPException(404)
    root = Path("/data/uploads") / str(OWNER)
    path = Path("/data/uploads") / relative
    if (path.parent != root or path.resolve() != path or not path.is_file()
            or path.suffix.lower() not in {".jpg", ".jpeg", ".png", ".webp"}):
        raise HTTPException(404)
    return FileResponse(path)


@app.get("/api/v1/outfits")
async def outfits(db=Depends(reader)):
    rows = (await db.execute(OUTFITS, {"owner": OWNER})).mappings()
    result = [dict(row) for row in rows]
    return {"outfits": result, "total": len(result)}


@app.get("/api/v1/analytics")
async def analytics(days: Annotated[int, Query(ge=7, le=365)] = 30, db=Depends(reader)):
    # Reuse the installed Wardrowbe calculation. Do not serialize signed image URLs.
    stats = await get_analytics(db=db, current_user=User(id=OWNER), days=days)
    data = stats.model_dump(mode="json", include=ANALYTICS_FIELDS)
    visible = {str(item) for item in await db.scalars(text("""
        SELECT id FROM clothing_items
        WHERE user_id = :owner AND NOT is_archived AND status = 'ready'
    """), {"owner": OWNER})}
    for field in ("most_worn", "least_worn", "never_worn"):
        data[field] = [row for row in data[field] if row["id"] in visible]
    return data
