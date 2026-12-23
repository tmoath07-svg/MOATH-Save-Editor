FROM python:3.11-slim

ARG INSTALL_UPSTREAM_DEPS=false
ARG MOUNT_SAVE_GARAGE=false
ARG SAVE_GARAGE_REF=v1.68.0
ARG SAVE_GARAGE_COMMIT=da8146b590c906e305907dce0ddb3785ef7634c6

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    SAVE_SERVER_ENV=production \
    SAVE_SERVER_BACKUP_DIR=/data/backups \
    PORT=8000

WORKDIR /srv

COPY requirements.txt requirements-save-garage.txt ./
RUN pip install --no-cache-dir -r requirements.txt \
    && if [ "$INSTALL_UPSTREAM_DEPS" = "true" ]; then \
         pip install --no-cache-dir -r requirements-save-garage.txt; \
       fi

COPY app ./app

# Optionally fetch the pinned upstream engine at image-build time. The engine
# is not vendored in this repository; LICENSE/NOTICE/CREDITS stay with it.
RUN if [ "$MOUNT_SAVE_GARAGE" = "true" ]; then \
      apt-get update \
      && apt-get install -y --no-install-recommends git ca-certificates \
      && rm -rf /var/lib/apt/lists/* \
      && git clone --depth 1 --branch "$SAVE_GARAGE_REF" --filter=blob:none --sparse \
           https://github.com/NotHGM/save-garage.git /opt/save-garage \
      && cd /opt/save-garage \
      && git sparse-checkout set --skip-checks engine LICENSE NOTICE CREDITS.md requirements.txt \
      && test "$(git rev-parse HEAD)" = "$SAVE_GARAGE_COMMIT" \
      && test -f LICENSE && test -f NOTICE && test -f CREDITS.md \
      && rm -rf .git; \
    fi

RUN useradd --create-home --shell /bin/bash appuser \
    && mkdir -p /data/backups /opt/save-garage \
    && chown -R appuser:appuser /data/backups /opt/save-garage /srv

USER appuser

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import os, urllib.request; port = os.getenv('PORT', '8000'); urllib.request.urlopen(f'http://127.0.0.1:{port}/health', timeout=3)" || exit 1

CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000}"]
