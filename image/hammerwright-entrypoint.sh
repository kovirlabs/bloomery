#!/bin/bash
# Entry point of the Hammerwright image. One image, a few jobs:
#
#   serve     run `engine serve` on 0.0.0.0:4400 (the default)
#   prepare   copy the site source into the working folder, apply
#             migrations, and build when something changed (run once
#             before `serve`, and again after every deploy)
#   health    exit 0 when the server answers on 127.0.0.1:4400
#   anything else is passed to `engine`, e.g. `user create --email ...`
#
# Paths are fixed so every target looks the same:
#   /src                      the site source, read-only (site.toml...)
#   /site                     the working copy: the source plus the output
#                             folder the engine publishes into. The engine
#                             requires its output inside the site folder,
#                             and swaps that folder on a build, so it cannot
#                             be a mount point of its own. Caddy serves
#                             /site/<output>.
#   /var/lib/wrought/media    uploads (set `[media] dir` to this path)
#
# Names kept from before the rename, since every site and Compose file uses
# them (docs/rename-2026-11.md): the media path above, WROUGHT_FORCE_BUILD
# and WROUGHT_HEALTH_PATH, and the command name `wrought-entrypoint` (a link
# to this script in the image).
set -euo pipefail

SITE=/site
SRC=/src
MEDIA=/var/lib/wrought/media

# `[site] output` from site.toml (default `public`).
output_dir() {
    local out
    out=$(sed -n '/^\[site\]/,/^\[/s/^output[[:space:]]*=[[:space:]]*"\(.*\)".*/\1/p' "$1" | head -n 1)
    echo "${out:-public}"
}

case "${1:-serve}" in
serve)
    shift || true
    exec engine serve --site "$SITE" --host 0.0.0.0 --port 4400 "$@"
    ;;
prepare)
    [ -f "$SRC/site.toml" ] || { echo "prepare: no site.toml in the site source ($SRC)" >&2; exit 1; }
    out=$(output_dir "$SRC/site.toml")
    if grep -q '^\[media\]' "$SRC/site.toml" && ! grep -q "^dir[[:space:]]*=[[:space:]]*\"$MEDIA\"" "$SRC/site.toml"; then
        echo "prepare: WARNING: set \`[media] dir = \"$MEDIA\"\` in site.toml;" \
            "uploads kept anywhere else are not on the media volume and are not backed up" >&2
    fi
    # Copy the source over the working copy. The output folder is the
    # engine's; `media/` and `data/` are never deleted, in case a site keeps
    # uploads there despite the warning above.
    changes=$(rsync --archive --delete --itemize-changes \
        --exclude="/$out/" --exclude='/.*.staging/' --exclude='/media/' --exclude='/data/' \
        --exclude='.git/' "$SRC/" "$SITE/")
    engine migrate --site "$SITE"
    if [ -n "$changes" ] || [ ! -f "$SITE/$out/.engine-manifest.json" ] || [ "${WROUGHT_FORCE_BUILD:-0}" = 1 ]; then
        engine build --site "$SITE"
    else
        echo "prepare: site unchanged since the last build, not rebuilding"
    fi
    ;;
health)
    # The engine has no /healthz yet and the image carries no curl, so ask
    # for a page over bash's /dev/tcp. Any answer below 500 means the
    # server is up.
    exec 3<>/dev/tcp/127.0.0.1/4400
    printf 'GET %s HTTP/1.0\r\nHost: localhost\r\n\r\n' "${WROUGHT_HEALTH_PATH:-/}" >&3
    read -r _ status _ <&3
    case "$status" in
    [1-4][0-9][0-9]) exit 0 ;;
    *) echo "health: got status '${status:-none}'" >&2; exit 1 ;;
    esac
    ;;
engine)
    shift
    exec engine "$@"
    ;;
*)
    exec engine "$@"
    ;;
esac
