#!/usr/bin/env bash
# Build the Wrought image from source and save it as an archive that Ansible
# ships to servers (no registry needed).
#
#   scripts/image.sh [path-to-wrought-repo]     default: ../wrought
#
# Writes:
#   wrought:dev                 the tag local `docker compose up` uses
#   wrought:<12 hex>            a tag naming this exact build
#   build/wrought-<12 hex>.tar  the archive (the last five builds are kept)
#   build/image.yml             which tag and archive Ansible deploys
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${1:-${WROUGHT_SRC:-../wrought}}"
FEATURES="${FEATURES:-app}"
[ -f "$SRC/Cargo.toml" ] || { echo "image: no Wrought source at $SRC" >&2; exit 1; }

docker build \
    --file image/Dockerfile \
    --build-context bloomery=image \
    --build-arg "FEATURES=$FEATURES" \
    --tag wrought:dev \
    "$SRC"

id=$(docker image inspect --format '{{.Id}}' wrought:dev)
short=${id#sha256:}
short=${short:0:12}
tag="wrought:$short"
docker tag wrought:dev "$tag"

mkdir -p build
archive="build/wrought-$short.tar"
if [ ! -f "$archive" ]; then
    docker save --output "$archive.tmp" "$tag"
    mv "$archive.tmp" "$archive"
fi

# Keep the archives of the last five builds: a site pinned to one of them
# can be deployed on a new or rebuilt server.
ls -1t build/wrought-*.tar | tail -n +6 | while read -r old; do
    echo "image: deleting the old archive $old"
    rm -f -- "$old"
done

version=$(docker run --rm --entrypoint engine "$tag" --version | awk 'NR==1 {print $NF}')
cat > build/image.yml <<YAML
# Written by scripts/image.sh. The image Ansible deploys.
wrought_image_tag: "$tag"
wrought_image_archive: "$(pwd)/$archive"
wrought_image_built_id: "$id"
wrought_version: "$version"
YAML
echo "image: $tag (Wrought $version, features: $FEATURES), archive $archive ($(du -h "$archive" | cut -f1))"
