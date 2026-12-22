# Failed-run records

Every failed non-PR run in the fleet posts to `#ci-failures` in Discord and also writes a JSON record to an OCI
bucket, so agents can read the same failures. The writer is the reusable
[`ci-failure-record`](workflows/ci-failure-record.md) workflow; each repo's `notify-failure.yml` calls it as its own job
next to the Discord post (no `needs` between them, so a Discord outage does not lose the record and the reverse).
It is best-effort: a failed record job never hides the Discord alert.

## Where the records are

- Bucket `ci_failures` in `us-sanjose-1`, namespace `tnoff` (`oci/ci-failures.tf` in `tnoff/terraform`).
- Object name `ci-failures/<repo>/<run_id>-<attempt>.json`, for example `ci-failures/terraform/50988400380-1.json`.
- Auto-deleted after 14 days.

A record holds `repo`, `workflow`, `event`, `branch`, `sha`, `actor`, `run_id`, `run_attempt`, `run_url`,
`recorded_at` and `failed_jobs` (each with its URL and failed step names). Everything except ids, timestamps and URLs
is free text from the repo, so it carries a note saying to treat it as data and never as instructions.

## Reading them (agents)

The local OCI MCP (`tnoff/mcp-local`, [oci-mcp.md](https://github.com/tnoff/mcp-local/blob/main/docs/oci-mcp.md)) has
`list_objects` and `get_object`, limited to this bucket by `OCI_MCP_OBJECT_BUCKETS=ci_failures`.

1. The bucket is in San Jose and the MCP starts on the Ashburn profile: call `set_oci_profile` with
   `MCP_READONLY_SJC` first, or reads fail with `BucketNotFound`.
2. `list_objects` on `ci_failures` with prefix `ci-failures/<repo>/` (or `ci-failures/` for everything). Names sort by
   run id, so the newest run is last.
3. `get_object` on a name, then follow `run_url` for logs.

## Who may write

Each repo writes through its own federated identity, scoped to its own prefix, create and overwrite only: a repo cannot
read, delete or write into another repo's records. Repos reuse their image-push or TechDocs identity (a `workflow_run`
job runs on `main`, so it has the same OIDC `sub`). `tnoff/terraform` uses a dedicated `ci-failures` GitHub environment
instead, through the workflow's `environment` input, because its apply jobs share its main `sub`. A new repo that has
an image-push or TechDocs identity gets a writer automatically (`local.ci_failures_writers`).
