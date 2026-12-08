# syntax=docker/dockerfile:1.7
# Aonsoku Companion Server.
#   docker build --target lite -t aonsoku-companion:lite .
#   docker build --target full -t aonsoku-companion:full .
ARG BUN_VERSION=1.3.13

FROM oven/bun:${BUN_VERSION}-slim AS deps
WORKDIR /app
COPY package.json bun.lock ./
RUN bun install --frozen-lockfile --production

# Pure Bun runtime: discovery/workflow plugins and external wrappers. The
# yt-dlp plugin downloads and updates its own yt-dlp into /data.
FROM oven/bun:${BUN_VERSION}-slim AS lite
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates gosu tini \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY package.json tsconfig.json ./
COPY src ./src
COPY presets ./presets
COPY plugins ./plugins
COPY scripts ./scripts
COPY docker/entrypoint.sh /usr/local/bin/companion-entrypoint
RUN chmod 0755 /usr/local/bin/companion-entrypoint
ENV DATA_DIR=/data \
    MUSIC_DIR=/music \
    PORT=4545 \
    NODE_ENV=production
VOLUME ["/data"]
EXPOSE 4545
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
  CMD bun -e "fetch('http://127.0.0.1:'+(process.env.PORT||4545)+'/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
ENTRYPOINT ["tini", "--", "companion-entrypoint"]
CMD ["bun", "run", "src/index.ts"]

# Adds ffmpeg (yt-dlp downloads, transcodes) and Python 3 with mutagen (tags).
FROM lite AS full
RUN apt-get update \
  && apt-get install -y --no-install-recommends ffmpeg python3 python3-venv \
  && rm -rf /var/lib/apt/lists/* \
  && python3 -m venv /opt/venv \
  && /opt/venv/bin/pip install --no-cache-dir mutagen
ENV PATH="/opt/venv/bin:${PATH}" \
    PYTHON_BIN=/opt/venv/bin/python
