# syntax=docker/dockerfile:1.7
FROM ghcr.io/astral-sh/uv:0.12.16-python3.13-trixie-slim AS builder

ENV UV_LINK_MODE=copy \
    UV_COMPILE_BYTECODE=1 \
    UV_PYTHON_DOWNLOADS=never \
    UV_NO_PROGRESS=1

WORKDIR /app

COPY pyproject.toml uv.lock .python-version ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --frozen --no-dev --no-install-project

COPY web_domains_oracle.py ./

FROM python:3.13-slim-trixie AS runtime

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PATH="/app/.venv/bin:$PATH"

RUN groupadd --system --gid 10002 oracle && \
    useradd --system --uid 10002 --gid oracle --no-create-home --shell /usr/sbin/nologin oracle

WORKDIR /app
COPY --from=builder /app /app

USER oracle:oracle

EXPOSE 8001

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["python", "-c", "import urllib.request, sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8001/health', timeout=3).status == 200 else 1)"]

ENTRYPOINT ["python", "web_domains_oracle.py"]
