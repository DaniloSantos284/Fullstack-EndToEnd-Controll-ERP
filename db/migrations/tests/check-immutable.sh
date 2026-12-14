#!/bin/sh
# Usage: sh db/migrations/tests/check-immutable.sh BASE_REF
# Compare with an appropriate trusted PR/push base (commit or tree). Newly
# introduced SQL is allowed; every direct SQL artifact in that base is immutable.
set -eu
[ "$#" -eq 1 ] || {
    echo 'Usage: check-immutable.sh BASE_REF' >&2
    exit 2
}
base=$(git rev-parse --verify --end-of-options "$1^{tree}" 2>/dev/null) || {
    echo 'Immutable migration check requires an available commit or tree BASE_REF.' >&2
    exit 2
}
cd "$(git rev-parse --show-toplevel)"
git ls-tree -r --name-only "$base" -- db/migrations/ |
while IFS= read -r artifact; do
    relative=${artifact#db/migrations/}
    case "$relative" in
        */*) continue ;;
        *.sql) ;;
        *) continue ;;
    esac
    if ! git diff --quiet --no-ext-diff --no-renames "$base" -- "$artifact"; then
        echo "Immutable migration artifact changed or removed: $artifact (base $base)." >&2
        exit 1
    fi
done
