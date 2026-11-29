FROM ghcr.io/astral-sh/uv:0.9.5 AS uv

FROM python:3.12-slim-bookworm

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

COPY --from=uv /uv /uvx /usr/local/bin/

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UV_LINK_MODE=copy

# Install into the image so host UV cache cleanup cannot remove live modules.
RUN uv pip install --system --no-cache "workspace-mcp==2.6.0" \
    && python -c "from key_value.aio.stores.memory import MemoryStore; import core.server"

WORKDIR /app
EXPOSE 8003

ENTRYPOINT ["workspace-mcp"]
CMD ["--transport", "streamable-http", "--tool-tier", "complete"]
