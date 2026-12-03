# Reaction Studio download server: FastAPI + yt-dlp + ffmpeg + Deno (yt-dlp's YouTube JS runtime).
FROM python:3.15-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy

RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg ca-certificates \
 && rm -rf /var/lib/apt/lists/*

COPY --from=denoland/deno:bin /deno /usr/local/bin/deno
COPY --from=ghcr.io/astral-sh/uv:latest /uv /usr/local/bin/uv

WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
COPY app ./app

RUN useradd --system --uid 10001 --home-dir /app rs \
 && mkdir -p /data \
 && chown rs /data
USER rs

ENV PATH=/app/.venv/bin:$PATH \
    RS_HOST=0.0.0.0 \
    RS_PORT=8787 \
    RS_DATA_DIR=/data
EXPOSE 8787
VOLUME ["/data"]
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8787/v1/health', timeout=3)" || exit 1

CMD ["python", "-m", "app"]
