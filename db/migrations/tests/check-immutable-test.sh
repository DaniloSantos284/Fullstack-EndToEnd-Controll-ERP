#!/bin/sh
# All git mutations/commits here occur in a private, disposable repository.
set -eu
umask 077
tests_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/migration-immutable.XXXXXX")
cleanup() {
    status=$?
    trap - 0
    rm -rf "$test_tmp"
    exit "$status"
}
trap cleanup 0
trap 'exit 130' 1 2 3 15
git init -q "$test_tmp/repo"
cd "$test_tmp/repo"
git config user.name 'Migration test'
git config user.email 'migration-test@example.invalid'
git config commit.gpgsign false
mkdir -p db/migrations/fixtures
for suffix in sql verify.sql legacy.sql; do
    printf 'SELECT 1;\n' > "db/migrations/001_original.$suffix"
done
printf 'SELECT 1;\n' > db/migrations/fixtures/fixture.sql
git add db
git commit -qm baseline
base=$(git rev-parse HEAD)
sh "$tests_dir/check-immutable.sh" "$base"
empty_tree=$(git hash-object -t tree /dev/null)
sh "$tests_dir/check-immutable.sh" "$empty_tree"
echo 'PASS: immutable gate permits all SQL against an empty tree baseline'

expect_immutable_refusal() {
    if sh "$tests_dir/check-immutable.sh" "$base" > "$test_tmp/output.log" 2>&1; then
        echo "FAIL: immutable gate accepted $1" >&2
        exit 1
    fi
    grep -F 'Immutable migration artifact changed or removed:' "$test_tmp/output.log" >/dev/null
    echo "PASS: immutable gate refuses $1"
}

for suffix in sql verify.sql legacy.sql; do
    artifact="db/migrations/001_original.$suffix"
    printf 'SELECT 2;\n' >> "$artifact"
    expect_immutable_refusal "$suffix modification"
    git add "$artifact"
    expect_immutable_refusal "$suffix staged modification"
    git restore --source="$base" --staged --worktree "$artifact"
    rm "$artifact"
    expect_immutable_refusal "$suffix removal"
    git restore --source="$base" --worktree "$artifact"
    mv "$artifact" "db/migrations/002_renamed.$suffix"
    git add db/migrations
    expect_immutable_refusal "$suffix rename"
    rm "db/migrations/002_renamed.$suffix"
    git restore --source="$base" --staged --worktree db/migrations
done
for suffix in sql verify.sql legacy.sql; do
    printf 'SELECT 2;\n' > "db/migrations/002_new.$suffix"
done
printf 'SELECT 2;\n' >> db/migrations/fixtures/fixture.sql
git add db/migrations
sh "$tests_dir/check-immutable.sh" "$base"
echo 'PASS: immutable gate permits new migrations and nested fixtures'
git commit -qm 'new migration baseline'
base=$(git rev-parse HEAD)
printf 'SELECT 3;\n' >> db/migrations/002_new.verify.sql
expect_immutable_refusal 'newly introduced companion against its later baseline'
base=$(git rev-parse "$base^{tree}")
expect_immutable_refusal 'existing companion against an explicit tree baseline'
blob=$(git rev-parse HEAD:db/migrations/001_original.sql)
for invalid_base in missing-base "$blob"; do
    if sh "$tests_dir/check-immutable.sh" "$invalid_base" > "$test_tmp/output.log" 2>&1; then
        echo 'FAIL: immutable gate accepted an unavailable or non-tree base' >&2
        exit 1
    else
        status=$?
    fi
    [ "$status" -eq 2 ]
    grep -F 'requires an available commit or tree BASE_REF.' "$test_tmp/output.log" >/dev/null
done
echo 'PASS: immutable gate diagnoses unavailable and non-tree baselines (exit 2)'
echo 'PASS: db/migrations/tests/check-immutable-test.sh (private git repository)'
