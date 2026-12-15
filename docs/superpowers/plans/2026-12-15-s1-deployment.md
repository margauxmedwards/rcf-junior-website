# Deploy junior.robocup.org to s1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the Hugo site on GitHub-hosted runners and publish it to s1 through a junior-only runner, then move `junior.robocup.org` from WordPress to the static site.

**Architecture:** `.github/workflows/deploy.yml` builds and tests on `ubuntu-latest`, uploads `public/` as an artifact, and a second job on an s1 runner calls a publish script baked into the runner image. The script writes `releases/<sha>-<suffix>` and switches a `current` symlink that a read-only `nginx:alpine` container serves behind Nginx Proxy Manager (NPM). WordPress moves to `old-junior.dev.s1.robocup.org` behind basic auth.

**Tech Stack:** Hugo 0.169.0 extended, GitHub Actions, GitHub Actions runner 2.339.0 on Debian bookworm-slim, POSIX sh, nginx 1.30.3-alpine, Docker Compose, Python 3 `unittest`.

**Spec:** `docs/superpowers/specs/2026-12-15-s1-deployment-design.md`

## Global Constraints

- Hugo `0.169.0`, extended. The production build is `hugo --gc --minify` with the `baseURL` from `hugo.toml`; no `--environment` flag.
- No repository code and no Hugo run on s1. The s1 job only downloads the artifact and runs `publish-junior-site` from the image.
- The s1 runner runs as UID 1000, has no Docker socket, and mounts only `junior-website-runner` (state) and `junior-website-published`.
- Runner group `junior-website-deploy`, organization `robocup-junior`, repository `junior-website` only, public repositories allowed, workflows restricted to `robocup-junior/junior-website/.github/workflows/deploy.yml@refs/heads/main`.
- Runner name `junior-website-s1`, single label `robocup-junior-website`, image tag `junior-gh-runner:2.339.0-r1`.
- Runner tarball `actions-runner-linux-x64-2.339.0.tar.gz`, SHA-256 `f0838d46be1acab720e7d01fdb60ff7b3b5b6c763c3de9d045aadfcbbb4a1599`. Base image `debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e`.
- nginx image `nginx:1.30.3-alpine@sha256:0d3b80406a13a767339fbe2f41406d6c7da727ab89cf8fae399e81f780f814d1`. Container on the external `internet` network with alias `junior-site`.
- Keep two releases: the current one and the previous one.
- Old WordPress hostname `old-junior.dev.s1.robocup.org`, certificate `npm-3`, Force SSL, basic auth, `X-Robots-Tag: noindex`.
- `junior.robocup.org` stays on NPM proxy host 13 with certificate `npm-17`, Force SSL turned on.
- Maintainers: team `rcf-execs`. Editors with Write: `rcj-committee_onstage`, `rcj-committee_rescue`, `rcj-committee_soccer`.
- Third-party actions are pinned by full commit SHA, with the version tag in a trailing comment: `actions/checkout` v4, `peaceiris/actions-hugo` v3, `actions/upload-artifact` v4, `actions/download-artifact` v4.
- The s1 stack lives at `/rcf/junior-website`, Compose project name `junior-website`.

## Review Focus

- A directory URL without a trailing slash (`/about`) must redirect to `/about/` on `https://junior.robocup.org`, not to `http://junior-site/about/`. Pinned in Task 3 (`absolute_redirect off`).
- An artifact without `index.html`, or a bad commit SHA, must leave `current` untouched. Pinned in Task 2.
- `WORDPRESS_AUTH` must never be sent to hosts other than the WordPress origin, such as Gravatar avatar URLs. Pinned in Task 1.
- WordPress content that already links uploads under `old-junior.dev.s1.robocup.org` must still be localized by the importer. Pinned in Task 1.
- Hidden files such as `/.junior-release` must not be served. Pinned in Task 3.

---

### Task 1: Importer reads WordPress at its new address

**Files:**
- Modify: `scripts/import-wordpress.py:16-35,43-70`
- Modify: `README.md:74-81`
- Test: `tests/test_import_wordpress.py`

**Interfaces:**
- Produces: `ORIGIN = 'https://old-junior.dev.s1.robocup.org'`; `open_url(url: str, timeout: int = 45)` returning the `urllib.request.urlopen` response. Every existing `urllib.request.urlopen` call in the script goes through `open_url`.

- [ ] **Step 1: Write the failing tests** in `tests/test_import_wordpress.py`:

```python
def test_wordpress_requests_carry_basic_auth_from_environment(self):
    with (mock.patch.dict(os.environ, {"WORDPRESS_AUTH": "editor:s3cret"}),
          mock.patch.object(importer.urllib.request, "urlopen") as urlopen):
        importer.open_url(importer.ORIGIN + "/wp-json/wp/v2/pages")
    request = urlopen.call_args.args[0]
    self.assertEqual(request.get_header("Authorization"),
                     "Basic " + base64.b64encode(b"editor:s3cret").decode())

def test_other_hosts_never_receive_wordpress_credentials(self):
    with (mock.patch.dict(os.environ, {"WORDPRESS_AUTH": "editor:s3cret"}),
          mock.patch.object(importer.urllib.request, "urlopen") as urlopen):
        importer.open_url("https://secure.gravatar.com/avatar/abc?s=192")
    self.assertIsNone(urlopen.call_args.args[0].get_header("Authorization"))

def test_no_credentials_without_environment(self):
    with (mock.patch.dict(os.environ, {}, clear=True),
          mock.patch.object(importer.urllib.request, "urlopen") as urlopen):
        importer.open_url(importer.ORIGIN + "/wp-json/wp/v2/pages")
    self.assertIsNone(urlopen.call_args.args[0].get_header("Authorization"))

def test_uploads_on_old_hostname_are_localized(self):
    content = '<img src="https://old-junior.dev.s1.robocup.org/wp-content/uploads/2026/12/a.png">'
    self.assertEqual(importer.UPLOAD_RE.findall(content),
                     ["https://old-junior.dev.s1.robocup.org/wp-content/uploads/2026/12/a.png"])
```

Add `import base64` and `import os` at the top of the test file if missing. The existing test `test_all_collection_pages_are_read_from_wordpress_page_count` mocks `urlopen`; keep it passing.

- [ ] **Step 2: Run the tests and check that they fail**

Run: `python3 -m unittest tests.test_import_wordpress -v`
Expected: the four new tests FAIL (`open_url` is not defined, and the regex does not match the new host).

- [ ] **Step 3: Implement** `open_url(url: str, timeout: int = 45)` in `scripts/import-wordpress.py`. It builds a `urllib.request.Request`, adds `Authorization: Basic <base64(WORDPRESS_AUTH)>` only when `WORDPRESS_AUTH` is set and the URL's host equals the host of `ORIGIN`, and returns `urllib.request.urlopen(request, timeout=timeout)`. Route `read_json`, `read_paginated`, `download` and `download_avatar` through it. Set `ORIGIN` to `https://old-junior.dev.s1.robocup.org`. Make `UPLOAD_RE` match both `junior\.robocup\.org` and `old-junior\.dev\.s1\.robocup\.org`.

- [ ] **Step 4: Run the tests and check that they pass**

Run: `python3 -m unittest tests.test_import_wordpress -v`
Expected: all tests PASS.

- [ ] **Step 5: Update the README importer paragraph** (`README.md:74-81`). Say that the old WordPress site is at `https://old-junior.dev.s1.robocup.org`, behind a password that maintainers share, and that the importer takes it as `WORDPRESS_AUTH=user:password python3 scripts/import-wordpress.py --output-dir /path/to/new-directory`. Keep the rest of the paragraph.

- [ ] **Step 6: Commit**

```bash
git add scripts/import-wordpress.py tests/test_import_wordpress.py README.md
git commit -m "feat: read WordPress at old-junior.dev.s1.robocup.org"
```

### Task 2: Runner image and publish script

**Files:**
- Create: `infra/runner/Dockerfile`
- Create: `infra/runner/entrypoint.sh`
- Create: `infra/runner/publish-junior-site`
- Create: `infra/test-publish.sh`

**Interfaces:**
- Produces: `/usr/local/bin/publish-junior-site <artifact-dir> <commit-sha>` in image `junior-gh-runner:2.339.0-r1`. It publishes into `${PUBLISH_ROOT:-/publish}`, exits 0 on success, and exits non-zero without touching `current` on any failure. Each release carries the marker file `.junior-release` containing the SHA.
- Produces: the entrypoint registers the runner when `RUNNER_REGISTRATION_TOKEN` is set and `.runner` is missing, with `--url https://github.com/robocup-junior --runnergroup junior-website-deploy --name junior-website-s1 --labels robocup-junior-website --work /data/work --replace --unattended`. Otherwise it waits with `sleep infinity` and prints a hint, like the main site's `entrypoint.sh`.

- [ ] **Step 1: Write the failing test `infra/test-publish.sh`**. It runs from the repository root. It builds the image with `docker build --platform linux/amd64 -t junior-gh-runner:2.339.0-r1 infra/runner`, then, inside one `docker run --platform linux/amd64 --user 0:0 --entrypoint sh` container, runs these checks as UID 1000 (`su -s /bin/sh publisher`), with `SHA_A`, `SHA_B` and `SHA_C` set to three different 40-character hex strings:
  - publish fixture A (`index.html` containing `A`) with `SHA_A`, then `readlink /publish/current` matches `releases/$SHA_A-*` and `/publish/current/.junior-release` contains `SHA_A`;
  - publish B with `SHA_B`: `current` points at B, A's release still exists;
  - publishing an artifact without `index.html` fails and `current` still points at B;
  - publishing with SHA `not-a-sha` fails and `current` still points at B;
  - publishing a missing directory fails and `current` still points at B;
  - publish C with `SHA_C`: A's release is gone, B's remains, and exactly 2 `.junior-release` markers exist under `/publish/releases`;
  - as `nobody` (UID 65534): `head -c 1 /publish/current/index.html` succeeds.
  
  It ends with `echo PASS: publish-junior-site`. Use the main site's `/rcf/robocup-websites/infra/test-publish.sh` on s1 as the model.

- [ ] **Step 2: Run it and check that it fails**

Run: `bash infra/test-publish.sh`
Expected: FAIL, because `infra/runner/Dockerfile` does not exist.

- [ ] **Step 3: Write `infra/runner/Dockerfile` and `infra/runner/entrypoint.sh`.** Copy the main site's `runner/Dockerfile` and `runner/entrypoint.sh` from `/rcf/robocup-websites/infra/runner/` on s1. Remove the Hugo, Pagefind and Sveltia downloads and `git`/`python3`. Install `publish-junior-site` to `/usr/local/bin` with mode 755, and create `/publish/releases` and `/data/work` owned by 1000:1000. Apply the Global Constraints values for the base image, the runner SHA, the registration flags, the user `publisher` (UID 1000), `WORKDIR /data` and `USER 1000:1000`.

- [ ] **Step 4: Write `infra/runner/publish-junior-site`** (POSIX sh, `set -eu`, `umask 022`). Arguments: artifact directory, commit SHA. Reject a SHA that does not match `^[0-9a-f]{40}$`, a missing directory, and a missing `index.html`. Copy into a `mktemp -d "$PUBLISH_ROOT/releases/build.XXXXXX"` staging directory, `chmod 0755` it, write `.junior-release`, rename it to `releases/<sha>-<suffix>`, switch `current` with `ln -s` plus `mv -Tf`, then delete other marked releases except the new and previous ones. On failure, remove the staging directory with a `trap`. The main site's `publish-site.sh`, lines from `chmod 0755 "$staging"` to the end, is the model.

- [ ] **Step 5: Run the test and check that it passes**

Run: `bash infra/test-publish.sh && shellcheck infra/runner/publish-junior-site infra/runner/entrypoint.sh infra/test-publish.sh`
Expected: `PASS: publish-junior-site`, and no shellcheck findings.

- [ ] **Step 6: Commit**

```bash
git add infra/runner infra/test-publish.sh
git commit -m "feat: add the s1 runner image and release publisher"
```

### Task 3: nginx service, Compose stack, 404 page and operations README

**Files:**
- Create: `infra/nginx.conf`
- Create: `infra/compose.yml`
- Create: `infra/.env.example`
- Create: `infra/README.md`
- Create: `infra/test-nginx.sh`
- Create: `layouts/404.html`
- Modify: `.gitignore` (add `/infra/.env`)

**Interfaces:**
- Consumes: image `junior-gh-runner:2.339.0-r1` from Task 2.
- Produces: Compose project `junior-website` with services `initialize` (alpine, chowns the volumes to 1000:1000, `network_mode: none`), `runner` (`pull_policy: never`, `user: "1000:1000"`, volumes `junior-website-runner:/data` and `junior-website-published:/publish`, network `runner` only, env `RUNNER_REGISTRATION_TOKEN`) and `site` (nginx, `junior-website-published:/srv/site:ro`, `./nginx.conf` read-only, network `internet` with alias `junior-site`). `layouts/404.html` renders to `public/404.html`.

- [ ] **Step 1: Write the failing test `infra/test-nginx.sh`.** It creates `$tmp/releases/r1/` with `index.html`, `index.xml`, `404.html` (containing `Page not found`), `about/index.html` and `.junior-release`, plus a `current -> releases/r1` symlink. It runs the pinned nginx image with `$tmp:/srv/site:ro` and `infra/nginx.conf`, then inside the container checks with `wget -S`:
  - `nginx -t` passes;
  - `/` returns 200;
  - `/feed/` and `/feed` return 301 with `Location: /index.xml`;
  - `/about` returns 301 with `Location: /about/` (relative, no `http://`);
  - `/.junior-release` returns 404;
  - `/missing/` returns 404 with a body containing `Page not found`;
  - `/wp-login.php` returns 404.
  
  It ends with `echo PASS: nginx`.

- [ ] **Step 2: Run it and check that it fails**

Run: `bash infra/test-nginx.sh`
Expected: FAIL, because `infra/nginx.conf` is missing.

- [ ] **Step 3: Write `infra/nginx.conf`**: `listen 80`, `root /srv/site/current`, `index index.html`, `absolute_redirect off`, `autoindex off`, `location = /feed/` and `location = /feed` returning `301 /index.xml`, `location ~ /\.` returning 404, `try_files $uri $uri/ $uri/index.html =404` and `error_page 404 /404.html`.

- [ ] **Step 4: Write `layouts/404.html`.** It reuses `baseof.html` with a `main` block titled "Page not found" and a link to `/`, in the style of `layouts/page.html`.

- [ ] **Step 5: Run the checks and make sure they pass**

Run: `bash infra/test-nginx.sh && hugo --gc --minify -d /tmp/junior-404 --quiet && grep -q "Page not found" /tmp/junior-404/404.html && python3 -m unittest discover -s tests`
Expected: `PASS: nginx`, the grep succeeds, and all tests pass.

- [ ] **Step 6: Write `infra/compose.yml`, `infra/.env.example` and `infra/README.md`, and add `/infra/.env` to `.gitignore`.** `compose.yml` follows the Interfaces block above and the main site's `compose.yml` (named volumes `junior-website-runner` and `junior-website-published`; network `runner` is a plain bridge; `internet` is external). `.env.example` documents `RUNNER_REGISTRATION_TOKEN` and the command that creates one, `gh api -X POST orgs/robocup-junior/actions/runners/registration-token --jq .token`. The README covers the following, each as commands:
  - building and loading the image (`docker build --platform linux/amd64 …`, then `docker save … | gzip | ssh root@s1.robocup.org 'gzip -d | docker load'`);
  - first start and registration;
  - checking that the runner shows as idle;
  - the two rollback levels from the spec;
  - the 60-day schedule pause;
  - pointing NPM host 13 at `junior-site:80`.

- [ ] **Step 7: Validate the Compose file**

Run: `docker compose --file infra/compose.yml --env-file infra/.env.example config --quiet`
Expected: exit 0 and no output.

- [ ] **Step 8: Commit**

```bash
git add infra/nginx.conf infra/compose.yml infra/.env.example infra/README.md infra/test-nginx.sh layouts/404.html .gitignore
git commit -m "feat: serve published releases with nginx on s1"
```

### Task 4: Deploy and check workflows replace GitHub Pages

**Files:**
- Create: `.github/actions/build-site/action.yml`
- Create: `.github/workflows/check.yml`
- Create: `.github/workflows/deploy.yml`
- Create: `.github/CODEOWNERS`
- Delete: `.github/workflows/pages.yml`, `config/github-pages/hugo.toml`, `scripts/prepare-pages.py`, `tests/test_pages_build.py`
- Modify: `README.md:85-86` (remove the `/feed/` hosting sentence)

**Interfaces:**
- Consumes: `/usr/local/bin/publish-junior-site` from Task 2.
- Produces: the composite action `build-site` (checkout is done by the caller). It installs Hugo 0.169.0 extended, runs `python3 -m unittest discover -s tests` and `hugo --gc --minify`, and fails unless `public/index.html` exists.
- Produces: job `build-and-test`, named `Build and test`, in `check.yml`. This name is the required status check in Task 5.

- [ ] **Step 1: Write `.github/actions/build-site/action.yml`** as in Interfaces.

- [ ] **Step 2: Write `.github/workflows/check.yml`.** Trigger: `pull_request`. Top-level `permissions: contents: read`. One job `build-and-test` (`name: Build and test`, `runs-on: ubuntu-latest`): checkout, then `./.github/actions/build-site`.

- [ ] **Step 3: Write `.github/workflows/deploy.yml`.**
  - **Triggers:** `push` to `main`; `schedule` with cron `17 3 * * *`; `workflow_dispatch`.
  - **Top level:** `permissions: {}` and `concurrency: {group: deploy-production, cancel-in-progress: false}`.
  - **Job `build`** (`ubuntu-latest`, `permissions: contents: read`): checkout, then `./.github/actions/build-site`, then `upload-artifact` with name `site`, path `public`, `retention-days: 1`, `if-no-files-found: error`.
  - **Job `publish`** (`needs: build`, `runs-on: [self-hosted, robocup-junior-website]`, `environment: production`): `download-artifact` with name `site` into `${{ runner.temp }}/site`, then `run: publish-junior-site "${{ runner.temp }}/site" "${{ github.sha }}"`.
  - Pin all actions as in Global Constraints. Resolve each SHA with, for example, `gh api repos/actions/checkout/git/ref/tags/v4.2.2 --jq .object.sha`, using the newest v4 or v3 tag.

- [ ] **Step 4: Write `.github/CODEOWNERS`**

```
/.github/ @robocup-junior/rcf-execs
/infra/   @robocup-junior/rcf-execs
```

- [ ] **Step 5: Delete the GitHub Pages files** listed under Files. In the README, remove the sentence "When configuring hosting, redirect `/feed/` …".

- [ ] **Step 6: Lint the workflows and run the tests**

Run: `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:latest -color && python3 -m unittest discover -s tests && rg -n "prepare-pages|github-pages" --glob '!docs/**' .`
Expected: actionlint prints nothing, all tests pass, and `rg` finds nothing.

- [ ] **Step 7: Commit**

```bash
git add -A .github config scripts/prepare-pages.py tests/test_pages_build.py README.md
git commit -m "ci: build on GitHub and publish to s1 instead of GitHub Pages"
```

### Task 5: GitHub settings and first push

Run as an organization owner. Each step is a `gh api` call followed by a read-back check.

**Interfaces:**
- Consumes: the workflow path and job name from Task 4, and the runner group name and label from Task 2.

- [ ] **Step 1: Create the `production` environment, limited to `main`.**
  - `gh api -X PUT repos/robocup-junior/junior-website/environments/production -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'`
  - `gh api -X POST repos/robocup-junior/junior-website/environments/production/deployment-branch-policies -f name=main -f type=branch`
  
  Check: `gh api repos/robocup-junior/junior-website/environments/production/deployment-branch-policies --jq '.branch_policies[].name'` prints `main`.

- [ ] **Step 2: Create the runner group** with `POST orgs/robocup-junior/actions/runner-groups` and this body: name `junior-website-deploy`, `visibility: selected`, `selected_repository_ids` set to the repository id (`gh api repos/robocup-junior/junior-website --jq .id`), `allows_public_repositories: true`, `restricted_to_workflows: true`, `selected_workflows` set to the workflow path in Global Constraints.

  Check: `gh api orgs/robocup-junior/actions/runner-groups --jq '.runner_groups[] | select(.name=="junior-website-deploy") | [.allows_public_repositories, .restricted_to_workflows, .selected_workflows]'` prints `[true,true,["robocup-junior/junior-website/.github/workflows/deploy.yml@refs/heads/main"]]`.

- [ ] **Step 3: Give the editor teams Write and require approval for outside contributors.**
  - For each of the three committee teams: `gh api -X PUT orgs/robocup-junior/teams/<team>/repos/robocup-junior/junior-website -f permission=push`.
  - Then: `gh api -X PUT repos/robocup-junior/junior-website/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors`.
  
  Check: `gh api repos/robocup-junior/junior-website/teams --jq '.[] | "\(.slug) \(.permission)"'` lists the three committees with `push` and `rcf-execs` with `admin`, and the approval policy reads `all_external_contributors`.

- [ ] **Step 4: Push the implementation to `main`.**

Run: `git push origin main`, then `gh run list --workflow deploy.yml --limit 1`.
Expected: the `build` job succeeds. `publish` waits for a runner until Task 6.

- [ ] **Step 5: Add the ruleset on `main`** with `POST repos/robocup-junior/junior-website/rulesets`:
  - target the default branch, enforcement `active`, no bypass actors;
  - rules `deletion`, `non_fast_forward`, `pull_request` (`required_approving_review_count: 1`, `require_code_owner_review: true`) and `required_status_checks` with context `Build and test`.
  
  Check: `gh api repos/robocup-junior/junior-website/rules/branches/main --jq '[.[].type] | sort'` prints `["deletion","non_fast_forward","pull_request","required_status_checks"]`.

### Task 6: Start the stack on s1 and publish once

Run with `ssh root@s1.robocup.org`. Nothing in this task changes what visitors see.

- [ ] **Step 1: Clone and load the image.** On s1, run `git clone https://github.com/robocup-junior/junior-website.git /rcf/junior-website`. Locally, build and load the image with the README commands from Task 3.

  Check: `ssh root@s1.robocup.org docker image inspect junior-gh-runner:2.339.0-r1 --format '{{.Architecture}}'` prints `amd64`.

- [ ] **Step 2: Register the runner.** Put a fresh registration token in `/rcf/junior-website/infra/.env`, then run `docker compose --env-file infra/.env --file infra/compose.yml up -d` from `/rcf/junior-website`. Once registered, blank the token in `.env`.

  Check: `gh api orgs/robocup-junior/actions/runners --jq '.runners[] | select(.name=="junior-website-s1") | [.status, [.labels[].name]]'` shows `online` and the label `robocup-junior-website`. `docker inspect junior-website-runner-1 --format '{{.Config.User}} {{range .Mounts}}{{.Destination}} {{end}}'` shows `1000:1000` with only `/data` and `/publish`.

- [ ] **Step 3: Publish once and check from inside NPM.** Run `gh workflow run deploy.yml --ref main`, then `gh run watch`.

  Check: the run succeeds, `docker exec nginx_proxy_manager curl -sI -H 'Host: junior.robocup.org' http://junior-site/` returns `200`, and `/feed/` returns `301` with `Location: /index.xml`.

- [ ] **Step 4: Check that other refs can't use the runner.** Run `gh workflow run deploy.yml --ref <any other branch>` on a throwaway branch.

  Check: the `publish` job never starts on `junior-website-s1`; it stays queued or fails to find a runner. Cancel the run and delete the branch.

### Task 7: Cutover

Steps marked **(maintainer)** need the NPM admin UI or a person announcing to editors.

- [ ] **Step 1 (maintainer): Freeze WordPress edits and reconcile.**
  - Announce the freeze.
  - List the WordPress pages and posts modified since 2026-11-21: `curl -s 'https://junior.robocup.org/wp-json/wp/v2/pages?per_page=100&orderby=modified&order=desc&_fields=modified,slug'` and the same for `posts`. The OnStage page, modified on 2026-12-13, is known to be among them.
  - Export from the still-public site with the importer as it was before Task 1: `git worktree add /tmp/importer-before-move a618de6 && python3 /tmp/importer-before-move/scripts/import-wordpress.py --output-dir /tmp/wp-export`, then `git worktree remove /tmp/importer-before-move`.
  - Copy each change into `content/` through a pull request and get it merged and published.

- [ ] **Step 2 (maintainer): Create the NPM proxy host** `old-junior.dev.s1.robocup.org`:
  - forward to `website_junior:80`;
  - certificate `npm-3`, Force SSL on;
  - a new access list with basic auth;
  - the custom nginx line `add_header X-Robots-Tag "noindex, nofollow" always;`.

- [ ] **Step 3: Switch in one maintenance window.**
  - Run `docker exec website_junior wp option update home https://old-junior.dev.s1.robocup.org --allow-root` and the same for `siteurl`. If `wp` is not in the image, `UPDATE wp_options SET option_value=… WHERE option_name IN ('home','siteurl')` in its database does the same.
  - **(maintainer)** In NPM, set host 13's forward host to `junior-site`, port `80`, and turn on Force SSL.

- [ ] **Step 4: Check the live site.**
  - `curl -sI https://junior.robocup.org/` returns 200 and is served by nginx with no `x-powered-by: PHP`.
  - `curl -sI https://junior.robocup.org/feed/` returns 301 with `Location: /index.xml`.
  - `curl -sI https://junior.robocup.org/about` returns 301 with `Location: /about/`.
  - `curl -sI http://junior.robocup.org/` returns 301 to `https://`.
  - A PDF under `/wp-content/uploads/` returns 200.
  - `curl -sI https://old-junior.dev.s1.robocup.org/` returns 401.
  - `curl -sI http://old-junior.dev.s1.robocup.org/` returns 301 to `https://`.
  - A browser visit shows up in GoatCounter.

  If any check fails, roll back: set host 13 back to `website_junior`, and set `home` and `siteurl` back to `https://junior.robocup.org`.

- [ ] **Step 5: Turn off GitHub Pages** with `gh api -X DELETE repos/robocup-junior/junior-website/pages`, and end the WordPress freeze announcement by saying where content is now edited.
