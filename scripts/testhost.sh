#!/usr/bin/env bash
# A throwaway "bare metal" server in a container, for testing the whole
# Ansible run without a spare machine.
#
#   scripts/testhost.sh up      start it and write its inventory and keys
#   scripts/testhost.sh down    remove it and its data
#   scripts/testhost.sh ssh     a shell on it
#
# It listens on localhost only: SSH 2223, HTTP 8080, HTTPS 8443. The SSH
# key, the age key and the inventory live in .testhost/ and
# ansible/inventories/testhost/, its secrets in ansible/secrets/testhost/
# (all git-ignored). The inventory lists two sites, alpha and beta.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=ingotyard-testhost
BASE="${TESTHOST_BASE:-debian:trixie}"
SSH_PORT="${TESTHOST_SSH_PORT:-2223}"
HTTP_PORT="${TESTHOST_HTTP_PORT:-8080}"
HTTPS_PORT="${TESTHOST_HTTPS_PORT:-8443}"
STATE=.testhost
KEY="$STATE/id_ed25519"

case "${1:-}" in
up)
    mkdir -p "$STATE" ansible/inventories/testhost
    [ -f "$KEY" ] || ssh-keygen -q -t ed25519 -N '' -C ingotyard-testhost -f "$KEY"
    [ -f "$STATE/age.agekey" ] || age-keygen -o "$STATE/age.agekey" 2>/dev/null
    docker build --quiet --build-arg "BASE=$BASE" --tag ingotyard-testhost:latest test/testhost >/dev/null
    docker rm --force --volumes "$NAME" >/dev/null 2>&1 || true
    docker volume rm ingotyard-testhost-docker ingotyard-testhost-containerd >/dev/null 2>&1 || true
    # Privileged: it runs systemd and its own Docker Engine. It has its own
    # network namespace, so its firewall rules do not touch this machine.
    # Docker's and containerd's folders are volumes: image layers cannot be
    # unpacked onto the container's own overlay filesystem.
    docker run --detach --name "$NAME" --hostname testhost \
        --privileged --cgroupns=private \
        --tmpfs /run --tmpfs /run/lock --tmpfs /tmp \
        --volume ingotyard-testhost-docker:/var/lib/docker \
        --volume ingotyard-testhost-containerd:/var/lib/containerd \
        --publish "127.0.0.1:$SSH_PORT:22" \
        --publish "127.0.0.1:$HTTP_PORT:80" \
        --publish "127.0.0.1:$HTTPS_PORT:443" \
        ingotyard-testhost:latest >/dev/null
    docker exec -i "$NAME" sh -c 'cat > /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys' < "$KEY.pub"
    for _ in $(seq 1 60); do
        if ssh -q -i "$KEY" -p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=no \
            -o UserKnownHostsFile=/dev/null root@127.0.0.1 true 2>/dev/null; then
            break
        fi
        sleep 1
    done
    cat > ansible/inventories/testhost/hosts.yml <<YAML
# Written by scripts/testhost.sh: the container standing in for a server.
all:
  hosts:
    testhost:
      ansible_host: 127.0.0.1
      ansible_port: $SSH_PORT
      ansible_user: root
      ansible_ssh_private_key_file: "$(pwd)/$KEY"
      # A throwaway host on localhost whose key changes on every \`up\`.
      ansible_ssh_common_args: "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
      runtime: container
      tls_mode: internal
      # *.localhost resolves to this machine, so each site has a name.
      sites:
        alpha:
          domains: [alpha.localhost]
          src: "$(pwd)/site"
        beta:
          domains: [beta.localhost]
          src: "$(pwd)/site"
          memory_mb: 1024
YAML
    echo "testhost: up. SSH 127.0.0.1:$SSH_PORT; sites alpha and beta will be at https://alpha.localhost:$HTTPS_PORT/ and https://beta.localhost:$HTTPS_PORT/"
    ;;
down)
    docker rm --force --volumes "$NAME" >/dev/null 2>&1 || true
    docker volume rm ingotyard-testhost-docker ingotyard-testhost-containerd >/dev/null 2>&1 || true
    rm -f ansible/secrets/testhost/*.sops.yml
    rmdir ansible/secrets/testhost 2>/dev/null || true
    echo "testhost: removed"
    ;;
ssh)
    shift
    exec ssh -i "$KEY" -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR root@127.0.0.1 "$@"
    ;;
*)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
