#!/usr/bin/env bash
# Contract test: every `required: true` input of every reusable workflow must
# be passed by every example that calls it.
#
#   scripts/lint/check-examples.sh
#
# WHY THIS EXISTS. rook-ci has no policy defaults, so a required input is a
# promise the caller must keep. The moment someone adds a required input, the
# examples stop being valid -- and the examples are what consumers copy. This
# job fails the PR that adds the input, in the repo that adds it, which is the
# only place the fix is cheap.
#
# It is a deliberately dumb indentation-based parser, not a YAML parser: it
# only ever reads this repo's own files, whose formatting shfmt and actionlint
# already police. If it starts producing false positives, fix the formatting.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/common.sh"

CI_REPO="${CI_REPO:-subhamkrai/test-centralised-ci}"
WF_DIR=".github/workflows"
EX_DIR="examples"

status=0

# required_inputs <workflow.yml> -> one input name per line
required_inputs() {
  awk '
    /^      [a-z0-9-]+:[[:space:]]*$/ { key = $1; sub(":", "", key) }
    /^        required:[[:space:]]*true/ { if (key != "") print key }
  ' "$1"
}

# Compare one call site against the workflow it calls.
verify() {
  local example="$1" wf="$2" line_no="$3"
  shift 3
  local -a passed=("$@")

  local wf_file="${WF_DIR}/${wf}.yml"
  if [[ ! -f "$wf_file" ]]; then
    err "${example}:${line_no}: calls ${wf}.yml, which does not exist in ${WF_DIR}/"
    status=1
    return
  fi

  local req missing=()
  while IFS= read -r req; do
    [[ -n "$req" ]] || continue
    local found=0 p
    for p in "${passed[@]}"; do
      [[ "$p" == "$req" ]] && {
        found=1; break
      }
    done
    ((found)) || missing+=("$req")
  done < <(required_inputs "$wf_file")

  if ((${#missing[@]})); then
    err "${example}:${line_no}: call to ${wf}.yml is missing required input(s): ${missing[*]}"
    status=1
  fi
}

shopt -s nullglob
examples=("${EX_DIR}"/*.yml "${EX_DIR}"/*.yaml)
shopt -u nullglob

if ((${#examples[@]} == 0)); then
  die "no example callers found in ${EX_DIR}/"
fi

for example in "${examples[@]}"; do
  current_wf=""
  current_line=0
  passed=()
  lineno=0

  while IFS= read -r line; do
    lineno=$((lineno + 1))

    if [[ "$line" =~ uses:[[:space:]]*${CI_REPO}/\.github/workflows/([a-z0-9-]+)\.yml@ ]]; then
      [[ -n "$current_wf" ]] && verify "$example" "$current_wf" "$current_line" "${passed[@]}"
      current_wf="${BASH_REMATCH[1]}"
      current_line=$lineno
      passed=()
      continue
    fi

    [[ -n "$current_wf" ]] || continue

    if [[ "$line" =~ ^[[:space:]]{6}([a-z0-9-]+): ]]; then
      passed+=("${BASH_REMATCH[1]}")
    elif [[ "$line" =~ ^[[:space:]]{0,3}[a-zA-Z] ]]; then
      # dedented out of the job: end of this call site
      verify "$example" "$current_wf" "$current_line" "${passed[@]}"
      current_wf=""
      passed=()
    fi
  done <"$example"

  [[ -n "$current_wf" ]] && verify "$example" "$current_wf" "$current_line" "${passed[@]}"
done

if ((status == 0)); then
  log "all ${#examples[@]} example(s) pass every required input"
fi
exit "$status"
