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

BOX_CLI_VERSION=0.1.57
BOX_CLI_TGZ_SHA256=a12842985c48cabd9052ad39b01d5b9c4eef79ad824fe3847820199370591e9c

install_box() {
  local os cpu dir tgz
  case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) say "box runs on Linux and macOS runners (got $(uname -s))"; exit 2 ;; esac
  case "$(uname -m)" in x86_64|amd64) cpu=x86_64 ;; arm64|aarch64) cpu=arm64 ;; *) say "box runs on x64 and arm64 (got $(uname -m))"; exit 2 ;; esac
  dir="$RUNNER_TEMP/box-cli-$BOX_CLI_VERSION"
  tgz="$dir/box.tgz"
  mkdir -p "$dir" "$HOME/.local/bin"
  curl -fsSL --retry 3 "https://registry.npmjs.org/@xenoci/box/-/box-$BOX_CLI_VERSION.tgz" -o "$tgz"
  if ! echo "$BOX_CLI_TGZ_SHA256  $tgz" | sha256sum -c --status 2>/dev/null && ! echo "$BOX_CLI_TGZ_SHA256  $tgz" | shasum -a 256 -c --status 2>/dev/null; then
    say "the box $BOX_CLI_VERSION package does not match its pinned sha256; not running it"
    exit 3
  fi
  tar -xzf "$tgz" -C "$dir" "package/vendor/box-$os-$cpu"
  install -m 755 "$dir/package/vendor/box-$os-$cpu" "$HOME/.local/bin/box"
  export PATH="$HOME/.local/bin:$PATH"
}

if ! command -v box >/dev/null 2>&1; then
  install_box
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

box_error() { jq -c 'select(.ok == false and .status != null)' "$out" 2>/dev/null | tail -1; }

rc=0
run_once || rc=$?
if [ "$rc" = 3 ]; then
  refused="$(box_error)"
  status="$(jq -r '.status // empty' <<<"${refused:-null}")"
  if [ -n "$refused" ] && [ "${status:-0}" -lt 500 ]; then
    say "box refused the job ($(jq -r '.code' <<<"$refused"), HTTP $status): $(jq -r '.error' <<<"$refused")"
    echo "::error title=box refused the job::$(jq -r '.error' <<<"$refused")"
  else
    say "the Mac job ended on box's side; running it once more (a job that failed on our side is not charged)"
    rc=0
    run_once || rc=$?
  fi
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
  [ -z "$job" ] || { echo; echo "Logs and outputs stay with the box job: \`box results $job\`"; }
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
