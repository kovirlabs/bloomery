#!/usr/bin/env bash
# Build the Hammerwright image from source and save it as an archive that Ansible
# ships to servers (no registry needed).
#
#   scripts/image.sh [path-to-hammerwright-repo]   default: ../hammerwright
#
# Writes:
#   hammerwright:dev                 the tag local `docker compose up` uses
#   hammerwright:<12 hex>            a tag naming this exact build
#   build/hammerwright-<12 hex>.tar  the archive (the last five builds are kept)
#   build/image.yml                  which tag and archive Ansible deploys
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${1:-${HAMMERWRIGHT_SRC:-../hammerwright}}"
FEATURES="${FEATURES:-app}"
[ -f "$SRC/Cargo.toml" ] || { echo "image: no Hammerwright source at $SRC" >&2; exit 1; }

docker build \
    --file image/Dockerfile \
    --build-context ingotyard=image \
    --build-arg "FEATURES=$FEATURES" \
    --tag hammerwright:dev \
    "$SRC"

id=$(docker image inspect --format '{{.Id}}' hammerwright:dev)
short=${id#sha256:}
short=${short:0:12}
tag="hammerwright:$short"
docker tag hammerwright:dev "$tag"

mkdir -p build
archive="build/hammerwright-$short.tar"
if [ ! -f "$archive" ]; then
    docker save --output "$archive.tmp" "$tag"
    mv "$archive.tmp" "$archive"
fi

# Keep the archives of the last five builds: a site pinned to one of them
# can be deployed on a new or rebuilt server.
ls -1t build/hammerwright-*.tar | tail -n +6 | while read -r old; do
    echo "image: deleting the old archive $old"
    rm -f -- "$old"
done

version=$(docker run --rm --entrypoint engine "$tag" --version | awk 'NR==1 {print $NF}')
cat > build/image.yml <<YAML
# Written by scripts/image.sh. The image Ansible deploys.
hammerwright_image_tag: "$tag"
hammerwright_image_archive: "$(pwd)/$archive"
hammerwright_image_built_id: "$id"
hammerwright_version: "$version"
YAML
echo "image: $tag (Hammerwright $version, features: $FEATURES), archive $archive ($(du -h "$archive" | cut -f1))"
