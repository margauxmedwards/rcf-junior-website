#!/bin/bash
# Checks publish-junior-site inside the runner image: releases, failures that
# must leave the live site alone, retention, and reading as another UID.
set -euo pipefail

image=junior-gh-runner:2.339.0-r1
docker build --quiet --platform linux/amd64 -t "$image" infra/runner > /dev/null

docker run --rm --interactive --platform linux/amd64 \
    --user 0:0 --entrypoint sh "$image" <<'CHECK'
set -eu
su -s /bin/sh publisher <<'CHECK_AS_PUBLISHER'
set -eu
test "$(id -u)" = 1000
SHA_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
SHA_C=cccccccccccccccccccccccccccccccccccccccc
fixtures=/data/fixtures
for name in A B C; do
    mkdir -p "$fixtures/$name"
    printf '%s\n' "$name" > "$fixtures/$name/index.html"
done
mkdir -p "$fixtures/no-index"
printf 'x\n' > "$fixtures/no-index/other.html"

expect_failure() {
    if publish-junior-site "$@"; then
        echo "Expected publish-junior-site $* to fail" >&2
        exit 1
    fi
    test "$(readlink /publish/current)" = "$release_b"
}

publish-junior-site "$fixtures/A" "$SHA_A"
release_a=$(readlink /publish/current)
case "$release_a" in "releases/$SHA_A-"*) ;; *) echo "Unexpected release $release_a" >&2; exit 1 ;; esac
test "$(cat /publish/current/.junior-release)" = "$SHA_A"

publish-junior-site "$fixtures/B" "$SHA_B"
release_b=$(readlink /publish/current)
case "$release_b" in "releases/$SHA_B-"*) ;; *) echo "Unexpected release $release_b" >&2; exit 1 ;; esac
test -s "/publish/$release_a/index.html"

expect_failure "$fixtures/no-index" "$SHA_C"
expect_failure "$fixtures/C" not-a-sha
expect_failure "$fixtures/missing" "$SHA_C"
grep -q B /publish/current/index.html

publish-junior-site "$fixtures/C" "$SHA_C"
test ! -e "/publish/$release_a"
test -s "/publish/$release_b/index.html"
test "$(find /publish/releases -name .junior-release | wc -l | tr -d ' ')" = 2
test -z "$(find /publish/releases -maxdepth 1 -name 'build.*')"
CHECK_AS_PUBLISHER

su -s /bin/sh nobody -c '
    set -eu
    test "$(id -u)" = 65534
    head -c 1 /publish/current/index.html > /dev/null
'
CHECK
echo 'PASS: publish-junior-site'
