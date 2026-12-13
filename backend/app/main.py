import logging, os, uuid
from contextlib import asynccontextmanager
from fastapi import FastAPI, Request, HTTPException
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.middleware.trustedhost import TrustedHostMiddleware
from starlette.middleware.cors import CORSMiddleware

from app.admin_auth_api import router as admin_auth_router
from app.admin_data_api import router as admin_data_router
from app.admin_engagement_api import router as admin_engagement_router
from app.admin_finance_api import router as admin_finance_router
from app.admin_reports_api import router as admin_reports_router
from app.admin_security_api import router as admin_security_router
from app.admin_partner_api import router as admin_partner_router
from app.admin_platform_api import maintenance_response, router as admin_platform_router
from app.finance_documents_api import admin_router as finance_admin_router, user_router as finance_user_router
from app.payments_razorpay import router as razorpay_router
from app.booking_api import router as booking_router
from app.booking_lifecycle import router as lifecycle_router
from app.details_api import router as details_router
from app.customer_reviews_api import router as customer_reviews_router
from app.customer_support_api import router as customer_support_router
from app.grounds_api import router as grounds_router
from app.home_api import router as home_router
from app.owner_api import router as owner_router
from app.user_api import router
from app.whatsapp_webhook import router as whatsapp_webhook_router
from app.whatsapp_api import router as whatsapp_api_router
from app.push_api import router as push_api_router
from app.privacy_api import router as privacy_router, page_router as privacy_page_router

from app import runtime_profile

# Refuses anything but local/test until the hosted profile (Checkpoint 4); also validates hosts/origins.
runtime_profile.startup_check()
@asynccontextmanager
async def lifespan(_app):
    # Sends reserved refunds to Razorpay (test mode, PostgreSQL bookings only); no-op otherwise.
    from app import refund_worker, transactional_push_worker, whatsapp_worker
    refund_worker.start_background()
    # Sends WhatsApp booking confirmations (WHATSAPP_ENABLED=true, PostgreSQL bookings only); no-op otherwise.
    whatsapp_worker.start_background()
    push_stop = transactional_push_worker.start_background()
    try:
        yield
    finally:
        if push_stop is not None:
            push_stop.set()
        whatsapp_worker.stop_background()
        refund_worker.stop_background()


app = FastAPI(lifespan=lifespan, title="pitchGo", version="0.1.0", docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(TrustedHostMiddleware, allowed_hosts=list(runtime_profile.allowed_hosts()))
from app.admin_auth_api import ADMIN_WEB_ORIGINS

app.add_middleware(CORSMiddleware, allow_origins=list(ADMIN_WEB_ORIGINS),
                   allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
                   allow_headers=["Content-Type", "Authorization", "X-PitchGo-Admin-Request"],
                   allow_credentials=True)
log = logging.getLogger("pitchgo")


@app.middleware("http")
async def maintenance_mode(request: Request, call_next):
    # Registered before `security`, so security headers wrap the 503 too. See app/admin_platform_api.py.
    from starlette.concurrency import run_in_threadpool
    blocked = await run_in_threadpool(maintenance_response, request)
    return blocked or await call_next(request)


HEALTH_PATHS = ("/api/v1/health/live", "/api/v1/health/ready")


@app.middleware("http")
async def security(request: Request, call_next):
    rid = str(uuid.uuid4())
    # Hosted profiles serve HTTPS only (CR-031). The platform's own health probe may use plain HTTP.
    https = runtime_profile.https_required()
    if (https and request.url.path not in HEALTH_PATHS
            and not runtime_profile.request_is_https(request.url.scheme, request.headers.get("x-forwarded-proto"))):
        response = JSONResponse(status_code=400, content={"detail": "HTTPS is required"})
    else:
        response = await call_next(request)
    if https:
        response.headers["Strict-Transport-Security"] = "max-age=31536000; includeSubDomains"
    response.headers.update({"X-Request-ID":rid,"X-Content-Type-Options":"nosniff","X-Frame-Options":"DENY","Cache-Control":"no-store","Referrer-Policy":"no-referrer"})
    # Pages may set a narrower policy of their own (the Razorpay sandbox checkout page); default stays 'none'.
    response.headers.setdefault("Content-Security-Policy", "default-src 'none'")
    log.info("request_id=%s status=%s", rid, response.status_code)
    return response
@app.get("/api/v1/health/live")
def live():
    return {"status":"ok"}
_ready_redis = None


@app.get("/api/v1/health/ready")
def ready():
    """Unauthenticated, so it reuses the shared DB pool and one Redis client instead of
    opening new connections per call (which a request flood could use to exhaust them)."""
    global _ready_redis
    try:
        import redis
        from sqlalchemy import text
        from app.db import engine
        with engine().connect() as conn:
            conn.execute(text("SELECT 1"))
        if _ready_redis is None:
            _ready_redis = redis.Redis.from_url(os.environ["REDIS_URL"], socket_connect_timeout=2, socket_timeout=2)
        _ready_redis.ping()
    except Exception:
        raise HTTPException(503, "Dependencies unavailable")
    return {"status":"ready"}

@app.exception_handler(RequestValidationError)
async def validation_error(request: Request, exc: RequestValidationError):
    errors = [
        {key: error[key] for key in ("loc", "msg", "type")}
        for error in exc.errors()
    ]
    return JSONResponse(status_code=422, content={"detail": errors})


app.include_router(router)
app.include_router(home_router)
app.include_router(grounds_router)
app.include_router(details_router)
app.include_router(customer_reviews_router)
app.include_router(customer_support_router)
app.include_router(booking_router)
app.include_router(razorpay_router)

app.include_router(lifecycle_router)
app.include_router(owner_router)
app.include_router(admin_auth_router)
app.include_router(admin_data_router)
app.include_router(admin_partner_router)
app.include_router(admin_platform_router)
app.include_router(admin_engagement_router)
app.include_router(admin_finance_router)
app.include_router(admin_reports_router)
app.include_router(admin_security_router)
app.include_router(finance_admin_router)
app.include_router(finance_user_router)
app.include_router(whatsapp_webhook_router)
app.include_router(whatsapp_api_router)
app.include_router(push_api_router)
app.include_router(privacy_router)
app.include_router(privacy_page_router)
from app.admin_platform_api import public_router as branding_router  # 0048: public app name
app.include_router(branding_router)
