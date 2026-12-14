"""What this API process may do, decided once from APP_ENV (CR-031, security Checkpoint 1).

Every development-only feature asks this module instead of reading APP_ENV itself:

  dev_auth_allowed()     mock identity / dev login launcher, bearer tokens for admin API clients
  simulators_allowed()   simulated booking and owner flows, simulated payment, Razorpay sandbox
  https_required()       HSTS and the HTTPS-only check
  admin_mfa_skipped()    admin sign-in without the TOTP step (demo flag TELLUS_DEMO_ADMIN_NO_MFA)

Profiles:
  local, test   developer machine and automated tests: everything above is allowed
  demo          hosted client demo (CR-032). Starts like a hosted profile (HTTPS only, hosts and
                admin origins required) and allows the simulators, each still behind its own
                TELLUS_DEMO_* flag, so payments stay simulated. Never dev auth.
  staging, production
                hosted, real users: no dev auth, no simulators, HTTPS only.

The API refuses to start under staging/production (startup_check) until Checkpoint 4 opens them;
until then their checks are defence in depth and are tested directly. demo may start (CR-032).
"""
import os
import re

DEV_PROFILES = frozenset({'local', 'test'})
HOSTED_PROFILES = frozenset({'demo', 'staging', 'production'})
PROFILES = DEV_PROFILES | HOSTED_PROFILES

DEFAULT_HOSTS = ('localhost', '127.0.0.1', 'testserver', 'api', '10.0.2.2')
DEFAULT_ADMIN_ORIGINS = ('http://localhost:5173', 'http://localhost:5174')

_HOST = re.compile(r'^(\*\.)?[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$')
_ORIGIN = re.compile(r'^(https?)://[a-z0-9.-]+(:[0-9]{1,5})?$')


class ProfileError(RuntimeError):
    pass


def name() -> str:
    value = os.getenv('APP_ENV', 'local').strip().lower()
    if value not in PROFILES:
        raise ProfileError(f'APP_ENV must be one of {sorted(PROFILES)}')
    return value


def is_dev() -> bool:
    return name() in DEV_PROFILES


def dev_auth_allowed() -> bool:
    return is_dev()


def simulators_allowed() -> bool:
    return is_dev() or name() == 'demo'


def https_required() -> bool:
    return name() in HOSTED_PROFILES


def admin_mfa_skipped() -> bool:
    """Demo convenience: admins sign in with email and password only (TELLUS_DEMO_ADMIN_NO_MFA=1).
    Never under staging/production, whatever the flag says."""
    return simulators_allowed() and os.getenv('TELLUS_DEMO_ADMIN_NO_MFA', '').strip() == '1'


def startup_check() -> None:
    if not is_dev() and name() != 'demo':
        raise RuntimeError('API is restricted to local/test/demo environments until Checkpoint 4')
    allowed_hosts()
    admin_web_origins()


def _items(var: str, default: tuple[str, ...]) -> tuple[str, ...]:
    raw = os.getenv(var, '')
    items = tuple(x.strip().lower().rstrip('/') for x in raw.split(',') if x.strip())
    if items:
        return items
    if is_dev():
        return default
    raise ProfileError(f'{var} must be set when APP_ENV={name()}')


def allowed_hosts() -> tuple[str, ...]:
    hosts = _items('TELLUS_ALLOWED_HOSTS', DEFAULT_HOSTS)
    for h in hosts:
        if h == '*' or not _HOST.fullmatch(h):
            raise ProfileError(f'TELLUS_ALLOWED_HOSTS has an invalid entry: {h!r}')
    return hosts


def admin_web_origins() -> tuple[str, ...]:
    origins = _items('TELLUS_ADMIN_WEB_ORIGINS', DEFAULT_ADMIN_ORIGINS)
    for o in origins:
        m = _ORIGIN.fullmatch(o)
        if not m:
            raise ProfileError(f'TELLUS_ADMIN_WEB_ORIGINS has an invalid entry: {o!r}')
        if https_required() and m.group(1) != 'https':
            raise ProfileError(f'TELLUS_ADMIN_WEB_ORIGINS must use https outside local/test: {o!r}')
    return origins


def request_is_https(scheme: str, forwarded_proto: str | None) -> bool:
    """True when the client reached us over TLS. Hosted platforms terminate TLS at their edge and
    pass X-Forwarded-Proto; the container itself is only reachable through that edge."""
    if scheme == 'https':
        return True
    return (forwarded_proto or '').split(',')[0].strip().lower() == 'https'
