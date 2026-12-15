#!/bin/bash
# Checks infra/nginx.conf against a fixture release in the pinned nginx image.
set -euo pipefail

tmp=$(mktemp -d /tmp/junior-nginx-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
release="$tmp/releases/r1"
mkdir -p "$release/about"
printf 'Home\n' > "$release/index.html"
printf '<rss></rss>\n' > "$release/index.xml"
printf 'Page not found\n' > "$release/404.html"
printf 'About\n' > "$release/about/index.html"
printf 'r1\n' > "$release/.junior-release"
ln -s releases/r1 "$tmp/current"
chmod -R a+rX "$tmp"

docker run --rm \
    --volume "$tmp:/srv/site:ro" \
    --volume "$PWD/infra/nginx.conf:/etc/nginx/conf.d/default.conf:ro" \
    --entrypoint sh \
    nginx:1.30.3-alpine@sha256:0d3b80406a13a767339fbe2f41406d6c7da727ab89cf8fae399e81f780f814d1 -ec '
    nginx -t 2> /dev/null
    nginx 2> /dev/null
    check() {
        result=$(curl -s -o /tmp/body -w "%{http_code} %header{location}" "http://127.0.0.1$1")
        status=${result%% *}
        if [ "$status" != "$2" ]; then
            echo "FAIL: $1 returned $status, expected $2" >&2
            exit 1
        fi
        if [ -n "${3:-}" ]; then
            location=${result#* }
            if [ "$location" != "$3" ]; then
                echo "FAIL: $1 redirected to $location, expected $3" >&2
                exit 1
            fi
        fi
    }
    check / 200
    check /feed/ 301 /index.xml
    check /feed 301 /index.xml
    check /about 301 /about/
    check /about/ 200
    check /.junior-release 404
    check /missing/ 404
    grep -q "Page not found" /tmp/body
    check /wp-login.php 404
'
echo 'PASS: nginx'
