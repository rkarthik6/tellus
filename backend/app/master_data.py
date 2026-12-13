"""Reference data shared by the API and the database seed (migration 0014_master_data).

This module is the one place the API reads these lists from. database/master_data.sql
seeds the same values into the master schema, and database/test_master_data.py fails
if the two drift apart.
"""
from typing import Literal, get_args

# States (ISO 3166-2:IN subdivision codes) that host the supported cities.
STATES: dict[str, str] = {
    'KA': 'Karnataka',
    'TG': 'Telangana',
    'TN': 'Tamil Nadu',
}

City = Literal['Bengaluru', 'Chennai', 'Coimbatore', 'Hyderabad', 'Tiruppur']
CITIES: tuple[str, ...] = get_args(City)
CITY_STATE: dict[str, str] = {
    'Bengaluru': 'KA',
    'Chennai': 'TN',
    'Coimbatore': 'TN',
    'Hyderabad': 'TG',
    'Tiruppur': 'TN',
}
DEFAULT_CITY = 'Chennai'

BallType = Literal['TENNIS', 'LEATHER']
BALL_TYPES: dict[str, str] = {'TENNIS': 'Tennis', 'LEATHER': 'Leather'}

MatchFormat = Literal['T10', 'T20', 'ODI', 'TEST']
# code -> (name, overs per side; None = not limited)
MATCH_FORMATS: dict[str, tuple[str, int | None]] = {
    'T10': ('Ten overs', 10),
    'T20': ('Twenty overs', 20),
    'ODI': ('Fifty overs', 50),
    'TEST': ('Multi-day, unlimited overs', None),
}
# The development ground catalogue only schedules limited-overs sessions.
DemoFormat = Literal['T10', 'T20']

# code -> display name
FACILITY_TYPES: dict[str, str] = {
    'PARKING': 'Parking',
    'CHANGING_ROOMS': 'Changing rooms',
    'FLOODLIGHTS': 'Floodlights',
}

# Proposed list; reservation.cancel_paid requires a reason id. Needs business sign-off.
CANCELLATION_REASONS: dict[str, str] = {
    'PLANS_CHANGED': 'Plans changed',
    'WEATHER': 'Bad weather',
    'TEAM_UNAVAILABLE': 'Not enough players',
    'GROUND_UNAVAILABLE': 'Ground unavailable',
    'BOOKED_BY_MISTAKE': 'Booked by mistake',
    'OTHER': 'Other',
}

# Explicit checks rather than assert, so they also run under python -O (CR-031 Bandit review).
if not (set(CITY_STATE) == set(CITIES) and set(CITY_STATE.values()) <= set(STATES)):
    raise RuntimeError('master_data: cities and states are inconsistent')
if not (set(MATCH_FORMATS) == set(get_args(MatchFormat)) and set(get_args(DemoFormat)) <= set(MATCH_FORMATS)):
    raise RuntimeError('master_data: match formats are inconsistent')
if set(BALL_TYPES) != set(get_args(BallType)):
    raise RuntimeError('master_data: ball types are inconsistent')
