# Standard repo shape

What a repo in the fleet looks like: which workflow files it carries, what each one does, and the conventions
that make them uniform. [ci-templates.md](ci-templates.md) catalogues the reusable workflows and composite
actions a repo builds this from; this page says how they are put together. The shape was settled during
tnoff/docker-apps#1651, with tnoff/s3-client as the reference implementation (its `ci.yml`, `cd.yml` and
`scheduled.yml` are the files to copy from).

Some of the shape is enforced outside the repo, not by anything written here:

| What | Where it is enforced |
|---|---|
| The `CI result` required check, auto-merge default, branch rulesets, bypass actors and the approval count | tnoff/terraform `infra/repos.tf` and the `github/repo` module in tnoff/terraform-modules |
| Which repos may publish TechDocs or push images | tnoff/terraform `oci/` and `trust/` (OIDC trust rules) |
| Pins are full SHAs; callers match their callees | `check-action-pins`, `check-workflow-contracts` |

Private repos are the exception to the first row. GitHub rulesets need a public repo or a paid plan, so a private
repo (tnoff/docker-apps, tnoff/terraform) has no ruleset: `CI result` is not required there, auto-merge is off,
and a failing PR can be merged. The module only creates a ruleset when the repo is public. The rest of the shape
applies unchanged. A ruleset appears only if the repo is made public (docker-apps cannot be; its contents are moving to a new repo).

## Files in every repo

| File | Purpose |
|---|---|
| `.github/workflows/ci.yml` | Pull request checks |
| `.github/workflows/cd.yml` | Everything that runs after a push to `main` |
| `.github/workflows/scheduled.yml` | Weekly maintenance, and the manual entry point |
| `.github/workflows/notify-failure.yml` | Discord alert when a non-PR run fails. Stays its own file because a `workflow_run` trigger needs one |
| `.github/CODEOWNERS` | `* @tnoff`, in every repo (see [CODEOWNERS](#codeowners)) |
| `renovate.json` | Extends the shared presets (see [Renovate](#renovate)) |
| `catalog-info.yaml` | Backstage entity, with `backstage.io/techdocs-ref: dir:.` |
| `mkdocs.yml` and `docs/` | TechDocs (see [TechDocs prerequisite](#techdocs-prerequisite)) |
| `VERSION`, `CHANGELOG.md`, `changelog.d/` | Release state (see [Releases](#releases)) |
| `README.md`, `AGENTS.md`, `DEVELOPMENT.md`, `CONTRIBUTING.md` | `docs/` links to these rather than copying them |

Exceptions are deliberate and recorded where they differ:

- A repo with a public smoke probe keeps it as its own `smoke-public.yml` (magic-mirror-docker, hathor,
  personal-website, eastbay). It runs every 15 minutes and is dispatched from a cluster CronJob, so folding it
  into `scheduled.yml` would either run every weekly job on each probe or need every job gated on an exact cron
  string, which breaks silently when a cron is edited.
- tnoff/terraform keeps `apply*.yml`, `plan-stack.yml` and `techdocs-publish.yml`: the OCI trust rules key on
  the `job_workflow_ref` of each apply workflow, and `plan-stack.yml` is what keeps a stack's plan holding only
  its own secrets.
- tnoff/github-workflows is the library, so its own callers are `self-ci.yml`, `self-cd.yml` and
  `self-scheduled.yml` (see [AGENTS.md](AGENTS.md)).

## ci.yml (pull requests)

| Job | What it does |
|---|---|
| `Detect what changed` | Emits one flag per group (`tests`, `spellcheck`, `workflows`, plus `image` or `shellcheck` where the repo has them) from a path allow-list. An empty diff runs everything. A git error fails the job rather than skipping |
| `Secrets and workflow contracts` | One runner, through the composite actions: secret scan always, contracts check when `.github/` changes. Small repo-specific checks join as steps |
| `Spellcheck` | The containerized reusable workflow, gated on `README.md`, `.spellcheck/` and `.github/` |
| `Tests (3.13/3.14/3.15)` | A matrix over interpreters using the `tox` composite action. Changed-lines coverage (`diff_cover`) runs on the highest interpreter only. PRs restore the `.tox` cache and never save it |
| `Build and scan image` | Image repos only: the reusable `docker-build-check` (it needs a Docker daemon), run when image inputs change. Never a required check |
| `Bump version` | Only on `renovate/dev-*` branches |
| `CI result` | `if: always()`, fails only on failure or cancellation. **The only required status check** |

Gate with job-level `if:`, never a workflow-level `paths:` filter. A skipped job counts as success, but a
workflow that never starts leaves the required check pending and blocks the PR forever.

## cd.yml (push to main)

One run per merge. A `release` job starts with a `Scope of the push` step that diffs `before..after` into flags
(a previous head that is not in the clone, such as after a force push, does everything). Reference:
[s3-client's `cd.yml`](https://github.com/tnoff/s3-client/blob/main/.github/workflows/cd.yml).

- **Release**, only when `VERSION` changed: `assemble-changelog` (changelog App), `tag` (CI App) and `release`,
  all in this one run. The fold commit carries the skip-CI marker so it starts no second run, and `tag` tags the
  checked-out HEAD, which is the fold commit.
- **Mirror dispatch** on every push, last, `if: ${{ !cancelled() }}`.
- **TechDocs**, a separate job calling `techdocs-publish-oidc`, only when the docs scope matched.
- **Tox cache**, a separate matrix job, only when `pyproject.toml` or `tox.ini` changed. The cache key has no
  fallback, so a dependency change must rebuild it.
- **Image repos**: `push-image` (OIDC push to OCIR) and `trigger-bump` (a pin PR in docker-apps) only when
  `VERSION` changed **and** an image input changed. The image and the version go together.
- `concurrency: {group: cd, cancel-in-progress: false}`.

The pushes are made by GitHub Apps rather than `GITHUB_TOKEN` because the branch ruleset names them as bypass
actors. OCIR and TechDocs trust is keyed on repo and `refs/heads/main`, not on a workflow file, which is why the
steps can live together in `cd.yml`.

## scheduled.yml

- The cron runs everything: Renovate, branch cleanup and a full tox run on every interpreter.
- A manual dispatch defaults to Renovate only. Other jobs are opt-in inputs: `branch_cleanup` (boolean) and
  `tox` (`off`, `cache` or `full`).
- **The cron is the repo's own slot, not a shared one**, so the fleet does not start every weekly run at once.
  The slot is derived from the repo name: `md5(name)` gives the minute (hex digits 0-1 mod 60), the hour
  (digits 2-3 mod 24) and the day of week (digits 4-5 mod 7). The formula is `weekly_schedules` in tnoff/terraform
  `infra/repos.tf`; copy the result into `scheduled.yml` (`playball` is `12 11 * * 6`, `duckdb-httpfs` is
  `39 15 * * 1`). A second cron for a second job is how forks used to run their upstream checks; do not add one.

## CODEOWNERS

Every repo has `.github/CODEOWNERS` containing `* @tnoff` (checked across all 25, forks included).

Its job is notification: GitHub requests a review from the owner on every PR, so the maintainer is tagged on
Renovate's PRs and release PRs. This works with no approval required (recent Renovate PRs in s3-client,
github-workflows and hathor all carry `tnoff` as a requested reviewer, requested by the CI App).

It is **not a merge gate**, and it is not meant to be. How many approvals a PR needs is set in the branch ruleset,
by `required_approving_review_count` on the `github/repo` module (default `0`, not set in `infra/repos.tf`). The
module derives `require_code_owner_review` from that count, so the gate turns on only if the count is raised.
Before raising it, plan for two things:

- A solo maintainer cannot approve their own PR, so their PRs would fall through to the repo admin's ruleset
  bypass.
- A bot's PR (Renovate) is unaffected, since the owner approving it is not a self-approval.

New repos get the file from the [scaffold](#starting-a-new-repo). Do not list a second owner or a team without deciding whether it
should also gate merges, since once the count is above zero a listed owner who cannot approve would block the PR.

## Releases

- `VERSION` is the single switch. No bump means no tag, no release and no image push; the changelog fragments
  wait in `changelog.d/` for the next bump.
- A fragment needs a `VERSION` bump in the same PR (see
  [Changelog fragments and versions](ci-templates.md#changelog-fragments-and-versions)).
- **CI-only PRs get neither a fragment nor a bump.** A fragment without a bump fails the fold on `main`.
- Never put the literal skip-CI token in a commit message, PR title or PR body. It skips PR CI, and on `main` it
  can skip the release.

## Renovate

Repos extend the shared presets (`default-github`, plus `python` for Python repos; see
[Renovate presets](ci-templates.md#renovate-presets)).

- **One `ci tooling` group** on the `test-` branch prefix holds everything that is not running code: GitHub
  Actions, pre-commit hooks, the tnoff/github-workflows pins and (Python preset) test and lint dependencies. It
  never bumps `VERSION`.
- **Running-code dependencies stay split** under `dev-`. They bump `VERSION`, release and, for image repos,
  push the image.
- **Dockerfile base images are digest-pinned** (`FROM image:tag@sha256:...`). A publisher refreshing a floating tag in
  place is then a normal `test-` update PR: it never bumps `VERSION`, so the new base reaches the image with the repo's next release. Pair it with an
  `apk upgrade` / `apt-get upgrade` in the Dockerfile for the window where the base tag itself lags the distro repos.
- A group's branch is its prefix plus a slug, so members with different prefixes split into separate PRs. Check
  a repo's own `renovate.json` for branch-prefix rules that fight the group.
- Every repo gates the bump on `startsWith(github.head_ref, 'renovate/dev-')`.

## TechDocs prerequisite

A repo is not on the standard shape until it publishes TechDocs, because `cd.yml` has a `Publish TechDocs` job.
Forks included. In order:

1. `mkdocs.yml` (nav: Home/README, Development, Agents/Conventions, Contributing; the `techdocs-core` plugin) and
   `docs/`. Reuse existing markdown by symlinking (`docs/README.md` to `../README.md`) and keep links between
   pages relative.
2. `backstage.io/techdocs-ref: dir:.` in `catalog-info.yaml`.
3. A publisher identity in tnoff/terraform `oci/techdocs-publishers.tf` (`techdocs_only_publishers`, with the
   repo id from `gh api repos/tnoff/<repo> --jq .id`). Image repos already in `ocir_pushers` use
   `techdocs_publishers` instead.
4. The token-exchange values on the repo: `local.oidc_ocir_secrets` and `local.oidc_ocir_variables` in the
   repo's module in `infra/repos.tf`.
5. Enable the immutable OIDC subject **before** the apply:
   `gh api -X PUT repos/tnoff/<repo>/actions/oidc/customization/sub -F use_default=true -F use_immutable_subject=true`.
6. Apply `oci`, then `trust`, then `infra`, and only then merge the docs PR (its merge runs the first publish).
7. The `cd.yml` docs scope must match `docs/`, `mkdocs.yml`, `catalog-info.yaml` **and** every root page that
   `docs/` symlinks to, or a README edit never republishes.

The publish contract itself is under [TechDocs publish contract](ci-templates.md#techdocs-publish-contract).

## By repo type

| Type | Examples | Differs from the base shape by |
|---|---|---|
| Python library | s3-client, dappertable | Tox matrix, coverage gate, spellcheck, tox-cache job; no image jobs |
| Image service | database-backup, enheduanna, public-transit, discord-bot, hathor | Adds `Build and scan image` in CI and `push-image` plus `trigger-bump` in CD, gated on `VERSION` and image inputs. Several images in one repo get one push and one bump leg each |
| Website | personal-website, eastbay | Image shape plus a `smoke-public.yml` probe |
| Infrastructure | terraform, terraform-admin, docker-apps | Private, so billed. Per-stack plan and apply workflows stay separate; the repo-wide checks are one gated job |
| Fork | playball, MMM-BartTimes, duckdb-httpfs, terraform-provider-github | Library shape plus an upstream-watch job in `scheduled.yml` and a `FORK.md`; see [Forks](#forks) |

## Forks

A fork (playball, MMM-BartTimes, duckdb-httpfs, terraform-provider-github) is a library-shaped repo plus an
upstream watch, so that falling behind upstream raises an alert instead of going unnoticed. It is otherwise on
the standard shape, with TechDocs publishing the fork's own pages (`FORK.md` and the like).

### The upstream watch lives in `scheduled.yml`

- It is a job in `scheduled.yml`, not a workflow or a cron of its own. The weekly cron runs it with Renovate and
  branch cleanup. A manual run defaults to Renovate only, and the watch is an opt-in boolean input
  (`upstream_check` or `upstream_watch`, default `false`).
- The job is gated `github.event_name == 'schedule' || inputs.<name>`.
- Behind upstream **fails the job**. `notify-failure.yml` turns the failed scheduled run into a Discord message,
  which is how a weekly check reaches a human. Write the cause to the step summary and point the error at the
  fix (the `FORK.md` section, or the steps in the job's comment).
- `scheduled.yml` is a fork-only file name, so merging or rebasing onto upstream cannot conflict with it. Keep
  marker files fork-only for the same reason.

### Which watch to use

| Fork style | Marker file | The job fails when | Repos |
|---|---|---|---|
| **Merge-based**: `main` carries our commits and upstream is merged in by hand | `.upstream-sync` holds the last upstream commit merged | upstream's default branch has commits newer than that SHA | playball (`paaatrick/playball` main), MMM-BartTimes (`LostVector/MMM-BartTimes` master) |
| **Release-based**: the fork is a patch set on an upstream release or branch | `.fork-base` holds the upstream release or commit the fork is built on | upstream's latest release is newer than `.fork-base`, or its release branch has moved past it | duckdb-httpfs, terraform-provider-github |

The merge-based watch compares a recorded SHA rather than the two branches, because syncing through a squashed
PR never makes upstream's commits ancestors of `main`, so a branch comparison would report "behind" forever.
Clear a failure by merging upstream into a branch, resolving conflicts and setting `.upstream-sync` to the
upstream SHA in the same change.

Release-based forks add what their upstream makes necessary, all in the same job:

- duckdb-httpfs also asks whether DuckDB's latest release is newer than `.duckdb-version`, because the extension
  loads only into the exact release it was built for. The step summary lists the upstream commits not taken and
  the files both sides changed, which is where conflicts will be. `.fork-branch` names the upstream branch.
- terraform-provider-github asks first whether an upstream **release** now ships the resource the fork exists
  for. If so it says to retire the fork, and that answer wins over "rebase", since there is nothing to rebase
  onto if the fork is about to go away.

### FORK.md

Every fork documents why it exists, what differs from upstream, how to rebase or merge onto upstream, and how to
retire it. The watch's failure message links to those sections by name, so keep the headings stable
(duckdb-httpfs: "Rebasing onto upstream", "A new DuckDB release", "Retiring the fork").

### Repo settings

- **Terraform adopts the fork; it cannot create one.** The fork is made by hand with GitHub's Fork button, and
  the module in `infra/repos.tf` is then imported. A fork of a public repo cannot be private, so forks are
  public.
- GitHub is canonical, so issues are turned on in the fork rather than directed upstream.
- **Merging upstream into `main` is a local merge and push by the repo admin, not a PR.** The ruleset lets the
  admin bypass, but the `github/repo` module disallows merge commits on a PR (`allow_merge_commit = false`), and
  squashing an upstream merge would drop upstream's commit identities. Contributions going back to upstream are
  PRs from branches cut from upstream's default branch.

## Python code structure

Python repos follow the layout in s3-client:

```text
<package>/            importable code
tests/
pyproject.toml        runtime deps, plus a [test] extra that tox installs
tox.ini               env_list py313 py314 py315; one [testenv]
.pylintrc             and .pylintrc.test for the tests
.spellcheck/          pyspelling config
VERSION  CHANGELOG.md  changelog.d/
```

- Static analysis is gated to the newest interpreter with a factor prefix, so it runs once while `pytest` runs
  on every version (see [Tox repos](ci-templates.md#tox-repos)). Move the prefix when a newer interpreter joins
  `env_list`.
- `pytest` runs with `--cov-fail-under=100`, and `diff_cover` on the highest interpreter gates changed lines.

## Conventions

- Composite actions and reusable workflows are SHA-pinned with a `# <name>-vX.Y.Z` comment, and Renovate moves
  the pins.
- Runners are `ubuntu-26.04`, except jobs that only read a diff, call `gh` or post a message, which use the
  1 vCPU `ubuntu-slim` (tnoff/docker-apps#1872): `Detect what changed` and `CI result` in every repo, the
  push-to-main `scope` and `bump` jobs, and ten of the shared workflows by default (the list is in
  [ci-templates.md](ci-templates.md)). `check-workflow-contracts` stays on the standard runner: it needs PyYAML,
  which the slim image does not list. `ubuntu-slim` has no Docker daemon, `sudo` or `container:`, so
  anything using those, plus tox, TechDocs publish and the image jobs, stays on `ubuntu-26.04`.
- Read **every** file in `.github/workflows/` before deleting any. Image repos hide push and bump jobs in files
  named `release.yml` or similar.
- Never force-push.
- Images run on ARM64 (OKE Ampere A1). Flag any base image that is amd64-only.

## Starting a new repo

Python libraries start from a [copier](https://copier.readthedocs.io) template, `scaffold/python-library/` in
tnoff/terraform (see its `scaffold/README.md`). It writes the files in [Files in every repo](#files-in-every-repo)
from tnoff/s3-client, the reference implementation, and a `TERRAFORM.md` listing the other half: the
`infra/repos.tf` module (which gives the repo its `CI result` ruleset and secrets) and, after the first apply,
the TechDocs publisher entry in `oci/techdocs-publishers.tf`.

Limits: libraries only (an image service starts from the library and adds the image jobs by hand, copying
database-backup), no `copier update` for existing repos, and the template's workflow pins are refreshed by hand
until a new repo's first Renovate run catches them up. When the shape changes, change the template in the same
sweep.

## Adopting the shape in a repo

1. Inventory the workflow files, triggers and anything repo-specific (Docker, `container:`, `sudo`, OIDC,
   environments).
2. Complete the [TechDocs prerequisite](#techdocs-prerequisite).
3. Fold the separate workflows into `ci.yml`, `cd.yml` and `scheduled.yml`. Check what a single file loses:
   per-workflow `paths:` filters (use the change-detection job), per-workflow `concurrency` groups, and
   `paths-ignore` skips of a whole run.
4. Collapse the lint-style PR checks into one job and keep tests as a matrix, with one `CI result` gate.
5. Compare the repo's `renovate.json` with the presets and remove rules that split the `ci tooling` group.
6. If a check was renamed or removed, change the ruleset in `infra/repos.tf` in the same rollout.
7. Forks: add the upstream watch to `scheduled.yml` (no cron of its own), the marker file and `FORK.md`.
8. Read the repo's own `AGENTS.md` and `README.md`, then run its own lint and tests from its virtualenv.
9. After merging, confirm the first `cd.yml` run: the gated jobs are skipped when they should be, and TechDocs
   published.
