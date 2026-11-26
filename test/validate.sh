#!/usr/bin/env bash
# The inventory checks of `make configure`, against the small inventories in
# test/inventories/: each broken one must stop with its reason, good.yml
# must pass. Runs only the `validate` tag, which never connects to a host.
#
#   test/validate.sh
set -uo pipefail
cd "$(dirname "$0")/.."

# inventory -> a phrase the failure message must contain
declare -A expect=(
    [bad-name.yml]="site name"
    [dup-domain.yml]="same domain"
    [low-memory.yml]="512"
    [bad-mode.yml]="stack"
    [no-secrets.yml]="make secrets"
    [no-domain.yml]="domains"
    [good.yml]=""
)

failed=0
for inv in "${!expect[@]}"; do
    out=$(cd ansible && ansible-playbook -i "../test/inventories/$inv" playbooks/site.yml --tags validate 2>&1)
    rc=$?
    phrase=${expect[$inv]}
    if [ -z "$phrase" ]; then
        if [ "$rc" -eq 0 ]; then
            echo "ok   $inv passes"
        else
            echo "FAIL $inv: expected success, got exit $rc"
            echo "$out" | tail -n 20 | sed 's/^/     /'
            failed=1
        fi
    elif [ "$rc" -ne 0 ] && grep -qF -- "$phrase" <<<"$out"; then
        echo "ok   $inv refused ($phrase)"
    else
        echo "FAIL $inv: expected a failure naming \"$phrase\", got exit $rc"
        echo "$out" | tail -n 20 | sed 's/^/     /'
        failed=1
    fi
done
[ "$failed" -eq 0 ] && echo "validate: all ${#expect[@]} cases ok"
exit "$failed"
