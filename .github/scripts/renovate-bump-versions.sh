#!/usr/bin/env bash
# Renovate postUpgradeTasks command: raise versions/<name>.version (patch) for
# every reusable workflow the update has just edited in the working tree.
#
# Why: a Renovate pin bump (e.g. actions/upload-artifact) edits
# .github/workflows/<name>.yml, and check-versions.sh then fails the PR because
# the workflow's version file did not move. This does the bump Renovate cannot.
#
# It also carries a changed input default into the generated reference doc (docs/workflows/<name>.md,
# docs/actions/<short>.md). The `generate-workflow-docs` pre-commit hook rebuilds those from the workflow with actdocs
# (a Docker image), and Renovate's post-upgrade task runs in a container with no Docker, so a bump of a pinned tool
# default (@techdocs/cli, oci-cli, python) would otherwise fail the hook on its own PR. Only the Default cell of the
# row whose input changed is rewritten; anything else the generator would change is still left to the hook.
#
# Runs against an uncommitted tree on top of the base branch, so HEAD holds the
# base version. Idempotent: a version file already modified in the tree is left
# alone, so a re-run never double-bumps.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

git diff --name-only HEAD -- '.github/workflows/*.yml' 'actions/*/action.yml' | while read -r wf; do
  [ -f "${wf}" ] || continue  # deleted workflow or action
  case "${wf}" in
    actions/*/action.yml)
      # composite action actions/<short>/action.yml -> versions/action-<short>.version
      name="action-$(basename "$(dirname "${wf}")")" ;;
    *)
      grep -q '^  workflow_call:' "${wf}" || continue
      name=$(basename "${wf}" .yml) ;;
  esac
  vfile="versions/${name}.version"

  if [ ! -f "${vfile}" ]; then
    echo "skip ${wf}: no ${vfile}" >&2
    continue
  fi
  if ! git diff --quiet HEAD -- "${vfile}"; then
    echo "skip ${vfile}: already modified"
    continue
  fi

  old=$(tr -d '[:space:]' < "${vfile}")
  new=$(printf '%s\n' "${old}" | awk -F. 'NF==3 {print $1"."$2"."$3+1; next} {exit 1}') || {
    echo "::error file=${vfile}::cannot parse '${old}' as MAJOR.MINOR.PATCH" >&2
    exit 1
  }
  printf '%s\n' "${new}" > "${vfile}"
  echo "bumped ${vfile}: ${old} -> ${new}"
done

# --- Reference docs -----------------------------------------------------------------------------------------------

# Prints "<input>\t<default>" for every input of the workflow_call trigger (or of a composite action) that has a
# default, with the surrounding YAML quotes removed. Reads the YAML on stdin; kind is "workflow" or "action".
input_defaults() {
  awk -v kind="$1" -v q="'" '
    BEGIN { base = (kind == "action") ? 0 : 4; ev = (kind == "action") ? "workflow_call" : ""; ins = 0 }
    function indent(l) { match(l, /^ */); return RLENGTH }
    /^[[:space:]]*(#.*)?$/ { next }
    {
      n = indent($0)
      if (kind == "workflow" && n == 2 && $0 ~ /^  [A-Za-z_]+:/) { ev = $1; sub(/:.*/, "", ev); ins = 0 }
      if (ins && n <= base) ins = 0
      if (ev == "workflow_call" && n == base && $0 ~ /^ *inputs:[[:space:]]*$/) { ins = 1; name = ""; next }
      if (!ins) next
      if (n == base + 2 && $0 ~ /^ *[A-Za-z0-9_-]+:[[:space:]]*$/) { name = $1; sub(/:$/, "", name); next }
      if (n == base + 4 && name != "" && $0 ~ /^ *default:/) {
        v = $0; sub(/^ *default:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v)
        c = substr(v, 1, 1)
        if ((c == q || c == "\"") && length(v) >= 2 && substr(v, length(v), 1) == c) v = substr(v, 2, length(v) - 2)
        printf "%s\t%s\n", name, v
      }
    }'
}

# Replaces the Default cell (`old`) of input <name>'s row in <doc> with `new`. The cell is the LAST "| `old` |" on the
# row, so a description or type that happens to quote the same text is left alone. Returns 1 when nothing matched.
rewrite_default() {
  local doc="$1" name="$2" old="$3" new="$4" tmp
  tmp="$(mktemp)"
  if awk -v name="${name}" -v old="| \`${old}\` |" -v new="| \`${new}\` |" '
      BEGIN { hit = 0 }
      {
        split($0, c, /[[:space:]]*\|[[:space:]]*/)
        if (c[2] == name) {
          i = 0; p = 0
          while ((q = index(substr($0, p + 1), old)) > 0) { p += q; i = p; p += length(old) - 1 }
          if (i > 0) { $0 = substr($0, 1, i - 1) new substr($0, i + length(old)); hit = 1 }
        }
        print
      }
      END { exit hit ? 0 : 1 }' "${doc}" > "${tmp}"; then
    cat "${tmp}" > "${doc}"
    rm -f "${tmp}"
    return 0
  fi
  rm -f "${tmp}"
  return 1
}

git diff --name-only HEAD -- '.github/workflows/*.yml' 'actions/*/action.yml' | while read -r wf; do
  [ -f "${wf}" ] || continue
  case "${wf}" in
    actions/*/action.yml)
      kind=action
      doc="docs/actions/$(basename "$(dirname "${wf}")").md" ;;
    *)
      kind=workflow
      doc="docs/workflows/$(basename "${wf}" .yml).md" ;;
  esac
  [ -f "${doc}" ] || continue

  old_defaults="$(git show "HEAD:${wf}" | input_defaults "${kind}")"
  new_defaults="$(input_defaults "${kind}" < "${wf}")"
  while IFS=$'\t' read -r name new; do
    [ -n "${name}" ] || continue
    old="$(printf '%s\n' "${old_defaults}" | awk -F'\t' -v n="${name}" '$1 == n { print $2; exit }')"
    if [ -z "${old}" ] || [ "${old}" = "${new}" ]; then
      continue
    fi
    if rewrite_default "${doc}" "${name}" "${old}" "${new}"; then
      echo "updated ${doc}: ${name} default ${old} -> ${new}"
    elif rewrite_default "${doc}" "${name}" "${new}" "${new}"; then
      :  # a re-run: the doc already carries the new default
    else
      echo "warn ${doc}: no row for ${name} with default ${old}; the pre-commit hook will regenerate it" >&2
    fi
  done <<< "${new_defaults}"
done
