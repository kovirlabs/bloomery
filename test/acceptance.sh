#!/usr/bin/env bash
# The acceptance run of multi-site Ingotyard, against the container test
# host (scripts/testhost.sh) with its two sites, alpha and beta.
#
#   test/acceptance.sh                         every check, in order
#   test/acceptance.sh check_two_sites ...     only these
#   make acceptance                            a fresh test host, every
#                                              check, the host removed after
#
# The test host must be up (make testhost-up). Each check prints `ok` or
# `FAIL` with the reason; the exit status is non-zero if any failed. Logs of
# the make runs are in build/acceptance/.
set -uo pipefail
cd "$(dirname "$0")/.."

LOG=build/acceptance
INV=ansible/inventories/testhost/hosts.yml
mkdir -p "$LOG"

# --- Helpers ---------------------------------------------------------------
th() { scripts/testhost.sh ssh "$*"; }

# HTTP status of a path of a site, through the test host's edge.
site_get() {
    curl --silent --insecure --output /dev/null --write-out '%{http_code}' --max-time 10 \
        --resolve "$1.localhost:8443:127.0.0.1" "https://$1.localhost:8443$2"
}
site_page() {
    curl --silent --insecure --max-time 10 \
        --resolve "$1.localhost:8443:127.0.0.1" "https://$1.localhost:8443$2"
}
ARTICLE=/articles/why-wrought-iron-lasts/
# The article's title, without the site name the template appends.
site_title() { site_page "$1" "$ARTICLE" | grep -o '<title>[^<]*' | head -n 1 | sed 's/<title>//; s/ · .*//'; }
# Wait up to 20 s for a site's article title (the engine republishes the
# page after a change).
wait_title() {
    local i
    for i in $(seq 1 20); do
        [ "$(site_title "$1")" = "$2" ] && return 0
        sleep 1
    done
    return 1
}

# Start time of a container of a site (service: wrought or postgres).
started_at() { th "docker inspect --format '{{.State.StartedAt}}' site-$1-$2-1"; }
start_times() { for s in "$@"; do echo "$s $(started_at "$s" wrought) $(started_at "$s" postgres)"; done; }

engine() {
    local site=$1
    shift
    th "docker compose --project-directory /opt/bloomery/sites/$site exec -T wrought engine $*"
}
set_title() { engine "$1" content set --site /site article why-wrought-iron-lasts --set "title='$2'" >/dev/null; }
env_image() { th "sed -n 's/^WROUGHT_IMAGE=//p' /opt/bloomery/sites/$1/.env"; }
restic_count() {
    th ". /etc/bloomery/backup.env && restic snapshots --json --tag '$1'" \
        | python3 -c 'import json, sys; print(len(json.load(sys.stdin) or []))'
}

# make <target> TARGET=testhost ..., output to build/acceptance/<log>.log
run() {
    local log=$1
    shift
    make "$@" TARGET=testhost > "$LOG/$log.log" 2>&1
}
recap_changed() { grep -E '^testhost +:' "$1" | tail -n 1 | sed -n 's/.*changed=\([0-9]*\).*/\1/p'; }

# Set (JSON) or delete (null) a site in the test host's inventory.
inv_site() {
    python3 - "$INV" "$1" "$2" <<'PY'
import json, sys, yaml
path, name, value = sys.argv[1:]
inv = yaml.safe_load(open(path))
sites = inv["all"]["hosts"]["testhost"].setdefault("sites", {})
if value == "null":
    sites.pop(name, None)
else:
    sites[name] = json.loads(value)
with open(path, "w") as f:
    f.write("# Written by scripts/testhost.sh; sites changed by test/acceptance.sh.\n")
    yaml.safe_dump(inv, f, sort_keys=False)
PY
}

ok() { echo "ok   $1"; }
fail() {
    echo "FAIL $1: $2"
    return 1
}

# --- 1. Two sites, each on its own name; a second run changes nothing -------
check_two_sites() {
    run configure configure || fail two_sites "configure failed (see $LOG/configure.log)" || return 1
    [ "$(site_get alpha /)" = 200 ] || fail two_sites "alpha / is not 200" || return 1
    [ "$(site_get beta /)" = 200 ] || fail two_sites "beta / is not 200" || return 1
    # A name no site claims gets neither site's pages (Caddy has no
    # certificate for it, so the handshake fails).
    if site_page gamma / | grep -q '<title>'; then
        fail two_sites "gamma.localhost was answered with a site's page" || return 1
    fi
    # Content for the later checks.
    for s in alpha beta; do
        engine "$s" media add --site /site /site/media-samples/harbour-at-dusk.jpg --alt "'A harbour at dusk'" >/dev/null &&
            engine "$s" content seed --site /site >/dev/null ||
            { fail two_sites "seeding $s failed"; return 1; }
    done
    [ "$(site_get alpha "$ARTICLE")" = 200 ] || fail two_sites "alpha's article is not 200" || return 1
    ok "two_sites: alpha and beta answer on their own names; gamma.localhost gets neither"
}

check_idempotent() {
    run configure-again configure || fail idempotent "configure failed" || return 1
    local changed
    changed=$(recap_changed "$LOG/configure-again.log")
    [ "$changed" = 0 ] || fail idempotent "second configure reported changed=$changed" || return 1
    ok "idempotent: second configure changed=0"
}

# --- 2. Isolation ------------------------------------------------------------
check_isolation() {
    local ip pg_alpha pg_beta engine_beta out
    pg_alpha=$(th "docker inspect --format '{{(index .NetworkSettings.Networks \"site-alpha-db\").IPAddress}}' site-alpha-postgres-1")
    pg_beta=$(th "docker inspect --format '{{(index .NetworkSettings.Networks \"site-beta-db\").IPAddress}}' site-beta-postgres-1")
    engine_beta=$(th "docker inspect --format '{{(index .NetworkSettings.Networks \"site-beta-edge\").IPAddress}}' site-beta-wrought-1")
    [ -n "$pg_alpha" ] && [ -n "$pg_beta" ] && [ -n "$engine_beta" ] ||
        fail isolation "could not read the containers' addresses" || return 1

    ip=$(th "docker exec site-alpha-wrought-1 getent hosts postgres" | awk '{print $1}' | sort -u | tr '\n' ' ')
    [ "$ip" = "$pg_alpha " ] || fail isolation "postgres resolves to '$ip' in alpha, expected $pg_alpha" || return 1
    if th "docker exec site-alpha-wrought-1 getent hosts site-beta" >/dev/null; then
        fail isolation "site-beta resolves from alpha's engine" || return 1
    fi
    for target in "$pg_beta/5432" "$engine_beta/4400"; do
        if th "docker exec site-alpha-wrought-1 timeout 3 bash -c 'echo > /dev/tcp/$target'" 2>/dev/null; then
            fail isolation "alpha's engine reached $target" || return 1
        fi
    done
    for c in site-alpha-wrought-1 site-alpha-postgres-1; do
        out=$(th "docker inspect --format '{{range .Mounts}}{{.Source}} {{end}}' $c")
        case "$out" in *beta*) fail isolation "$c mounts $out" || return 1 ;; esac
    done
    out=$(th "grep -h -E '^(POSTGRES_PASSWORD|ENGINE_SECRET_KEY|ENGINE_SMTP_URL)=.' /opt/bloomery/sites/alpha/.env /opt/bloomery/sites/beta/.env" |
        cut -d= -f2- | sort | uniq -d)
    [ -z "$out" ] || fail isolation "alpha and beta share a secret value" || return 1
    out=$(th "docker exec bloomery-edge ls /srv/www" | tr '\n' ' ')
    [ "$out" = "alpha beta " ] || fail isolation "the edge sees '$out' in /srv/www" || return 1
    # No database files anywhere (a Postgres data folder holds PG_VERSION) and
    # no media folder among the mounted data. (The site source has a
    # migrations/postgres folder, and Alpine an empty /media: neither is data.)
    out=$(th "docker exec bloomery-edge find / \\( -path /proc -o -path /sys \\) -prune -o -name PG_VERSION -print; docker exec bloomery-edge find /srv /data -type d -name media") ||
        fail isolation "could not search the edge's filesystem" || return 1
    [ -z "$out" ] || fail isolation "the edge sees $out" || return 1
    ok "isolation: alpha reaches only its own Postgres; beta's database, engine, files and secrets are out of its reach; the edge sees working copies only"
}

check_limits() {
    local s svc want got
    for spec in alpha:wrought:308 alpha:postgres:460 beta:wrought:410 beta:postgres:614; do
        IFS=: read -r s svc want <<<"$spec"
        got=$(th "docker inspect --format '{{.HostConfig.Memory}}' site-$s-$svc-1")
        [ "$got" = $((want * 1024 * 1024)) ] || fail limits "$s $svc has $got bytes, expected $want MB" || return 1
    done
    ok "limits: alpha 768 MB = 460 + 308, beta 1024 MB = 614 + 410"
}

# --- 3. Upgrade, and rollback of a broken one ----------------------------------
test_image() {
    docker build --quiet --tag "hammerwright:test-$1" "test/images/$1" >/dev/null &&
        docker save --output "build/test-hammerwright-$1.tar" "hammerwright:test-$1"
}
upgrade_to() {
    run "upgrade-$1" upgrade SITE=alpha \
        ANSIBLE_ARGS="-e hammerwright_image_tag=hammerwright:test-$1 -e hammerwright_image_archive=$PWD/build/test-hammerwright-$1.tar"
}

check_upgrade_good() {
    local before after want
    test_image good || fail upgrade_good "could not build the test image" || return 1
    before=$(start_times beta)
    upgrade_to good || fail upgrade_good "upgrade failed (see $LOG/upgrade-good.log)" || return 1
    want=$(th "docker image inspect --format '{{.Id}}' hammerwright:test-good")
    [ "$(env_image alpha)" = "$want" ] || fail upgrade_good "alpha's .env names $(env_image alpha), not $want" || return 1
    [ "$(site_get alpha /)" = 200 ] || fail upgrade_good "alpha is not 200 after the upgrade" || return 1
    after=$(start_times beta)
    [ "$before" = "$after" ] || fail upgrade_good "beta was restarted" || return 1
    ok "upgrade_good: alpha runs the new image; beta was not restarted"
}

check_upgrade_rollback() {
    local before after image title probe codes
    test_image bad || fail upgrade_rollback "could not build the test image" || return 1
    image=$(env_image alpha)
    title=$(site_title alpha)
    before=$(start_times beta)
    probe=$LOG/beta-probe.txt
    : > "$probe"
    (while :; do site_get beta / >> "$probe"; echo >> "$probe"; sleep 1; done) &
    local loop=$!
    upgrade_to bad && { kill "$loop"; fail upgrade_rollback "the upgrade to a broken image succeeded"; return 1; }
    kill "$loop"
    wait "$loop" 2>/dev/null
    grep -q 'rolled back\|is back on' "$LOG/upgrade-bad.log" || fail upgrade_rollback "no rollback in the log" || return 1
    [ "$(env_image alpha)" = "$image" ] || fail upgrade_rollback "alpha's .env names $(env_image alpha), not $image" || return 1
    [ "$(site_get alpha /)" = 200 ] || fail upgrade_rollback "alpha is not 200 after the rollback" || return 1
    [ "$(site_title alpha)" = "$title" ] || fail upgrade_rollback "alpha's title is '$(site_title alpha)', not '$title'" || return 1
    after=$(start_times beta)
    [ "$before" = "$after" ] || fail upgrade_rollback "beta was restarted" || return 1
    codes=$(grep -c . "$probe")
    grep -v '^200$' "$probe" | grep -q . && { fail upgrade_rollback "beta did not answer 200 throughout: $(sort "$probe" | uniq -c | tr '\n' ' ')"; return 1; }
    ok "upgrade_rollback: the broken upgrade failed and alpha is back on its image with its content; beta was not restarted and answered 200 on all $codes probes"
}

# --- 4. Restore ----------------------------------------------------------------
check_restore() {
    local title beta_title before folder
    title=$(site_title alpha)
    beta_title=$(site_title beta)
    [ -n "$title" ] || fail restore "alpha has no article title" || return 1
    th "ls -d /srv/bloomery/sites/alpha/media/*/ >/dev/null 2>&1" ||
        engine alpha media add --site /site /site/media-samples/forge-yard.jpg --alt "'A forge yard'" >/dev/null ||
        fail restore "could not add media to alpha" || return 1
    run backup backup || fail restore "backup failed (see $LOG/backup.log)" || return 1
    set_title alpha "Broken on purpose" || fail restore "could not change alpha's title" || return 1
    folder=$(th "ls -d /srv/bloomery/sites/alpha/media/*/ | head -n 1")
    [ -n "$folder" ] || fail restore "alpha has no media folder to delete" || return 1
    th "rm -r $folder"
    wait_title alpha "Broken on purpose" || fail restore "the title change did not show" || return 1
    before=$(start_times beta)
    run restore restore SITE=alpha CONFIRM=yes || fail restore "restore failed (see $LOG/restore.log)" || return 1
    [ "$(site_title alpha)" = "$title" ] || fail restore "alpha's title is '$(site_title alpha)', not '$title'" || return 1
    th "test -d $folder" || fail restore "$folder was not restored" || return 1
    [ "$(start_times beta)" = "$before" ] || fail restore "beta was restarted" || return 1
    [ "$(site_title beta)" = "$beta_title" ] || fail restore "beta's title changed" || return 1
    ok "restore: alpha's title and media are back; beta untouched"
}

check_restore_from() {
    set_title beta "Written in beta" || fail restore_from "could not change beta's title" || return 1
    wait_title beta "Written in beta" || fail restore_from "the title change did not show" || return 1
    run backup-beta backup SITE=beta || fail restore_from "backup of beta failed" || return 1
    run restore-from restore SITE=alpha FROM=beta CONFIRM=yes || fail restore_from "restore failed (see $LOG/restore-from.log)" || return 1
    [ "$(site_title alpha)" = "Written in beta" ] || fail restore_from "alpha's title is '$(site_title alpha)'" || return 1
    ok "restore_from: beta's snapshot restored into alpha"
}

check_restore_missing() {
    local title
    title=$(site_title alpha)
    run restore-missing restore SITE=alpha FROM=nosuch CONFIRM=yes && { fail restore_missing "restore from a missing site succeeded"; return 1; }
    grep -q 'no snapshot of site nosuch' "$LOG/restore-missing.log" || fail restore_missing "no clear message" || return 1
    [ "$(site_get alpha /)" = 200 ] || fail restore_missing "alpha is not 200" || return 1
    [ "$(site_title alpha)" = "$title" ] || fail restore_missing "alpha's title changed" || return 1
    ok "restore_missing: refused, alpha unchanged"
}

check_rotate() {
    local before old
    before=$(start_times beta)
    old=$(th "sed -n 's/^POSTGRES_PASSWORD=//p' /opt/bloomery/sites/alpha/.env")
    run rotate rotate-secrets SITE=alpha || fail rotate "rotate-secrets failed (see $LOG/rotate.log)" || return 1
    [ "$(th "sed -n 's/^POSTGRES_PASSWORD=//p' /opt/bloomery/sites/alpha/.env")" != "$old" ] ||
        fail rotate "alpha's password did not change" || return 1
    [ "$(site_get alpha /)" = 200 ] || fail rotate "alpha is not 200" || return 1
    [ "$(site_get alpha /admin/)" = 303 ] || fail rotate "alpha's admin (database) does not answer" || return 1
    [ "$(start_times beta)" = "$before" ] || fail rotate "beta was restarted" || return 1
    ok "rotate: alpha has a new database password and answers; beta untouched"
}

# --- 5. A third site -------------------------------------------------------------
check_add_third() {
    local before
    [ -f ansible/secrets/testhost/gamma.sops.yml ] || run secrets-gamma secrets SITE=gamma ||
        fail add_third "make secrets failed" || return 1
    inv_site gamma "{\"domains\": [\"gamma.localhost\"], \"src\": \"$PWD/site\"}"
    before=$(start_times alpha beta)
    run configure-gamma configure || fail add_third "configure failed (see $LOG/configure-gamma.log)" || return 1
    [ "$(site_get gamma /)" = 200 ] || fail add_third "gamma is not 200" || return 1
    [ "$(start_times alpha beta)" = "$before" ] || fail add_third "alpha or beta was restarted" || return 1
    ok "add_third: gamma answers; alpha and beta were not restarted"
}

# --- 6. Removing and purging a site ---------------------------------------------
check_remove() {
    local before n
    inv_site gamma "{\"domains\": [\"gamma.localhost\"], \"src\": \"$PWD/site\", \"state\": \"absent\"}"
    before=$(start_times alpha beta)
    run configure-remove configure || fail remove "configure failed (see $LOG/configure-remove.log)" || return 1
    [ "$(site_get gamma /)" != 200 ] || fail remove "gamma still answers" || return 1
    th "test -d /srv/bloomery/removed/gamma-*/www/public && test -d /srv/bloomery/removed/gamma-*/data/media" ||
        fail remove "gamma's data was not set aside" || return 1
    th "test ! -e /opt/bloomery/sites/gamma && test ! -e /opt/bloomery/edge/sites/gamma.caddy" ||
        fail remove "gamma's config is still there" || return 1
    n=$(restic_count site=gamma,removed)
    [ "$n" = 1 ] || fail remove "$n snapshots tagged site=gamma,removed" || return 1
    [ "$(start_times alpha beta)" = "$before" ] || fail remove "alpha or beta was restarted" || return 1
    [ "$(site_get alpha /)" = 200 ] && [ "$(site_get beta /)" = 200 ] || fail remove "alpha or beta does not answer" || return 1
    run configure-remove-again configure || fail remove "second configure failed" || return 1
    [ "$(recap_changed "$LOG/configure-remove-again.log")" = 0 ] || fail remove "second configure changed something" || return 1
    inv_site gamma "{\"domains\": [\"gamma.localhost\"], \"src\": \"$PWD/site\"}"
    run configure-reuse configure && { inv_site gamma "{\"domains\": [\"gamma.localhost\"], \"src\": \"$PWD/site\", \"state\": \"absent\"}"; fail remove "gamma came back while its data is set aside"; return 1; }
    inv_site gamma "{\"domains\": [\"gamma.localhost\"], \"src\": \"$PWD/site\", \"state\": \"absent\"}"
    grep -q 'purge-site' "$LOG/configure-reuse.log" || fail remove "the refusal does not name purge-site" || return 1
    ok "remove: gamma stopped, its data set aside with a last backup; alpha and beta untouched; a second run changed=0; reusing the name refused"
}

check_purge() {
    run purge-unconfirmed purge-site SITE=gamma && { fail purge "purge without CONFIRM=yes ran"; return 1; }
    run purge purge-site SITE=gamma CONFIRM=yes || fail purge "purge failed (see $LOG/purge.log)" || return 1
    th "ls -d /srv/bloomery/removed/gamma-* 2>/dev/null" | grep -q . && { fail purge "removed/gamma-* still there"; return 1; }
    [ "$(restic_count site=gamma)" = 0 ] || fail purge "gamma's snapshots are still there" || return 1
    inv_site gamma null
    rm -f ansible/secrets/testhost/gamma.sops.yml
    ok "purge: refused without CONFIRM; then gamma's set-aside data and snapshots are gone"
}

check_orphan() {
    th "mkdir -p /opt/bloomery/sites/ghost"
    run configure-orphan configure && { th "rmdir /opt/bloomery/sites/ghost"; fail orphan "configure ran with an unknown site on the server"; return 1; }
    th "rmdir /opt/bloomery/sites/ghost"
    grep -q 'ghost' "$LOG/configure-orphan.log" || fail orphan "the failure does not name ghost" || return 1
    ok "orphan: a site folder the inventory does not list stops configure"
}

check_reboot() {
    local i
    docker restart ingotyard-testhost >/dev/null || fail reboot "could not restart the test host" || return 1
    for i in $(seq 1 120); do
        if [ "$(site_get alpha /)" = 200 ] && [ "$(site_get beta /)" = 200 ]; then
            ok "reboot: alpha and beta answer ${i} s after the restart, nothing run on the host"
            return 0
        fi
        sleep 1
    done
    fail reboot "alpha and beta did not both answer within 120 s"
}

ALL=(check_two_sites check_idempotent check_isolation check_limits check_upgrade_good
    check_upgrade_rollback check_restore check_restore_from check_restore_missing
    check_rotate check_add_third check_remove check_purge check_orphan check_reboot)

main() {
    local failed=0 check
    [ $# -gt 0 ] || set -- "${ALL[@]}"
    for check in "$@"; do
        "$check" || failed=1
    done
    docker image rm --force hammerwright:test-good hammerwright:test-bad >/dev/null 2>&1
    rm -f build/test-hammerwright-*.tar
    [ "$failed" = 0 ] && echo "acceptance: all $# checks ok"
    return "$failed"
}

main "$@"
