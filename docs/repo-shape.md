# Standard repo shape

What a repo in the fleet looks like: which workflow files it carries, what each one does, and the conventions
that make them uniform. [ci-templates.md](ci-templates.md) catalogues the reusable workflows and composite
actions a repo builds this from; this page says how they are put together. The shape was settled during
tnoff/docker-apps#1651, with tnoff/s3-client as the reference implementation (its `ci.yml`, `cd.yml` and
`scheduled.yml` are the files to copy from).

Some of the shape is enforced outside the repo, not by anything written here:

| What | Where it is enforced |
|---|---|
| The `CI result` required check, auto-merge default, branch rulesets and bypass actors | tnoff/terraform `infra/repos.tf` |
| Which repos may publish TechDocs or push images | tnoff/terraform `oci/` and `trust/` (OIDC trust rules) |
| Pins are full SHAs; callers match their callees | `check-action-pins`, `check-workflow-contracts` |

## Files in every repo

| File | Purpose |
|---|---|
| `.github/workflows/ci.yml` | Pull request checks |
| `.github/workflows/cd.yml` | Everything that runs after a push to `main` |
| `.github/workflows/scheduled.yml` | Weekly maintenance, and the manual entry point |
| `.github/workflows/notify-failure.yml` | Discord alert when a non-PR run fails. Stays its own file because a `workflow_run` trigger needs one |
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
| Fork | duckdb-httpfs, terraform-provider-github | Library shape; TechDocs publishes the fork's own pages |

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
- Runners are `ubuntu-26.04`. The two lightest PR jobs, `Detect what changed` and `CI result`, are on
  `ubuntu-slim` as a trial in tnoff/terraform, tnoff/docker-apps and tnoff/s3-client (tnoff/docker-apps#1872).
  `ubuntu-slim` has no Docker, `sudo` or `container:`, so anything using those stays on `ubuntu-26.04`.
- Read **every** file in `.github/workflows/` before deleting any. Image repos hide push and bump jobs in files
  named `release.yml` or similar.
- Never force-push.
- Images run on ARM64 (OKE Ampere A1). Flag any base image that is amd64-only.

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
7. Read the repo's own `AGENTS.md` and `README.md`, then run its own lint and tests from its virtualenv.
8. After merging, confirm the first `cd.yml` run: the gated jobs are skipped when they should be, and TechDocs
   published.
