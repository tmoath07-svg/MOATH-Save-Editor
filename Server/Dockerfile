FROM python:3.11-slim

ARG INSTALL_UPSTREAM_DEPS=false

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

RUN useradd --create-home --shell /bin/bash appuser \
    && mkdir -p /data/backups /opt/save-garage \
    && chown -R appuser:appuser /data/backups /opt/save-garage /srv

USER appuser

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import os, urllib.request; port = os.getenv('PORT', '8000'); urllib.request.urlopen(f'http://127.0.0.1:{port}/health', timeout=3)" || exit 1

CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000}"]
