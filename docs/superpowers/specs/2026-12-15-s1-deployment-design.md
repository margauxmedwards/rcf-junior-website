# Deploying junior.robocup.org to s1

Date: 2026-12-15

## Intent

The Hugo site in this repository replaces the WordPress site at
`junior.robocup.org`. GitHub builds the site and the RoboCup server
`s1.robocup.org` serves it. The repository stays public, but only trusted
people can change what goes live.

s1 already serves `junior.robocup.org` through Nginx Proxy Manager (NPM), so
no DNS or certificate change is needed for the main hostname. Serving from s1
instead of GitHub Pages gives proper HTTP redirects such as `/feed/`, access
logs, and no size limit. The built site is about 450 MB.

## Goals

- Pushes to `main` build, test and publish the site to
  `https://junior.robocup.org/` without manual steps. The latest commit is
  what matters: pushes that arrive while a deploy runs are covered by the next
  run, and intermediate commits need not be published one by one.
- The site is rebuilt once a day, so the event and forum lists that Hugo fetches
  at build time stay current.
- A maintainer can trigger a rebuild by hand and can roll back to the previous
  release.
- Only reviewed changes on `main` reach s1. A pull request, including one from
  a fork, cannot run code on s1 or read any secret.
- A failed build or test leaves the live site unchanged.
- The old WordPress site stays reachable for reference at
  `old-junior.dev.s1.robocup.org`, but is not public.
- Visitor statistics come from GoatCounter, which is already in
  `layouts/_partials/head.html`.

## Non-goals

- Preview sites for branches or pull requests. They may come later and should
  not be designed out, but nothing is built for them now.
- Fixing the `portainer-runners` runner group and its Docker socket mount. It
  is a separate change. This deployment must not use those runners.
- Log-based analytics. The NPM access log exists if it is wanted later.
- Moving off GitHub Pages for any other RoboCup site.

## Anti-goals

- Any repository code, including Hugo itself, running on s1. Hugo templates
  can fetch URLs, and `hugo.toml` can allow external commands. The build runs
  only on GitHub-hosted runners.
- A runner on s1 that can reach the Docker socket, the host, or any volume
  other than this site's.
- Deploy credentials stored in GitHub that give a shell on s1.
- A deploy that briefly serves a half-copied site.
- A setup that needs regular attention from volunteers.

## Current state

- `.github/workflows/pages.yml` builds with
  `hugo --gc --minify --environment github-pages` and deploys to GitHub Pages.
  `config/github-pages/hugo.toml`, `scripts/prepare-pages.py` and
  `tests/test_pages_build.py` exist only for the Pages subpath.
- `tests/` runs with `python3 -m unittest discover -s tests` (22 tests).
- On s1, NPM proxy host 13 (`/rcf/nginxproxymanager/data/nginx/proxy_host/13.conf`)
  forwards `junior.robocup.org` to the WordPress container `website_junior`,
  defined in `/rcf/websites/docker-compose.yml`, with certificate `npm-17`.
  WordPress does not set `WP_HOME` or `WP_SITEURL` in `wp-config.php`, so its
  URL lives in the database.
- The main robocup.org redesign already uses the pattern this design copies:
  `/rcf/robocup-websites/infra` has a runner image built on a workstation and
  loaded with `docker load`, a publish script inside that image, release
  directories with a `current` symlink, and a read-only `nginx:alpine`
  container on the `internet` Docker network. That repository is private.
  This one is public, so the build moves to GitHub-hosted runners.
- The `robocup-junior` organization is on the GitHub Team plan, which supports
  runner groups restricted to selected workflows. `main` has no branch
  protection. Fork pull request workflows need approval only from first-time
  contributors. The organization does not require 2FA.

## Design

### Overview

```mermaid
flowchart LR
  push[push to main / daily schedule / manual] --> build["build job (GitHub-hosted)"]
  build -->|artifact| publish["publish job (junior runner on s1)"]
  publish --> rel["releases/&lt;sha&gt; + current symlink"]
  rel --> nginx["junior-site nginx:alpine (read-only)"]
  nginx --> npm["NPM host 13: junior.robocup.org"]
```

### Workflow

One workflow, `.github/workflows/deploy.yml`, replaces `pages.yml`. It runs on
`push` to `main`, on a daily `schedule`, and on `workflow_dispatch`. It has no
`pull_request` trigger. Runs share one concurrency group without cancelling
the running one. GitHub then keeps at most one waiting run, the newest, which
publishes the latest `main`.

The **build job** runs on `ubuntu-latest`. It installs Hugo 0.169.0 (extended),
runs `python3 -m unittest discover -s tests`, builds with `hugo --gc --minify`
using the production `baseURL` from `hugo.toml`, checks that `index.html`
exists, and uploads `public/` as an artifact with a retention of one day.

The **publish job** depends on the build job and runs on the s1 junior runner.
It uses the `production` GitHub environment, which only accepts `main`. It
downloads the artifact and calls the publish script from the runner image with
the commit SHA. It needs no secrets. The workflow token is read-only apart from
what artifact download needs.

A separate workflow for pull requests (build and tests on `ubuntu-latest` with
a read-only token and no secrets) gives reviewers a check to require. It is a
copy of the build job without the upload.

GitHub disables scheduled workflows in public repositories after 60 days
without repository activity. A maintainer re-enables the workflow when that
happens.

### Runner on s1

- One GitHub Actions runner registered at **organization** level, because
  runner groups exist only there. It is in a new runner group with access to
  `junior-website` only, public repositories allowed, and workflow access
  restricted to
  `robocup-junior/junior-website/.github/workflows/deploy.yml@refs/heads/main`.
  A workflow from any other file or branch cannot get a job onto it, including
  a fork pull request that edits workflows.
- Label `robocup-junior-website`. No other labels that other workflows might
  request.
- The runner image is based on the main site's runner image (Debian slim,
  runner binary checked by SHA-256), without Hugo, Pagefind or Sveltia. It
  contains the publish script. It runs as UID 1000, has no Docker socket, and
  mounts only its own state volume and the junior published volume. It is on
  its own Docker network, shared with no other container. Ports that s1
  publishes on its public interfaces stay reachable from it, as they are from
  the internet.
- The image is built on a workstation and loaded on s1 with `docker load`, as
  in the main site's README. The runner binary updates itself.
- Registration uses a one-time organization registration token, as the main
  site does. The runner keeps its credentials in its state volume.

### Publish script

The script lives in the runner image, not in the repository's workflow steps,
so only reviewed image changes alter what runs on s1. Given the artifact
directory and the commit SHA, it:

1. copies the artifact into a new staging directory under `releases/`,
2. checks that `index.html` exists,
3. makes the release readable by nginx,
4. writes the SHA to a marker file in the release,
5. moves the staging directory to `releases/<sha>-<suffix>`,
6. switches `current` to the new release with an atomic rename,
7. deletes older releases it created, keeping the current and previous ones.

A failure at any step leaves `current` unchanged. The main site's
`publish-site.sh` already does steps 3 to 7 and is the model.

Rollback has two levels:

- **Lasting rollback:** revert the bad commit on `main`. The next run
  publishes the reverted state, and the daily build keeps it.
- **Emergency switch:** on s1, point `current` back at the previous release.
  This lasts only until the next run, so a maintainer also disables the
  workflow (`gh workflow disable deploy.yml`) until the revert is merged, then
  enables it again.

A rollback script in the image is left to the builder.

### Serving

A `junior-site` container runs `nginx:alpine` (pinned by digest), mounts the
published volume read-only and serves `/srv/site/current`. It joins the
`internet` network so NPM can reach it by name. Its configuration:

- `try_files $uri $uri/ $uri/index.html =404;` and `error_page 404 /404.html;`
- `location = /feed/ { return 301 /index.xml; }`
- No PHP and no directory listings. Requests for hidden files return 404.

NPM proxy host 13 changes its upstream from `website_junior:80` to
`junior-site:80`. The change is made in the NPM admin UI, because NPM
regenerates `proxy_host/*.conf` from its database. The certificate stays.
Host 13 currently also serves plain HTTP without redirecting. Turn on "Force
SSL" in the same change, so `http://junior.robocup.org/` redirects to HTTPS.

### Where the infrastructure lives

The compose file, nginx configuration, runner Dockerfile, publish script and
an operations README live in this repository under `infra/`. They contain no
secrets. On s1 the stack runs from a checkout at `/rcf/junior-website` with an
ignored `infra/.env` for the registration token. The README covers building and
loading the image, first start, registration, rollback, and the cutover steps
below.

### Old WordPress site

- The hostname is `old-junior.dev.s1.robocup.org`. The existing wildcard DNS
  record and the wildcard certificate `npm-3` cover `*.dev.s1.robocup.org`, so
  no DNS record or new certificate is needed.
- Add an NPM proxy host for `old-junior.dev.s1.robocup.org` forwarding to
  `website_junior:80`, using certificate `npm-3` with "Force SSL" on, an NPM
  access list (basic auth) and an `X-Robots-Tag: noindex` header. Plain HTTP
  only redirects to HTTPS, so the basic auth password never travels
  unencrypted.
- Change WordPress `home` and `siteurl` to `https://old-junior.dev.s1.robocup.org` in
  the database, for example with `wp option update` inside the container.
- Change `ORIGIN` in `scripts/import-wordpress.py` to the new hostname. Since
  basic auth now protects that hostname, the importer reads optional
  credentials from a `WORDPRESS_AUTH` environment variable in the form
  `user:password` and sends them as HTTP basic auth. Update the README section
  about the importer to say where WordPress runs and how to pass the
  credentials. The credentials are shared with maintainers outside the
  repository.
- The container keeps running until it is shut down as a separate decision.

### Repository access

- Organization base permission stays `none`. The maintainers are the
  `rcf-execs` team ("RoboCup Federation Execs Representing RoboCupJunior":
  mrshu, rbonill, ChristianH99, willplum, tatianapazelli, margauxmedwards,
  tlinnemann), which already has Admin on this repository. The editors are
  the three league committee teams, `rcj-committee_onstage`,
  `rcj-committee_rescue` and `rcj-committee_soccer`, each with Write. The
  sub-committee teams are not nested under them and get no access.
- A ruleset on `main`: changes only through pull requests, one approval,
  required checks from the pull request workflow, no force pushes and no
  deletion.
- `.github/CODEOWNERS` assigns `.github/` and `infra/` to
  `@robocup-junior/rcf-execs`, and the ruleset requires code owner review.
- Fork pull request workflows need approval for all outside contributors.

### Removals

Remove `.github/workflows/pages.yml`, `config/github-pages/`,
`scripts/prepare-pages.py` and `tests/test_pages_build.py`. Turn off GitHub
Pages for the repository after the cutover. Remove the README sentence about
configuring hosting for `/feed/`, since nginx now does it.

## Cutover

The order matters, because WordPress redirects to whatever `home` says.

WordPress is still being edited: the OnStage page was modified on
2026-12-13, after the import commit of 2026-11-21. So the cutover starts with
a content freeze:

0. Announce a freeze on WordPress edits. Run
   `scripts/import-wordpress.py --output-dir <new dir>`, compare every page or
   post modified after 2026-11-21 with its Markdown in `content/`, and merge
   the changes to `main` by hand before step 3. The WordPress REST API sorted
   by `modified` lists them.
1. Deploy the `junior-site` stack and runner, register the runner, and run the
   workflow once. Check the site through a temporary NPM host or by sending a
   request to the container from the NPM container.
2. Create the `old-junior.dev.s1.robocup.org` NPM host.
3. In one maintenance step, change WordPress `home` and `siteurl` and switch
   NPM host 13 to `junior-site`.
4. Check `https://junior.robocup.org/`, `/feed/`, a few old post URLs, a PDF
   under `/wp-content/uploads/`, and that GoatCounter records a visit.
   Check that `old-junior.dev.s1.robocup.org` asks for a password, and that
   `http://` on both hostnames redirects to `https://`.

To roll back the cutover, switch NPM host 13 back to `website_junior` and
restore the WordPress `home` and `siteurl` values.

## Decisions

The user decided:

- GitHub builds the site and s1 serves it. GitHub Pages is dropped.
- No previews for now.
- GoatCounter for statistics.
- The old WordPress site moves to `old-junior.dev.s1.robocup.org` for the time
  being, so no new DNS record is needed.
- The repository stays public, and only appropriate people can change it or
  run deploys.

My calls (the user can override any of them):

- Builds run on GitHub-hosted runners, and s1 runs only a publish script from
  the runner image.
- An organization-level runner in a dedicated group restricted to
  `deploy.yml` on `main`, rather than a deploy SSH key or a pull service on s1.
- One workflow with build and publish jobs, a daily schedule, and a separate
  pull request check workflow.
- Infrastructure files live in this repository under `infra/`, deployed from
  `/rcf/junior-website`.
- Keep two releases.
- The old WordPress site is behind basic auth and `noindex`. The importer
  gets basic auth support so exports still work.
- A content freeze and a manual merge of WordPress edits made after the
  import, as the first cutover step.
- The latest `main` is published, not every intermediate commit.
- A lasting rollback is a revert on `main`. A symlink switch on s1 is for
  emergencies only, with the workflow disabled until the revert lands.

## Left to the builder

- Container, volume and network names, and the exact runner labels.
- The cron time of the daily build.
- Whether the build job caches Hugo modules or resources.
- nginx caching headers and any extra security headers.
- Whether to add a rollback script to the runner image.
- How the workflow passes the artifact path to the publish script.
