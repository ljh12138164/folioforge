#!/usr/bin/env bash
set -euo pipefail
# Exercise the actual static release script with isolated web root and HTTP substitutes.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/work"
TEST_ROOT=$(mktemp -d "$ROOT/work/release-test.XXXXXX")
[[ "$TEST_ROOT" = "$ROOT/work/release-test."* ]] || exit 2
trap 'rm -rf "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/stack" "$TEST_ROOT/www" "$TEST_ROOT/bin"
export TEST_STACK="$TEST_ROOT/stack" TEST_WWW="$TEST_ROOT/www" TEST_LOG="$TEST_ROOT/commands"
export PATH="$TEST_ROOT/bin:$PATH"
sed -e "s|STACK_DIR=/opt/stacks/[a-z]*|STACK_DIR=$TEST_STACK|" \
    -e "s|WEB_ROOT=/var/www/[a-z]*|WEB_ROOT=$TEST_WWW|" \
    -e "s|/run/lock/\$IMAGE-deploy.lock|$TEST_ROOT/deploy.lock|" \
    "$ROOT/deploy/server/deploy-folioforge" > "$TEST_ROOT/deploy"
cat > "$TEST_ROOT/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$TEST_LOG"
MOCK
cat > "$TEST_ROOT/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
current=$(sed -n 's/^RELEASE_TAG=//p' "$TEST_STACK/.env")
[[ "$current" != "${TEST_HEALTH_FAIL_TAG:-}" ]] || exit 1
if [[ "$*" = *release.txt* ]]; then cat "$TEST_WWW/current/release.txt"; fi
MOCK
cat > "$TEST_ROOT/bin/sudo" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_LOG"
MOCK
cat > "$TEST_ROOT/bin/flock" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
cat > "$TEST_ROOT/bin/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
chmod +x "$TEST_ROOT/bin/"*
OLD=sha-1111111111111111111111111111111111111111
NEW=sha-2222222222222222222222222222222222222222
BAD=sha-3333333333333333333333333333333333333333

make_tar() {
    local sha=$1 staging
    staging=$(mktemp -d "$TEST_ROOT/pkg.XXXXXX")
    printf '%s\n' "$sha" > "$staging/release.txt"
    printf '<html>ok</html>\n' > "$staging/index.html"
    tar -C "$staging" -czf - .
    rm -rf "$staging"
}
invoke() {
    local tag=$1
    shift
    local sha=${TEST_BAD_REVISION:-${tag#sha-}}
    make_tar "$sha" | bash "$TEST_ROOT/deploy" "$tag" "$@"
}

mkdir -p "$TEST_WWW/releases/$OLD"
printf '%s\n' "${OLD#sha-}" > "$TEST_WWW/releases/$OLD/release.txt"
ln -sfn "$TEST_WWW/releases/$OLD" "$TEST_WWW/current"
printf 'RELEASE_TAG=%s\n' "$OLD" > "$TEST_STACK/.env"

invoke "$NEW"
grep -qx "RELEASE_TAG=$NEW" "$TEST_STACK/.env"
grep -qx "RELEASE_TAG=$OLD" "$TEST_STACK/.env.previous"
test "$(readlink "$TEST_WWW/current")" = "$TEST_WWW/releases/$NEW"

export TEST_HEALTH_FAIL_TAG="$BAD"
status=0; invoke "$BAD" || status=$?
test "$status" -eq 4
grep -qx "RELEASE_TAG=$NEW" "$TEST_STACK/.env"
test "$(readlink "$TEST_WWW/current")" = "$TEST_WWW/releases/$NEW"
unset TEST_HEALTH_FAIL_TAG

export TEST_BAD_REVISION=wrong
status=0; invoke "$BAD" || status=$?
test "$status" -eq 2
grep -qx "RELEASE_TAG=$NEW" "$TEST_STACK/.env"
unset TEST_BAD_REVISION

rm -f "$TEST_STACK/.env" "$TEST_WWW/current"
export TEST_HEALTH_FAIL_TAG="$BAD"
status=0; invoke "$BAD" || status=$?
test "$status" -eq 4
test ! -f "$TEST_STACK/.env"
test ! -L "$TEST_WWW/current"
unset TEST_HEALTH_FAIL_TAG

invoke "$NEW" image
grep -qx "RELEASE_TAG=$NEW" "$TEST_STACK/.env"
status=0; invoke "$NEW" bogus || status=$?
test "$status" -eq 2

for command in 'whoami' 'deploy sha-invalid' "deploy $NEW extra" "deploy $NEW image extra" "deploy $NEW; whoami"; do
    status=0
    SSH_ORIGINAL_COMMAND="$command" sh "$ROOT/deploy/server/folioforge-deploy-gate" || status=$?
    test "$status" -eq 126
done
SSH_ORIGINAL_COMMAND="deploy $NEW" sh "$ROOT/deploy/server/folioforge-deploy-gate"
grep -qx -- "-n /usr/local/sbin/deploy-folioforge $NEW" "$TEST_LOG"
SSH_ORIGINAL_COMMAND="deploy $NEW image" sh "$ROOT/deploy/server/folioforge-deploy-gate"
grep -qx -- "-n /usr/local/sbin/deploy-folioforge $NEW image" "$TEST_LOG"
echo 'Release script checks passed: success, rollback, wrong revision, first-release failure, image product, restricted SSH.'
