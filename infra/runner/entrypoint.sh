#!/bin/sh
set -eu
umask 022

# The runner keeps its registration and self-updated binaries on the state
# volume. Seed it from the image only on the first start.
runner=/data/runner
if [ ! -x "$runner/run.sh" ]; then
    mkdir -p "$runner"
    cp -a /opt/actions-runner/. "$runner/"
fi
cd "$runner"

if [ ! -s .runner ]; then
    if [ -z "${RUNNER_REGISTRATION_TOKEN:-}" ]; then
        echo "Set RUNNER_REGISTRATION_TOKEN in infra/.env to register the runner."
        exec sleep infinity
    fi
    ./config.sh --unattended \
        --url https://github.com/robocup-junior \
        --token "$RUNNER_REGISTRATION_TOKEN" \
        --runnergroup junior-website-deploy \
        --name junior-website-s1 \
        --labels robocup-junior-website \
        --work /data/work \
        --replace
fi

unset RUNNER_REGISTRATION_TOKEN
exec ./run.sh
