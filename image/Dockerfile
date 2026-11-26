# syntax=docker/dockerfile:1
# The Wrought engine image, built from the Wrought source tree.
#
# The build context is the Wrought repository, not this folder:
#   docker build -f image/Dockerfile ../wrought -t wrought:dev
# (`make image` does this and records the image ID.) The ignore file next to
# this Dockerfile keeps Wrought's target/ folder out of the context.
#
# FEATURES picks the engine's Cargo features. `app` is the widest preset
# (cms plus forms, jobs, mail and the API), so one image serves every site.
ARG RUST_IMAGE=rust:1-trixie
ARG BASE_IMAGE=debian:trixie-slim

FROM ${RUST_IMAGE} AS build
ARG FEATURES=app
WORKDIR /src
COPY . .
# Cache mounts keep the crate registry and build output between builds; the
# binary is copied out because a cache mount is not part of the layer.
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/target \
    cargo build --release --locked -p engine-cli --features "${FEATURES}" \
    && cp target/release/engine /usr/local/bin/engine

FROM ${BASE_IMAGE}
ARG FEATURES=app
# ca-certificates: TLS to a managed database or an SMTP server. rsync: the
# entry point copies the site source into its working folder.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates rsync \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --user-group --home-dir /nonexistent --shell /usr/sbin/nologin wrought \
    && install -d -o wrought -g wrought /src /site /var/lib/wrought/media
COPY --from=build /usr/local/bin/engine /usr/local/bin/engine
COPY --from=bloomery wrought-entrypoint.sh /usr/local/bin/wrought-entrypoint
LABEL org.opencontainers.image.title="wrought" \
      org.opencontainers.image.source="https://codeberg.org/kovirlabs/wrought" \
      org.opencontainers.image.licenses="MIT OR Apache-2.0" \
      io.bloomery.features="${FEATURES}"
USER wrought
WORKDIR /site
EXPOSE 4400
ENTRYPOINT ["wrought-entrypoint"]
CMD ["serve"]
