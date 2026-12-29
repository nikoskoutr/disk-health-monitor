#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH"
export GITHUB_REPOSITORY="owner/repo"
export EXPECTED_SHA="87db67a097217b1fd065b65b321fadadf9f77f6b"
export TEST_CASE=matching

cat > "$tmp/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == *'actions/workflows/ci-release.yml/runs'* ]]; then
  jq -n --arg sha "$EXPECTED_SHA" --arg repo "$GITHUB_REPOSITORY" '
    {workflow_runs: [
      {id:1,head_sha:"different",head_branch:"main",event:"push",status:"completed",conclusion:"success",head_repository:{full_name:$repo}},
      {id:2,head_sha:$sha,head_branch:"feature",event:"push",status:"completed",conclusion:"success",head_repository:{full_name:$repo}},
      {id:3,head_sha:$sha,head_branch:"main",event:"pull_request",status:"completed",conclusion:"success",head_repository:{full_name:$repo}},
      {id:4,head_sha:$sha,head_branch:"main",event:"push",status:"completed",conclusion:"failure",head_repository:{full_name:$repo}},
      {id:5,head_sha:$sha,head_branch:"main",event:"push",status:"completed",conclusion:"success",head_repository:{full_name:"other/fork"}},
      {id:6,head_sha:$sha,head_branch:"main",event:"push",status:"completed",conclusion:"success",head_repository:{full_name:$repo}},
      {id:7,head_sha:$sha,head_branch:"main",event:"push",status:"completed",conclusion:"success",head_repository:{full_name:$repo}}
    ]}'
elif [[ "$*" == *'actions/runs/6/artifacts'* ]]; then
  printf '%s\n' '{"artifacts":[{"id":66,"name":"DiskHealthMonitor-macOS-Universal","expired":true}]}'
elif [[ "$*" == *'actions/runs/7/artifacts'* ]]; then
  if [[ "$TEST_CASE" = matching ]]; then
    printf '%s\n' '{"artifacts":[{"id":77,"name":"DiskHealthMonitor-macOS-Universal","expired":false}]}'
  else
    printf '%s\n' '{"artifacts":[{"id":78,"name":"other-artifact","expired":false}]}'
  fi
else
  printf 'Unexpected API lookup: %s\n' "$*" >&2
  exit 2
fi
MOCK
chmod +x "$tmp/gh"

script="$repo_root/.github/scripts/find-release-build.sh"
result="$(bash "$script" "$EXPECTED_SHA" 1 0)"
[[ "$result" = 7 ]] || { echo "Expected matching unexpired same-commit main run 7; got $result" >&2; exit 1; }
export TEST_CASE=missing
if bash "$script" "$EXPECTED_SHA" 1 0 >"$tmp/result" 2>"$tmp/error"; then
  echo "Missing expected artifact must fail closed" >&2
  exit 1
fi
[[ ! -s "$tmp/result" ]]
grep -q 'No verified main build' "$tmp/error"
echo "Release artifact lookup tests passed"
