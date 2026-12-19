FROM node:26-bookworm-slim@sha256:91800df00693b328158b9ed5ed77eb28d63afdba500fed37789eed57dc17e214 AS lucide-assets

WORKDIR /build

RUN npm install --global pnpm@12.21.0 \
    && test "$(pnpm --version)" = "12.21.0"
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
RUN pnpm install --frozen-lockfile
COPY tools ./tools
RUN pnpm sync-icons

FROM golang:1.27.5-bookworm@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e AS go-toolchain

FROM ubuntu:resolute@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd AS build

COPY --from=go-toolchain /usr/local/go /usr/local/go
ENV PATH="/usr/local/go/bin:${PATH}"

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential ca-certificates libvips-dev=8.18.0-1build1 pkg-config \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
COPY internal ./internal
COPY openapi.yaml ./openapi.yaml
COPY --from=lucide-assets /build/internal/cdn/assets/lucide ./internal/cdn/assets/lucide

ARG APP_VERSION=0.0.0+unknown
ARG APP_REVISION=unknown
ENV APP_VERSION=${APP_VERSION} APP_REVISION=${APP_REVISION}

RUN go test ./... \
    && go vet ./... \
    && CGO_ENABLED=1 go build -trimpath -ldflags="-s -w -X main.softwareVersion=${APP_VERSION} -X main.softwareRevision=${APP_REVISION}" -o /out/icon-cdn ./cmd/icon-cdn \
    && mkdir -p /var/cache/seasonalnet-icon-cdn \
    && chown -R 10001:10001 /var/cache/seasonalnet-icon-cdn

FROM ubuntu:resolute@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd AS runtime-files

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libvips42t64=8.18.0-1build1 python3-minimal \
    && rm -rf /var/lib/apt/lists/*

ENV CDN_CONFIG=/run/config/seasonalnet-icon-cdn.yaml \
    CDN_HOST=0.0.0.0 \
    CDN_PORT=3600 \
    CDN_CACHE_DIR=/var/cache/seasonalnet-icon-cdn

COPY --from=build --chown=0:0 /out/icon-cdn /usr/local/bin/icon-cdn
COPY --from=build --chown=10001:10001 /var/cache/seasonalnet-icon-cdn /var/cache/seasonalnet-icon-cdn

COPY tools/container/assemble-rootfs.py /tmp/assemble-rootfs.py
RUN python3 /tmp/assemble-rootfs.py vips /runtime-root

FROM scratch AS runtime

ARG APP_VERSION=0.0.0+unknown
ARG APP_REVISION=unknown
ENV APP_VERSION=${APP_VERSION} APP_REVISION=${APP_REVISION}
LABEL org.opencontainers.image.version="${APP_VERSION}" org.opencontainers.image.revision="${APP_REVISION}"

COPY --from=runtime-files /runtime-root /
COPY --from=build --chown=0:0 /out/icon-cdn /usr/local/bin/icon-cdn
ENV CDN_CONFIG=/run/config/seasonalnet-icon-cdn.yaml CDN_HOST=0.0.0.0 CDN_PORT=3600 CDN_CACHE_DIR=/var/cache/seasonalnet-icon-cdn
USER 10001:10001
EXPOSE 3600
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["/usr/local/bin/icon-cdn", "healthcheck"]
ENTRYPOINT ["/usr/local/bin/icon-cdn"]
