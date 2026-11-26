#!/usr/bin/env bash
# Create or rotate the SOPS-encrypted secrets of an environment.
#
#   scripts/secrets.sh new <env>                 the shared file, _shared.sops.yml
#   scripts/secrets.sh new <env> <site>          a site's file, <site>.sops.yml
#   scripts/secrets.sh rotate-db <env> <site>    new database password for a site
#   scripts/secrets.sh edit <env> [site]         open in $EDITOR, decrypted
#   scripts/secrets.sh age-key                   create your age key if you have none
#
# Files live in ansible/secrets/<env>/ and are encrypted to your age key
# (SOPS_AGE_KEY_FILE, default ~/.config/sops/age/keys.txt). Add teammates
# with `sops updatekeys`.
set -euo pipefail
cd "$(dirname "$0")/.."

KEY_FILE="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE="$KEY_FILE"

random() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "${1:-40}"; }

need_key() {
    [ -f "$KEY_FILE" ] || {
        echo "secrets: no age key at $KEY_FILE. Create one with: make age-key" >&2
        exit 1
    }
}

usage() {
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
}

cmd="${1:-}"
env="${2:-}"
site="${3:-}"
if [ -n "$site" ] && ! [[ "$site" =~ ^[a-z][a-z0-9-]{1,30}$ ]]; then
    echo "secrets: \`$site\` is not a valid site name (2-31 lower-case letters, digits, hyphens)" >&2
    exit 2
fi
file="ansible/secrets/$env/${site:-_shared}.sops.yml"

case "$cmd" in
age-key)
    if [ -f "$KEY_FILE" ]; then
        echo "secrets: $KEY_FILE already exists; public key: $(age-keygen -y "$KEY_FILE")"
    else
        mkdir -p "$(dirname "$KEY_FILE")"
        age-keygen -o "$KEY_FILE"
        chmod 600 "$KEY_FILE"
        echo "secrets: wrote $KEY_FILE. Back it up: without it the secrets files cannot be read."
    fi
    ;;
new)
    [ -n "$env" ] || usage
    need_key
    [ ! -e "$file" ] || { echo "secrets: $file exists; use rotate-db or edit" >&2; exit 1; }
    recipient=$(age-keygen -y "$KEY_FILE")
    mkdir -p "ansible/secrets/$env"
    umask 077
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    if [ -n "$site" ]; then
        # Letters and digits only: the database password is part of a URL.
        cat > "$tmp/plain.yml" <<YAML
# Secrets of site \`$site\` in \`$env\`. Edit with: make edit-secrets TARGET=$env SITE=$site
secret_postgres_password: "$(random 40)"
# Encrypts two-factor secrets. Do not change it once people use two-factor.
secret_engine_key: "$(random 64)"
# Outgoing mail, e.g. smtps://user:password@host:465
secret_smtp_url: ""
YAML
    else
        cat > "$tmp/plain.yml" <<YAML
# Secrets shared by the servers of \`$env\`. Edit with: make edit-secrets TARGET=$env
# The key of the restic backup repository. Without it backups cannot be read.
secret_restic_password: "$(random 40)"
# Credentials for a remote restic repository, e.g.
#   AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY, B2_ACCOUNT_ID / B2_ACCOUNT_KEY
secret_restic_env: {}
YAML
    fi
    sops encrypt --age "$recipient" --input-type yaml --output-type yaml "$tmp/plain.yml" > "$file"
    echo "secrets: wrote $file (encrypted to $recipient)"
    ;;
rotate-db)
    [ -n "$site" ] || { echo "usage: secrets.sh rotate-db <env> <site>" >&2; exit 2; }
    [ -f "$file" ] || { echo "secrets: no $file" >&2; exit 1; }
    need_key
    sops set "$file" '["secret_postgres_password"]' "\"$(random 40)\""
    echo "secrets: new database password in $file (apply it with the rotate-secrets playbook)"
    ;;
edit)
    [ -n "$env" ] || usage
    [ -f "$file" ] || { echo "secrets: no $file" >&2; exit 1; }
    need_key
    sops edit "$file"
    ;;
*)
    usage
    ;;
esac
