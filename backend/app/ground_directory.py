"""Customer ground directory (migration 0047, CR-024).

Customers see owner-approved grounds from the database: the owner is APPROVED (ADM-024), an admin has verified the
ground, the owner has it switched on, and it has a priced playing area (organization.cx_live_grounds decides).
Their ids are the database ground UUIDs.

The generated demo catalogue (`demo-<city>-<n>`) is for tests and local demos only. It is on when
PITCHGO_DEMO_CATALOGUE=1, and by default only under APP_ENV=test.

Live grounds need the PostgreSQL booking store (PITCHGO_BOOKING_STORE=postgres): without it there are none.
Session grid for live grounds: the same 90-minute sessions as the demo catalogue (from 06:00, 12:00 and 18:00, four
each), keeping only those inside the ground's opening hours. The 22:30-24:00 session is never offered.
"""
import logging
import os
import uuid

from sqlalchemy import text

from app import booking_store

log = logging.getLogger(__name__)
PERIODS = {'MORNING': 6, 'AFTERNOON': 12, 'EVENING': 18}
_AREA_GROUND: dict[uuid.UUID, dict] = {}  # area id -> {'ground_id', 'organization_id', 'name', 'city'}; never changes
_LAST_REF: dict[str, tuple] = {}  # ground id -> (org, ground, area) from the latest live() call; occupancy only


def demo_enabled() -> bool:
    from app import runtime_profile
    if not runtime_profile.simulators_allowed():  # never fake grounds in a hosted profile (CR-031)
        return False
    default = '1' if os.getenv('APP_ENV', 'local') == 'test' else '0'
    return os.getenv('PITCHGO_DEMO_CATALOGUE', default) == '1'


def is_demo(ground_id: str) -> bool:
    return ground_id in booking_store.GROUNDS


def as_uuid(value) -> uuid.UUID | None:
    try:
        return uuid.UUID(str(value))
    except (TypeError, ValueError):
        return None


def _scalar(sql: str, **params):
    """Run one directory gateway. A database without migration 0047 (function missing, SQLSTATE 42883) gives None,
    so customers still get the demo catalogue there; every other error is raised."""
    from sqlalchemy.exc import DBAPIError
    from app.db import engine
    try:
        with engine().connect() as c:
            return c.execute(text(sql), params).scalar_one()
    except DBAPIError as exc:
        if getattr(exc.orig, 'sqlstate', None) != '42883':
            raise
        log.warning('ground directory unavailable: database is not migrated to 0047_live_grounds')
        return None


def live(city: str | None = None, ground_id: str | None = None) -> list[dict]:
    """Raw live grounds (organization.cx_ground_view), optionally for one city or one ground id."""
    if not booking_store.enabled():
        return []
    g = None
    if ground_id is not None:
        g = as_uuid(ground_id)
        if g is None:
            return []
    rows = _scalar('SELECT organization.cx_live_grounds(:c, :g)', c=city, g=g) or []
    for r in rows:
        _AREA_GROUND[uuid.UUID(r['area_id'])] = dict(ground_id=r['id'], organization_id=r['organization_id'],
                                                     name=r['name'], city=r['city'])
        _LAST_REF[r['id']] = (uuid.UUID(r['organization_id']), uuid.UUID(r['id']), uuid.UUID(r['area_id']))
    return rows


def sessions(opens: int, closes: int) -> dict[str, list[int]]:
    """Session indexes per period inside opening hours [opens, closes) (whole hours, local time)."""
    out = {}
    for name, base in PERIODS.items():
        out[name] = [i for i in range(4)
                     if base * 60 + i * 90 >= opens * 60 and base * 60 + i * 90 + 90 <= min(closes, 24) * 60
                     and base * 60 + i * 90 + 90 < 24 * 60]
    return out


def catalogue_entry(r: dict) -> dict:
    """A live ground in the shape of the demo catalogue entries (ground_catalogue.catalogue)."""
    grid = sessions(r['opens'], r['closes'])
    return dict(id=r['id'], name=r['name'], city=r['city'], area=r.get('location') or '', price_minor=r['price_minor'],
                currency='INR', ball_types=sorted(r.get('ball_types') or []), distance_km=None,
                sample_open_slots=sum(len(v) for v in grid.values()), slots={k: len(v) for k, v in grid.items()},
                opponent_needed=False, session_index=grid, live=True, platform_owned=bool(r.get('platform_owned')),
                formats=r.get('formats') or [], facilities=r.get('facilities') or [], area_name=r.get('area_name'),
                location=r.get('location'))


def ref(ground_id: str, fresh: bool = True) -> tuple[uuid.UUID, uuid.UUID, uuid.UUID] | None:
    """(organization id, ground id, area id) of a bookable ground, or None. Demo ids only while the demo is on.
    fresh=False may answer from the latest live() listing (for occupancy counts); quotes always check again."""
    if is_demo(ground_id):
        if not demo_enabled():
            return None
        d = booking_store.demo_uuid
        return d('org', ground_id), d('ground', ground_id), d('area', ground_id)
    if not fresh and ground_id in _LAST_REF:
        return _LAST_REF[ground_id]
    rows = live(ground_id=ground_id)
    if not rows:
        _LAST_REF.pop(ground_id, None)
        return None
    r = rows[0]
    return uuid.UUID(r['organization_id']), uuid.UUID(r['id']), uuid.UUID(r['area_id'])


def ground_of_area(area_id) -> dict | None:
    """{'ground_id', 'name', 'city', ...} for a booking's area: demo areas, else owner grounds (live or not)."""
    area = as_uuid(area_id)
    if area is None:
        return None
    if area in booking_store.GROUND_BY_AREA:
        return dict(ground_id=booking_store.GROUND_BY_AREA[area], name=None, city=None)
    if area not in _AREA_GROUND and booking_store.enabled():
        for r in _scalar('SELECT organization.cx_area_grounds(CAST(:a AS uuid[]))', a=[str(area)]) or []:
            _AREA_GROUND[uuid.UUID(r['area_id'])] = dict(ground_id=r['ground_id'], organization_id=r['organization_id'],
                                                         name=r['name'], city=r['city'])
    return _AREA_GROUND.get(area)


def ground_info(ground_id: str) -> dict | None:
    """Name and city of an owner ground seen in this process (live list or a booking), even if no longer live."""
    for v in _AREA_GROUND.values():
        if v['ground_id'] == ground_id:
            return v
    return None
