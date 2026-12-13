FROM python:3.12-slim AS base
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && useradd --uid 10001 --create-home appuser

# Hosted image (CR-031): application code and migrations only. No developer launchers (dev login,
# mock identity), no tests or fixtures. Build with: docker build --target production backend
FROM base AS production
# Pick up Debian security fixes released after the base image was published (Trivy, CR-031).
# pip is removed because the running API never installs packages.
RUN apt-get update && apt-get upgrade -y --no-install-recommends && rm -rf /var/lib/apt/lists/* \
    && python -m pip uninstall -y pip
COPY alembic.ini .
COPY app ./app
COPY migrations ./migrations
COPY database ./database
RUN find /app/database -name 'test_*.py' -delete && rm -f /app/database/conftest.py \
    && find /app -name '__pycache__' -prune -exec rm -rf {} + \
    && chown -R root:root /app && chmod -R a-w /app
ENV APP_ENV=production
USER 10001
CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8000","--no-access-log"]

# Default target: local development, tests and the verify scripts (unchanged behaviour).
FROM base AS local
COPY requirements-dev.txt .
RUN pip install --no-cache-dir -r requirements-dev.txt
COPY . .
USER 10001
CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8000","--no-access-log"]
