FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS builder

# Alpine ships no tang package, so tang and jose are built from their release
# tags.
# renovate: datasource=github-tags depName=latchset/jose
ARG JOSE_VERSION=v16
# renovate: datasource=github-tags depName=latchset/tang
ARG TANG_VERSION=v17

RUN apk add --no-cache \
        build-base \
        git \
        http-parser-dev \
        jansson-dev \
        meson \
        openssl-dev \
        pkgconf \
        zlib-dev

RUN git clone --depth 1 --branch "$JOSE_VERSION" https://github.com/latchset/jose.git /src/jose \
    && meson setup /src/jose/build /src/jose --prefix=/usr/local --buildtype=release \
    && meson install -C /src/jose/build

# tang builds with werror=true. GCC reports a false format-overflow in its test
# code (tests/test-keys.c, v17), so only that warning is not fatal. Drop the
# exception once upstream builds without it.
RUN git clone --depth 1 --branch "$TANG_VERSION" https://github.com/latchset/tang.git /src/tang \
    && meson setup /src/tang/build /src/tang --prefix=/usr/local --buildtype=release \
        -Dc_args=-Wno-error=format-overflow \
    && meson install -C /src/tang/build


FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS base

# apk upgrade pulls Alpine security fixes released after the base image was
# cut; the weekly scheduled CI rebuild relies on it.
RUN apk upgrade --no-cache \
    && apk add --no-cache \
        http-parser \
        jansson \
        libcrypto3 \
        socat \
        su-exec \
        tini \
        zlib \
    && rm -rf /var/cache/apk/* /tmp/*

# Same paths as padhihomelab/tang, so overridden commands and mounted
# entrypoint scripts keep working.
COPY --from=builder /usr/local/bin/jose /usr/local/bin/jose
COPY --from=builder /usr/local/lib/libjose.so.0.0.0 /usr/local/lib/libjose.so.0.0.0
COPY --from=builder /usr/local/libexec/tangd /usr/local/bin/tangd
COPY --from=builder /usr/local/libexec/tangd-keygen /usr/local/bin/tangd-keygen
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint
COPY start-servers.sh /usr/local/bin/start-servers
COPY check-servers.sh /usr/local/bin/check-servers
COPY entrypoint-scripts/ /etc/docker-entrypoint.d/99-extra-scripts/
COPY VERSION /VERSION

RUN ln -s libjose.so.0.0.0 /usr/local/lib/libjose.so.0 \
    && chmod +x /usr/local/bin/docker-entrypoint \
        /usr/local/bin/start-servers \
        /usr/local/bin/check-servers \
        /etc/docker-entrypoint.d/99-extra-scripts/*.sh \
    && mkdir -p /db

ENV ENABLE_IPv4=1
ENV ENABLE_IPv6=0


FROM base AS test

RUN apk add --no-cache bash bats curl jq procps

WORKDIR /app
COPY VERSION /app/
COPY tests/ /app/tests/


FROM base AS lint

RUN apk add --no-cache shellcheck
COPY tests/compat.sh /app/tests/compat.sh
RUN shellcheck --severity=error -s sh \
        /usr/local/bin/docker-entrypoint \
        /usr/local/bin/start-servers \
        /usr/local/bin/check-servers \
        /etc/docker-entrypoint.d/99-extra-scripts/*.sh \
    && shellcheck --severity=warning -s bash /app/tests/compat.sh


# Reference image and clevis client used by the compatibility test only
# (tests/compat.sh); declared here so Renovate keeps their digests current.
FROM padhihomelab/tang:latest@sha256:e635eb43cd23c83dea92baefb03294f5beed82b8a15b48a797bee145d843ffb6 AS padhi-reference


FROM debian:13-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS clevis

RUN apt-get update \
    && apt-get install -y --no-install-recommends clevis curl \
    && rm -rf /var/lib/apt/lists/*


# Kept as the last stage so `docker build .` (no --target) still produces
# the lean prod image, not the test/lint/reference stages above.
FROM base

EXPOSE 8080
VOLUME [ "/db" ]

ENTRYPOINT [ "tini", "/usr/local/bin/docker-entrypoint" ]
CMD [ "start-servers" ]

HEALTHCHECK --start-period=5s --timeout=3s \
    CMD [ "check-servers" ]
