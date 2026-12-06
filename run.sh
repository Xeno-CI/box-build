#!/usr/bin/env bash
set -euo pipefail

say() { printf 'box-build: %s\n' "$*" >&2; }

if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
  say "this job has no OIDC token. Add to the workflow or job: permissions: { contents: read, id-token: write }. Pull requests from forks never get one."
  exit 2
fi

case "$BOX_CI_COMMAND" in
  test|build|ship) ;;
  *) say "command is test, build or ship (got: $BOX_CI_COMMAND)"; exit 2 ;;
esac

if ! command -v box >/dev/null 2>&1; then
  curl -fsSL "${BOX_API%/api}/install.sh" | sh >&2
  export PATH="$HOME/.local/bin:$PATH"
fi

BOX_TOKEN="$(box ci oidc --account "$BOX_CI_ACCOUNT")"
echo "::add-mask::$BOX_TOKEN"
export BOX_TOKEN

args=("$BOX_CI_COMMAND" --path "$BOX_CI_PATH" --json)
[ -z "${BOX_CI_WORKSPACE:-}" ] || args+=(--workspace "$BOX_CI_WORKSPACE")
[ -z "${BOX_CI_SCHEME:-}" ] || args+=(--scheme "$BOX_CI_SCHEME")
[ -z "${BOX_CI_XCODE:-}" ] || args+=(--xcode "$BOX_CI_XCODE")
[ "$BOX_CI_WAIT" = "true" ] || args+=(--detach)

out="$RUNNER_TEMP/box-events.jsonl"
run_once() {
  set +e
  box "${args[@]}" | tee "$out" | jq -rj --unbuffered 'select(.t == "log") | .line | if endswith("\n") then . else . + "\n" end'
  local rc=${PIPESTATUS[0]}
  set -e
  return "$rc"
}

rc=0
run_once || rc=$?
if [ "$rc" = 3 ]; then
  say "the Mac job ended on box's side; running it once more (a job that failed on our side is not charged)"
  rc=0
  run_once || rc=$?
fi

result="$(jq -c 'select(.t == "result")' "$out" 2>/dev/null | tail -1)"
job="$(jq -r '.job.id // .job // empty | strings' <<<"${result:-null}")"
billed="$(jq -r '.billed_seconds // empty' <<<"${result:-null}")"
amount="$(jq -r '.amount_usd // empty' <<<"${result:-null}")"
{
  echo "job=$job"
  echo "billed_seconds=${billed:-0}"
} >> "$GITHUB_OUTPUT"

{
  echo "### box $BOX_CI_COMMAND"
  echo
  echo "| job | Mac seconds | cost (USD) | exit |"
  echo "|---|---|---|---|"
  echo "| ${job:--} | ${billed:-0} | ${amount:--} | $rc |"
} >> "$GITHUB_STEP_SUMMARY"

if [ "$BOX_CI_WAIT" != "true" ]; then
  say "submitted ${job:-the job} without waiting; this step fails on purpose so a submission is never read as a pass"
  exit 1
fi

if [ "$rc" != 0 ]; then
  first="$(jq -r 'select(.t == "log") | .line' "$out" 2>/dev/null | grep -m1 -E 'error:|\*\* (BUILD|TEST) FAILED|Testing failed|fatal error' || true)"
  [ -z "$first" ] || echo "::error title=box $BOX_CI_COMMAND failed::$first"
fi
exit "$rc"
