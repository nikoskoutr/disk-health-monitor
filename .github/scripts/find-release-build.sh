#!/usr/bin/env bash
# Print the run ID of a successful, same-commit main push with a live artifact.
# Only this repository's CI can supply release binaries.
set -euo pipefail

commit_sha="${1:?Expected release commit SHA}"
attempts="${2:-90}"
interval="${3:-30}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
artifact="DiskHealthMonitor-macOS-Universal"

for ((attempt=1; attempt<=attempts; attempt++)); do
    runs="$(gh api --method GET "repos/$repo/actions/workflows/ci-release.yml/runs" \
        -f branch=main -f event=push -f status=success -f head_sha="$commit_sha" -f per_page=100)"
    # Recheck provenance explicitly rather than trusting API filters.
    run_ids="$(jq -r --arg sha "$commit_sha" --arg repo "$repo" '
        .workflow_runs[] | select(
            .head_sha == $sha and .head_branch == "main" and
            .event == "push" and .status == "completed" and
            .conclusion == "success" and .head_repository.full_name == $repo
        ) | .id' <<< "$runs")"
    while IFS= read -r run_id; do
        [[ -n "$run_id" ]] || continue
        artifacts="$(gh api --method GET "repos/$repo/actions/runs/$run_id/artifacts" -f per_page=100)"
        if jq -e --arg name "$artifact" '
            any(.artifacts[]; .name == $name and .expired == false)
        ' <<< "$artifacts" >/dev/null; then
            printf '%s\n' "$run_id"
            exit 0
        fi
    done <<< "$run_ids"

    if ((attempt < attempts)); then
        echo "Waiting for verified main build of $commit_sha ($attempt/$attempts)" >&2
        sleep "$interval"
    fi
done

echo "No verified main build with an unexpired artifact exists for $commit_sha. Rerun the matching main CI build, then retry this tag workflow." >&2
exit 1
