# REX Web for a shared server on Linux: the engine, the page and the server that
# runs one engine for each person's session. It holds no data and no
# credentials: references and resources are mounted read only, and each person
# gives their own Google token. Shared server, in WebUI/README.md, says what it
# needs around it.
#
#   docker build -t rex-web .
#   docker run --rm -p 5173:5173 --tmpfs /tmp:size=8g -v /data/resources:/data/resources:ro \
#     -e REX_WEB_REFERENCE=/data/resources/GRCh38.fa rex-web --allowed-host rex.example.internal --allow /data/resources

ARG SWIFT_IMAGE=swift:6.2-noble

# The engine, with the Swift runtime linked in, so the image needs no Swift.
FROM ${SWIFT_IMAGE} AS engine
RUN apt-get update && apt-get install -y --no-install-recommends libhts-dev libdeflate-dev pkg-config \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Package.swift Package.resolved ./
COPY Sources Sources
COPY Tests Tests
RUN swift build -c release --product rex --static-swift-stdlib \
    && cp "$(swift build -c release --product rex --show-bin-path)/rex" /usr/local/bin/rex

# The page, compiled from its TypeScript.
FROM node:22-bookworm-slim AS web
WORKDIR /web
COPY WebUI/package.json WebUI/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY WebUI/tsconfig.json ./
COPY WebUI/src src
RUN npx tsc

FROM ubuntu:24.04
# htslib, libdeflate and libxml2 for the engine; samtools, bwa and minimap2 for Realign and Export's samtools line.
RUN apt-get update && apt-get install -y --no-install-recommends libhts3t64 libdeflate0 libxml2 ca-certificates samtools bwa minimap2 \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --create-home rex
COPY --from=web /usr/local/bin/node /usr/local/bin/node
COPY --from=engine /usr/local/bin/rex /opt/rex/rex
COPY WebUI/server.mjs /opt/rex/web/server.mjs
COPY WebUI/public /opt/rex/web/public
COPY --from=web /web/build /opt/rex/web/build
USER rex
WORKDIR /home/rex
ENV REX_ENGINE=/opt/rex/rex
EXPOSE 5173
ENTRYPOINT ["node", "/opt/rex/web/server.mjs", "--hosted", "--bind", "0.0.0.0", "--port", "5173"]
