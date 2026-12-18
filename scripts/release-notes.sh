#!/usr/bin/env bash
# Writes Markdown release notes for the commits since the previous release tag
# to stdout. Summarizes them with Claude via the Anthropic Messages API, and
# falls back to a plain list of commit subjects if that is off or fails.
#
# Usage: scripts/release-notes.sh <previous-tag|""> <new-tag>
#   previous-tag  Last v*-build.* tag. Empty means "all commits up to HEAD".
#   new-tag       Tag being released (used in the prompt and compare link).
#
# Env:
#   ANTHROPIC_API_KEY   API key. Without it the commit list is used.
#   RELEASE_NOTES_MODE  llm (default) | commits   "commits" skips the API call.
#   RELEASE_NOTES_MODEL Model ID (default claude-haiku-5-5).
#   GITHUB_SERVER_URL, GITHUB_REPOSITORY  Set by Actions; adds a compare link.
#
# Needs git, curl and jq.
set -euo pipefail

if (($# != 2)); then
  echo "usage: $0 <previous-tag|\"\"> <new-tag>" >&2
  exit 64
fi

previous_tag="$1"
new_tag="$2"
mode="${RELEASE_NOTES_MODE:-llm}"
model="${RELEASE_NOTES_MODEL:-claude-haiku-5-5}"

case "$mode" in
  llm | commits) ;;
  *) echo "RELEASE_NOTES_MODE must be 'llm' or 'commits', got '$mode'" >&2; exit 64 ;;
esac

if [[ -n "$previous_tag" ]] && ! git rev-parse -q --verify "${previous_tag}^{commit}" >/dev/null; then
  echo "release-notes: previous tag '$previous_tag' not found; using all commits" >&2
  previous_tag=""
fi

if [[ -n "$previous_tag" ]]; then
  range="${previous_tag}..HEAD"
else
  range="HEAD"
fi

subjects="$(git log --no-merges --format='- %s (%h)' "$range")"
# Full messages for the model: subject, body, separator.
full_log="$(git log --no-merges --format='commit %h%nSubject: %s%n%n%b%n---' "$range")"

compare_link=""
if [[ -n "$previous_tag" && -n "${GITHUB_REPOSITORY:-}" ]]; then
  compare_link="**Full changelog:** ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/compare/${previous_tag}...${new_tag}"
fi

print_fallback() {
  echo "## Changes"
  echo
  if [[ -n "$subjects" ]]; then
    echo "$subjects"
  else
    echo "- No changes since ${previous_tag:-the start of the history}."
  fi
}

print_footer() {
  if [[ -n "$compare_link" ]]; then
    echo
    echo "$compare_link"
  fi
}

warn() { echo "release-notes: $*" >&2; }

summarize() {
  [[ "$mode" == "llm" ]] || { warn "mode is 'commits'; skipping the API"; return 1; }
  [[ -n "${ANTHROPIC_API_KEY:-}" ]] || { warn "ANTHROPIC_API_KEY not set; using commit list"; return 1; }
  [[ -n "$subjects" ]] || return 1

  local system prompt body response text stop_reason range_label
  range_label="${previous_tag:+since ${previous_tag}}"
  range_label="${range_label:-all commits so far}"
  system="You write release notes for cue-tip, a macOS menu bar app that reads Claude Code replies, selections and clipboard text aloud. Write for people who use the app, not its developers."
  prompt="$(cat <<EOF
Write GitHub release notes in Markdown for cue-tip ${new_tag}, from the commits below (${range_label}).

- Group changes under "### New", "### Improved" and "### Fixed"; leave out empty groups.
- One short bullet per user-visible change. Merge related commits into one bullet.
- Leave out purely internal changes (refactors, CI, docs, changelog) unless nothing else changed; then add one line saying so.
- Plain wording, no marketing language, no emoji. Do not invent changes that the commits do not show.
- Output only the Markdown, with no heading for the release itself and no preamble.

<commits>
${full_log}
</commits>
EOF
)"

  body="$(jq -n \
    --arg model "$model" \
    --arg system "$system" \
    --arg prompt "$prompt" \
    '{model: $model, max_tokens: 16000, system: $system,
      output_config: {effort: "low"},
      messages: [{role: "user", content: $prompt}]}')"

  if ! response="$(
    printf '%s' "$body" | curl --silent --show-error --fail-with-body \
      --max-time 120 --retry 2 --retry-delay 5 \
      --header @<(printf 'x-api-key: %s\n' "$ANTHROPIC_API_KEY") \
      --header 'anthropic-version: 2023-06-01' \
      --header 'content-type: application/json' \
      --data-binary @- \
      https://api.anthropic.com/v1/messages
  )"; then
    warn "API request failed: $(jq -r '.error.message // .' <<<"$response" 2>/dev/null || echo "$response")"
    return 1
  fi

  stop_reason="$(jq -r '.stop_reason // empty' <<<"$response")"
  if [[ "$stop_reason" != "end_turn" ]]; then
    warn "unexpected stop_reason '${stop_reason:-none}'"
    return 1
  fi
  text="$(jq -r '[.content[]? | select(.type == "text") | .text] | join("\n")' <<<"$response")"
  if [[ -z "${text//[[:space:]]/}" ]]; then
    warn "empty response text"
    return 1
  fi
  printf '%s\n' "$text"
}

if ! summarize; then
  print_fallback
fi
print_footer
