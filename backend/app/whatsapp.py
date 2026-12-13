"""WhatsApp booking confirmation: configuration, message parameters and providers.

The Meta WhatsApp Cloud API sends one approved utility template per confirmed booking
(docs/whatsapp-confirmation-plan.md). app/whatsapp_worker.py drives it; everything the message says
comes from communication.tx_whatsapp_claim() (database/whatsapp_notifications.sql).

Providers return one of four outcomes, matching communication.tx_whatsapp_result():
  ACCEPTED  Meta took the message (message id returned).
  RETRY     provably not sent: no connection was made, or Meta refused for rate limits or availability.
  UNKNOWN   the request may have reached Meta (timeout after sending, 5xx, a reply without an id).
            Never resent automatically: Meta has no idempotency key, so a resend could deliver twice.
  FAILED    Meta rejected it permanently (invalid number, template problem, ...).
An expired or invalid access token raises TokenError so the worker stops and alerts.

WHATSAPP_MODE=simulation never calls Meta. The simulator picks the outcome from the phone number's last
four digits, so tests and demos can exercise every path: 0000 FAILED, 8888 RETRY, 9999 UNKNOWN, anything
else ACCEPTED.
"""
import os
import re
import uuid
from dataclasses import dataclass
from datetime import datetime
from decimal import Decimal, InvalidOperation
from urllib.parse import quote
from zoneinfo import ZoneInfo

import httpx

IST = ZoneInfo('Asia/Kolkata')
GRAPH = 'https://graph.facebook.com'
MODES = ('simulation', 'meta')
# Meta error codes that mean "not sent, try later": rate limits and temporary unavailability.
RETRY_CODES = {4, 80007, 130429, 131016, 131048, 131056}
TOKEN_CODES = {190}
# Booking type shown in the message. pitchGo takes full-ground bookings only (decided 2026-12-03).
BOOKING_TYPES = {'FULL': 'Full Ground', 'TEAM_A': 'Team A', 'TEAM_B': 'Team B', 'A': 'Team A', 'B': 'Team B'}


class ConfigError(RuntimeError):
    pass


class TokenError(RuntimeError):
    """The access token is expired or invalid: stop sending and alert an operator."""


@dataclass(frozen=True)
class Config:
    enabled: bool
    mode: str
    template: str
    language: str
    max_attempts: int
    retry_after_seconds: int
    cost_micros: int
    view_booking_button: bool
    graph_version: str = ''
    phone_number_id: str = ''
    access_token: str = ''


@dataclass(frozen=True)
class SendResult:
    outcome: str
    provider_ref: str | None = None
    error: str | None = None


def _int(name: str, default: int, low: int, high: int) -> int:
    raw = os.getenv(name, '').strip() or str(default)
    try:
        value = int(raw)
    except ValueError:
        raise ConfigError(f'{name} must be a whole number') from None
    if not low <= value <= high:
        raise ConfigError(f'{name} must be between {low} and {high}')
    return value


def config() -> Config:
    mode = (os.getenv('WHATSAPP_MODE') or 'simulation').strip().lower()
    if mode not in MODES:
        raise ConfigError(f'WHATSAPP_MODE must be one of {MODES}')
    try:
        cost = Decimal(os.getenv('WHATSAPP_COST_INR', '').strip() or '0.115')
    except InvalidOperation:
        raise ConfigError('WHATSAPP_COST_INR must be a number of rupees, e.g. 0.115') from None
    if not Decimal(0) <= cost <= Decimal(100):
        raise ConfigError('WHATSAPP_COST_INR must be between 0 and 100')
    template = (os.getenv('WHATSAPP_BOOKING_TEMPLATE') or 'pitchgo_booking_confirmation_v1').strip()
    if not re.fullmatch(r'[a-z0-9_]{1,512}', template):
        raise ConfigError('WHATSAPP_BOOKING_TEMPLATE must use lowercase letters, digits and underscores')
    language = (os.getenv('WHATSAPP_TEMPLATE_LANGUAGE') or 'en').strip()
    if not re.fullmatch(r'[a-z]{2}(_[A-Z]{2})?', language):
        raise ConfigError('WHATSAPP_TEMPLATE_LANGUAGE must look like en or en_US')
    cfg = dict(
        enabled=os.getenv('WHATSAPP_ENABLED', 'false').strip().lower() == 'true',
        mode=mode, template=template, language=language,
        max_attempts=_int('WHATSAPP_MAX_RETRIES', 3, 1, 10),
        retry_after_seconds=_int('WHATSAPP_RETRY_AFTER_SECONDS', 60, 1, 3600),
        cost_micros=int(cost * 1_000_000),
        view_booking_button=os.getenv('WHATSAPP_VIEW_BOOKING_BUTTON', 'false').strip().lower() == 'true',
    )
    if mode == 'meta':
        version = (os.getenv('META_GRAPH_API_VERSION') or '').strip()
        phone_id = (os.getenv('META_WHATSAPP_PHONE_NUMBER_ID') or '').strip()
        token = (os.getenv('META_WHATSAPP_ACCESS_TOKEN') or '').strip()
        if not re.fullmatch(r'v\d+\.\d+', version):
            raise ConfigError('META_GRAPH_API_VERSION must look like v23.0')
        if not phone_id.isdigit():
            raise ConfigError('META_WHATSAPP_PHONE_NUMBER_ID must be the numeric phone number id')
        if not token:
            raise ConfigError('META_WHATSAPP_ACCESS_TOKEN is required in meta mode')
        cfg.update(graph_version=version, phone_number_id=phone_id, access_token=token)
    return Config(**cfg)


# --- Message parameters -----------------------------------------------------------------------

def _clean(value, limit: int) -> str:
    """Meta rejects template parameters with newlines, tabs or more than four spaces in a row."""
    text = re.sub(r'\s+', ' ', str(value or '')).strip()
    return text[:limit].rstrip()


def _when(value) -> datetime:
    if isinstance(value, datetime):
        moment = value
    else:
        moment = datetime.fromisoformat(str(value))
    if moment.tzinfo is None:
        raise ValueError('booking times must carry a time zone')
    return moment.astimezone(IST)


def ist_date(value) -> str:
    moment = _when(value)
    return f'{moment.day} {moment:%B %Y}'


def ist_time(value) -> str:
    moment = _when(value)
    hour = moment.hour % 12 or 12
    return f"{hour}:{moment:%M} {'AM' if moment.hour < 12 else 'PM'}"


def booking_reference(booking_id) -> str:
    # Same reference the app shows on the confirmation screen (app/booking_store.py _hold_view).
    return 'DEMO-' + str(booking_id)


def location_text(locality: str | None, city: str | None) -> str:
    """'Area, City' (decided 2026-12-06). Falls back to whatever part exists."""
    parts = [_clean(p, 80) for p in (locality, city) if _clean(p, 80)]
    return ', '.join(parts) or 'See the pitchGo app'


def directions_query(claim: dict) -> str:
    lat, lng = claim.get('latitude'), claim.get('longitude')
    if lat is not None and lng is not None:
        return f'{float(lat):.6f},{float(lng):.6f}'
    place = ', '.join(p for p in (claim.get('ground_name'), claim.get('locality'), claim.get('city')) if p)
    return quote(_clean(place, 200), safe='')


def parameters(claim: dict) -> dict:
    """Template parameters, in body order {{1}}..{{8}}, from a tx_whatsapp_claim() row."""
    name = _clean(claim.get('display_name'), 60) or 'there'
    return {
        'name': name,
        'reference': booking_reference(claim['booking_id']),
        'ground': _clean(claim.get('ground_name'), 100) or 'Your ground',
        'location': location_text(claim.get('locality'), claim.get('city')),
        'date': ist_date(claim['starts_at']),
        'start': ist_time(claim['starts_at']),
        'end': ist_time(claim['ends_at']),
        'booking_type': BOOKING_TYPES.get(str(claim.get('side') or 'FULL').upper(), 'Full Ground'),
        'directions': directions_query(claim),
    }


def message(cfg: Config, claim: dict) -> dict:
    """Request body for POST /{phone-number-id}/messages."""
    p = parameters(claim)
    body = [p[k] for k in ('name', 'reference', 'ground', 'location', 'date', 'start', 'end', 'booking_type')]
    components = [
        {'type': 'body', 'parameters': [{'type': 'text', 'text': v} for v in body]},
        {'type': 'button', 'sub_type': 'url', 'index': '0', 'parameters': [{'type': 'text', 'text': p['directions']}]},
    ]
    if cfg.view_booking_button:  # needs the View Booking domain (plan question Q3)
        components.append({'type': 'button', 'sub_type': 'url', 'index': '1',
                           'parameters': [{'type': 'text', 'text': p['reference']}]})
    return {
        'messaging_product': 'whatsapp',
        'recipient_type': 'individual',
        'to': str(claim['phone']).lstrip('+'),
        'type': 'template',
        # Echoed back in status callbacks: lets a callback resolve a delivery whose send timed out.
        'biz_opaque_callback_data': str(claim['delivery_id']),
        'template': {'name': cfg.template, 'language': {'code': cfg.language}, 'components': components},
    }


def preview(claim: dict) -> str:
    """The message as the customer reads it (simulation logs and admin previews)."""
    p = parameters(claim)
    return (
        'Booking Confirmed\n\n'
        f"🏏 Hi {p['name']},\n\nYour cricket ground booking is confirmed.\n\n"
        f"Booking ID: {p['reference']}\nGround: {p['ground']}\nLocation: {p['location']}\n"
        f"Date: {p['date']}\nTiming: {p['start']} – {p['end']}\nBooking Type: {p['booking_type']}\n\n"
        'Thank you for choosing pitchGo!'
    )


# --- Providers ----------------------------------------------------------------------------------

def _meta_error(response: httpx.Response) -> tuple[int | None, str]:
    try:
        error = response.json().get('error', {})
    except ValueError:
        return None, f'HTTP {response.status_code}'
    code = error.get('code')
    detail = error.get('error_data', {}).get('details') or error.get('message') or 'rejected'
    return (code if isinstance(code, int) else None), f'{code or response.status_code}: {detail}'[:300]


def send_meta(cfg: Config, body: dict, client: httpx.Client | None = None) -> SendResult:
    url = f'{GRAPH}/{cfg.graph_version}/{cfg.phone_number_id}/messages'
    headers = {'Authorization': f'Bearer {cfg.access_token}'}
    owns = client is None
    client = client or httpx.Client(timeout=httpx.Timeout(15, connect=5))
    try:
        response = client.post(url, json=body, headers=headers)
    except (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout):
        return SendResult('RETRY', error='CONNECT: Meta unreachable')  # nothing left this machine
    except httpx.HTTPError as error:
        return SendResult('UNKNOWN', error=f'TRANSPORT: {type(error).__name__}')
    finally:
        if owns:
            client.close()
    if response.status_code == 200:
        try:
            message_id = response.json()['messages'][0]['id']
        except (ValueError, KeyError, IndexError, TypeError):
            return SendResult('UNKNOWN', error='ACCEPTED_WITHOUT_ID')
        return SendResult('ACCEPTED', provider_ref=str(message_id)[:200])
    code, detail = _meta_error(response)
    if response.status_code == 401 or code in TOKEN_CODES:
        raise TokenError(detail)
    if response.status_code in (429, 503) or code in RETRY_CODES:
        return SendResult('RETRY', error=detail)
    if response.status_code >= 500:
        return SendResult('UNKNOWN', error=detail)
    return SendResult('FAILED', error=detail)


def send_simulated(_cfg: Config, body: dict) -> SendResult:
    suffix = body['to'][-4:]
    if suffix == '0000':
        return SendResult('FAILED', error='131026: Simulated undeliverable number')
    if suffix == '8888':
        return SendResult('RETRY', error='130429: Simulated rate limit')
    if suffix == '9999':
        return SendResult('UNKNOWN', error='TRANSPORT: Simulated timeout after sending')
    return SendResult('ACCEPTED', provider_ref='wamid.SIM.' + uuid.uuid4().hex)


def send(cfg: Config, body: dict) -> SendResult:
    return send_meta(cfg, body) if cfg.mode == 'meta' else send_simulated(cfg, body)
