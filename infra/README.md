# Running junior.robocup.org on s1

GitHub Actions builds the site on GitHub's own runners. The `publish` job in
`.github/workflows/deploy.yml` then runs on a runner on s1 that only
downloads the built site and calls `publish-junior-site` from its image. That
script copies the site into `releases/<sha>-<suffix>` on the
`junior-website-published` volume and switches the `current` symlink.
The `site` container (nginx) serves `current` read-only, and Nginx Proxy
Manager (NPM) forwards `junior.robocup.org` to it as `junior-site:80`.

The stack is checked out on s1 at `/rcf/junior-website` and runs as the
Compose project `junior-website`.

## Build and load the runner image

The image targets the amd64 s1 host. Build it on a workstation and load it on
s1, so s1 keeps no build cache:

```sh
docker build --platform linux/amd64 -t junior-gh-runner:2.339.0-r1 infra/runner
docker save junior-gh-runner:2.339.0-r1 | gzip | ssh root@s1.robocup.org 'gzip -d | docker load'
```

Test the image and the nginx config locally before loading:

```sh
bash infra/test-publish.sh
bash infra/test-nginx.sh
```

## First start and registration

```sh
ssh root@s1.robocup.org
cd /rcf/junior-website
cp infra/.env.example infra/.env
# Put a token in infra/.env (see the comment there), then:
docker compose --env-file infra/.env --file infra/compose.yml up -d
```

Once registered, the runner keeps its registration on the
`junior-website-runner` volume. Blank `RUNNER_REGISTRATION_TOKEN` in
`infra/.env` again.

## Check that the runner is online

```sh
gh api orgs/robocup-junior/actions/runners \
  --jq '.runners[] | select(.name=="junior-website-s1") | [.status, [.labels[].name]]'
```

It should print `online` and the label `robocup-junior-website`.

## Updating the stack

After a change to `infra/` is merged:

```sh
ssh root@s1.robocup.org 'cd /rcf/junior-website && git pull --ff-only && docker compose --file infra/compose.yml up -d'
```

A new runner image needs a new tag in `infra/compose.yml`, a rebuild and a
load as above.

## Rolling back

- **Lasting rollback:** revert the bad commit on `main`. The next run
  publishes the reverted state, and the daily build keeps it.
- **Emergency switch:** point `current` back at the previous release:

  ```sh
  ssh root@s1.robocup.org
  docker run --rm -v junior-website-published:/publish alpine:3.24.2 sh -c \
    'ls -1t /publish/releases; readlink /publish/current'
  docker run --rm -v junior-website-published:/publish alpine:3.24.2 sh -c \
    'ln -sfn releases/<previous release> /publish/current'
  ```

  This lasts only until the next run. Disable the workflow with
  `gh workflow disable deploy.yml --repo robocup-junior/junior-website`
  until the revert is merged, then enable it again with
  `gh workflow enable deploy.yml --repo robocup-junior/junior-website`.

## The daily build stops after 60 days without commits

GitHub disables scheduled workflows in public repositories after 60 days
without activity in the repository. The events and forum lists then stop
refreshing. Re-enable the schedule with
`gh workflow enable deploy.yml --repo robocup-junior/junior-website`, or
push any commit.

## NPM

Proxy host 13 (`junior.robocup.org`) forwards to `junior-site`, port `80`,
with certificate `npm-17` and Force SSL on. Change it in the NPM admin UI;
NPM regenerates its nginx files from its database.

The old WordPress site is proxy host `old-junior.dev.s1.robocup.org`,
forwarding to `website_junior:80`, with certificate `npm-3`, Force SSL, an
access list with basic auth, and `X-Robots-Tag: noindex, nofollow`.
