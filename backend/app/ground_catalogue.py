from datetime import datetime
from zoneinfo import ZoneInfo
from app.master_data import CITIES, City  # noqa: F401  (re-exported for existing imports)
from app import ground_directory as directory
def today(): return datetime.now(ZoneInfo("Asia/Kolkata")).date()
AREAS = ('Sample North','Sample South','Sample Central')

def demo_catalogue(city, day):
    for i in range(12):
        slots = {p: (i+day.toordinal()+j)%5 for j,p in enumerate(('MORNING','AFTERNOON','EVENING'))}
        yield dict(id=f'demo-{CITIES.index(city)}-{i}',name=['Demo Turf Ground','Demo Cricket Arena'][i] if i<2 else f'Demo Ground {i+1}',city=city,area=AREAS[i%3],price_minor=[250000,180000][i] if i<2 else 100000+i*25000,currency='INR',ball_types=['TENNIS','LEATHER'] if i%3==0 else ['TENNIS' if i%3==1 else 'LEATHER'],distance_km=2+i*3,sample_open_slots=sum(slots.values()),slots=slots,opponent_needed=False)  # full-ground bookings only: no open team sides to fill


def catalogue(city, day):
    """Customer catalogue for a city: owner-approved live grounds (0047), then the demo list when it is enabled
    (tests and local demos only; see app.ground_directory)."""
    for r in directory.live(city=city):
        yield directory.catalogue_entry(r)
    if directory.demo_enabled():
        yield from demo_catalogue(city, day)


def ground_by_id(ground_id, day):
    """One catalogue entry by id (raw, with live session indexes), or None."""
    if directory.is_demo(ground_id):
        if not directory.demo_enabled():
            return None
        city = CITIES[int(ground_id.split('-')[1])]
        return next((g for g in demo_catalogue(city, day) if g['id'] == ground_id), None)
    rows = directory.live(ground_id=ground_id)
    return directory.catalogue_entry(rows[0]) if rows else None


def session_indexes(ground, period):
    """Session indexes offered in a period: live grounds keep a fixed grid; demo grounds offer 0..count-1."""
    if 'session_index' in ground:
        return ground['session_index'][period]
    return list(range(ground['slots'][period]))


def public(ground):
    return {k: v for k, v in ground.items() if k != 'session_index'}


def visible_catalogue(city, day, ball=None, ctx=None):
    """Count sessions with at least one available side (simulator memory or the database)."""
    from app import booking_api as booking
    from app import booking_store as store
    from app.user_api import lock

    if booking.enabled() and store.enabled() and ctx is not None:
        rows = list(catalogue(city, day))
        taken = store.PG.occupancy(ctx, [g['id'] for g in rows], day)
        for ground in rows:
            for period in ground['slots']:
                open_count = 0
                for index in session_indexes(ground, period):
                    session_id = f"{ground['id']}:{day}:{period}:{index}"
                    start, end = store.period_of(ground['id'], session_id)
                    open_count += store.bookable(start, end) and store.side_open(taken.get(session_id, []), 'FULL', ball, None)
                ground['slots'][period] = open_count
            ground['sample_open_slots'] = sum(ground['slots'].values())
            ground['opponent_needed'] = ground['opponent_needed'] and bool(ground['sample_open_slots'])
        return [public(g) for g in rows]

    with lock:
        if not booking.enabled():
            return [public(g) for g in catalogue(city, day)]
        booking.expire()
        rows = list(catalogue(city, day))
        occupied = {}
        for hold in booking.holds.values():
            if hold['status'] in ('HELD', 'CONFIRMED'):
                selection = hold['selection']
                occupied.setdefault(selection['session_id'], []).append(selection)
        for ground in rows:
            for period in ground['slots']:
                open_count = 0
                for index in session_indexes(ground, period):
                    session_id = f"{ground['id']}:{day}:{period}:{index}"
                    open_count += not occupied.get(session_id)  # full ground: any live booking takes it
                ground['slots'][period] = open_count
            ground['sample_open_slots'] = sum(ground['slots'].values())
            ground['opponent_needed'] = ground['opponent_needed'] and bool(ground['sample_open_slots'])
        return [public(g) for g in rows]
