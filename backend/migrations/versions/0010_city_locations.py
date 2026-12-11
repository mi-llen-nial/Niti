"""Add supported city locations without changing existing account or listing IDs."""

from uuid import NAMESPACE_URL, uuid5

from alembic import op
import sqlalchemy as sa

revision = "0010_city_locations"
down_revision = "0009_conversation_indexes"
branch_labels = None
depends_on = None

# City display centers and timezones: GeoNames, CC BY 4.0, geonames.org/{id}.
# A city-wide choice stores the city's own UUID in the district catalog. It is
# a catch-all for a pin without an administrative district, not a district centroid.
CITIES = (
    (1526273, "Астана", 51.18010, 71.44598, "Asia/Almaty"),
    (1518980, "Шымкент", 42.30988, 69.60042, "Asia/Almaty"),
    (1528675, "Бишкек", 42.87000, 74.59000, "Asia/Bishkek"),
)


def upgrade():
    db = op.get_bind()
    for number, name, lat, lon, tz in CITIES:
        db.execute(sa.text("""
            INSERT INTO cities (id, name, latitude, longitude, timezone, active)
            VALUES (:id, :name, :lat, :lon, :tz, true)
            ON CONFLICT (name) DO NOTHING
        """), {"id": uuid5(NAMESPACE_URL, f"https://www.geonames.org/{number}"),
               "name": name, "lat": lat, "lon": lon, "tz": tz})
    db.execute(sa.text("""
        INSERT INTO districts (id, city_id, name, latitude, longitude)
        SELECT id, id, 'Весь город', latitude, longitude FROM cities WHERE active
        ON CONFLICT (city_id, name) DO NOTHING
    """))


def downgrade():
    # The previous schema supports these rows. Users and cases may already reference them.
    pass
