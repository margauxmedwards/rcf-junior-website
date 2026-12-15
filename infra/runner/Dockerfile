FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e

ARG RUNNER_VERSION=2.339.0

# This image targets the amd64 s1 host. Build it on a workstation, then load
# it on s1 (see infra/README.md). It only downloads build artifacts and
# publishes them; it never builds the site, so it carries no Hugo or git.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && curl -fsSL "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" -o /tmp/runner.tar.gz \
    && echo 'f0838d46be1acab720e7d01fdb60ff7b3b5b6c763c3de9d045aadfcbbb4a1599  /tmp/runner.tar.gz' | sha256sum -c - \
    && mkdir -p /opt/actions-runner \
    && tar -xzf /tmp/runner.tar.gz -C /opt/actions-runner \
    && /opt/actions-runner/bin/installdependencies.sh \
    && rm -f /tmp/runner.tar.gz \
    && apt-get purge -y curl \
    && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd -g 1000 publisher \
    && useradd -u 1000 -g publisher -d /data -M -s /bin/sh publisher \
    && mkdir -p /publish/releases /data/work \
    && chown -R 1000:1000 /data /publish

COPY entrypoint.sh publish-junior-site /usr/local/bin/
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/publish-junior-site

USER 1000:1000
WORKDIR /data
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
