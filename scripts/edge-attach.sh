#!/usr/bin/env bash
# Attach the edge (the shared Caddy) to every site's `edge` network, then
# reload its configuration.
#
#   scripts/edge-attach.sh
#
# A site's network carries the label io.bloomery.edge=true. Attaching is a
# `docker network connect` on the running container, so no site and not
# Caddy itself is restarted; a reload keeps open connections. Prints one
# line per network it newly attached; safe to repeat.
#
# On servers it is installed as /usr/local/sbin/bloomery-edge-attach, and a
# systemd unit runs it after Docker starts (a recreated Caddy container
# starts with no site networks).
#
# The label, the command and the container (bloomery-edge) keep their names
# from before the rename: existing networks and hosts carry them
# (docs/rename-2026-11.md).
set -euo pipefail

EDGE="${EDGE_CONTAINER:-bloomery-edge}"

# At boot Docker may still be starting the container.
for _ in $(seq 1 60); do
    [ "$(docker inspect --format '{{.State.Running}}' "$EDGE" 2>/dev/null)" = true ] && break
    sleep 1
done
[ "$(docker inspect --format '{{.State.Running}}' "$EDGE" 2>/dev/null)" = true ] || {
    echo "edge-attach: $EDGE is not running" >&2
    exit 1
}

attached=" $(docker inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}} {{end}}' "$EDGE")"
for net in $(docker network ls --quiet --filter label=io.bloomery.edge=true --format '{{.Name}}'); do
    case "$attached" in
    *" $net "*) ;;
    *)
        docker network connect "$net" "$EDGE"
        echo "edge-attach: attached $net"
        ;;
    esac
done

if ! out=$(docker exec "$EDGE" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile 2>&1); then
    echo "$out" >&2
    echo "edge-attach: caddy reload failed" >&2
    exit 1
fi
