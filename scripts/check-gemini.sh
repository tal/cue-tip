#!/usr/bin/env bash
# Checks the Gemini voices from end to end, without a sound: the unit tests, the app build, one real request for each
# model through the built helper, and the estimated word times against a local Whisper transcription.
# Exits with 0 only when all of it passes.
#
#   scripts/check-gemini.sh          reuses the last answers from build/gemini-check while the request is unchanged
#   scripts/check-gemini.sh --live   always makes new requests (Google's free tier allows about 10 a day for each model)
#
# The key is GEMINI_API_KEY in the environment or in .env (or the file that CUETIP_BACKEND_ENV_FILE names).
set -euo pipefail
cd "$(dirname "$0")/.."

requests=cached
case "${1:-}" in
  "") ;;
  --live) requests=live ;;
  *) echo "usage: $0 [--live]" >&2; exit 2 ;;
esac

env_file="${CUETIP_BACKEND_ENV_FILE:-$PWD/.env}"
out="$PWD/build/gemini-check"
helper="$PWD/build/Build/Products/Debug/cue-tip.app/Contents/Helpers/CueTipSpeechService"
voice=Kore
mkdir -p "$out"
work="$(mktemp -d "${TMPDIR:-/tmp}/check-gemini.XXXXXX")"
trap 'rm -rf "$work"' EXIT

ok() { echo "PASS  $*"; }
fail() { echo "FAIL  $*" >&2; exit 1; }

# --- What the check needs ---

for tool in jq ffmpeg whisper-cli; do
  command -v "$tool" >/dev/null || fail "$tool is missing (brew install $([ "$tool" = whisper-cli ] && echo whisper-cpp || echo "$tool"))"
done
# A model file and the name whisper.cpp knows its alignment heads by. The second is only used when the first one's
# times turn out not to be good enough to compare with.
whisper_models=()
for entry in "$HOME/.config/transcription-models/ggml-large-v3-turbo.bin|large.v3.turbo" \
             "$HOME/.cache/whisper-models/ggml-base.en.bin|base.en"; do
  [ -f "${entry%|*}" ] && whisper_models+=("$entry")
done
[ "${#whisper_models[@]}" -gt 0 ] || fail "no Whisper model in ~/.config/transcription-models or ~/.cache/whisper-models"
if [ -z "${GEMINI_API_KEY:-}" ] && ! grep -Eq '^[[:space:]]*GEMINI_API_KEY[[:space:]]*=[[:space:]]*[^[:space:]]' "$env_file" 2>/dev/null; then
  fail "GEMINI_API_KEY is not in the environment or in $env_file"
fi
ok "tools, Whisper model and key found"

# --- Unit tests: the ones that CI runs, read from its workflow so that the two lists cannot differ ---

awk '/- name: Unit tests/ { on = 1; next } on && /- name:/ { exit } on && !/run: \|/ { sub(/^          /, ""); print }' \
  .github/workflows/build.yml > "$work/unit-tests.sh"
grep -q GeminiSpeechTests "$work/unit-tests.sh" || fail "the unit test step of build.yml has no Gemini tests"
RUNNER_TEMP="$work" bash -e "$work/unit-tests.sh" > "$work/unit-tests.log" 2>&1 || { cat "$work/unit-tests.log"; fail "unit tests"; }
sed -n 's/^\(.*tests passed\)$/      \1/p' "$work/unit-tests.log"
ok "unit tests"
tests="$work/cue-tip-gemini-tests"

# --- App build ---

xcodebuild -project CueTip.xcodeproj -scheme cue-tip -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build > "$work/build.log" 2>&1 || { grep -E "error:|BUILD FAILED" "$work/build.log" || tail -40 "$work/build.log"; fail "app build"; }
[ -x "$helper" ] || fail "the built app has no helper at $helper"
ok "app build, with its speech helper"

# --- One request for each model ---

text="$out/text.txt"
cat > "$work/text.txt" <<'TEXT'
The release is almost ready, but I found one problem while checking it. When you pause playback, close the lid of your Mac, and open it again an hour later, the audio comes back at a different speed. The player did not check for that, so it kept writing sound in the old format.

I fixed it in SpeechPlayer.swift. The player now listens for changes, keeps its place, and carries on from the same word. That took about 40 lines. All the tests pass. Nothing was pushed.

There is one more thing you should know before you merge. Older machines need a moment to rebuild the converter, and playback is silent during that time. I measured less than half a second, which seems fine, although you may want to try it with your own headphones. Would you like me to open a pull request, or do you want to look at the changes first?
TEXT
printf %s "$(cat "$work/text.txt")" > "$text"

# Changes to these can change what is asked or how the answer is read. A change to the timing alone needs no new
# request: the saved sound is run through the new code.
request_sources=(SpeechService/{GeminiSpeak,HelperProtocol,Credentials,main}.swift)
timing_sources=(SpeechService/{GeminiTiming,SiriTiming}.swift)
hash_of() { cat "$@" | shasum -a 256 | cut -d' ' -f1; }

live=0
result=passed
request() { # op, folder
  local status message
  jq -n --arg op "$1" --arg voice "$voice" --rawfile text "$text" '{op: $op, voice: $voice, text: $text}' \
    | "$helper" "$env_file" > "$work/output.ndjson" || true
  live=$((live + 1))
  status="$(tail -n 1 "$work/output.ndjson" | jq -r '.status // empty' 2>/dev/null || true)"
  message="$(tail -n 1 "$work/output.ndjson" | jq -r '.message // empty' 2>/dev/null || true)"
  case "$status" in
    200) ;;
    429) echo "FAIL  $1: Google's request limit is used up (429). Not a pass: try again after it resets." >&2; return 1 ;;
    *) echo "FAIL  $1: the helper ended with status ${status:-none}${message:+ ($message)}" >&2; return 1 ;;
  esac
  mkdir -p "$2"
  mv "$work/output.ndjson" "$2/output.ndjson"
  "$tests" sound "$2/output.ndjson" "$2/sound.pcm"
  echo "$request_hash" > "$2/request.sha256"
  echo "$timing_hash" > "$2/timing.sha256"
}

check_model() { # name, op
  local folder="$out/$1" words source entry code
  local request_hash timing_hash
  request_hash="$( { "$tests" request "$text" "$voice"; echo "$2"; cat "${request_sources[@]}"; } | shasum -a 256 | cut -d' ' -f1)"
  timing_hash="$(hash_of "${timing_sources[@]}")"
  if [ "$requests" = cached ] && [ -f "$folder/sound.pcm" ] && [ "$(cat "$folder/request.sha256" 2>/dev/null)" = "$request_hash" ]; then
    source="saved answer"
  else
    request "$2" "$folder" || return 1
    source="new request"
  fi
  words="$folder/output.ndjson"
  if [ "$(cat "$folder/timing.sha256")" != "$timing_hash" ]; then
    "$tests" replay "$text" "$folder/sound.pcm" > "$folder/replayed.ndjson" || return 1
    words="$folder/replayed.ndjson"
    source="$source, timed again"
  fi
  jq -es 'last.status == 200 and any(.[]; .words) and any(.[]; .audio)' "$words" >/dev/null \
    || { echo "FAIL  $1: the output has no words or no sound" >&2; return 1; }

  ffmpeg -v error -y -f s16le -ar 24000 -ac 1 -i "$folder/sound.pcm" -ar 16000 "$work/$1.wav" || return 1
  ffmpeg -hide_banner -nostats -i "$work/$1.wav" -af silencedetect=noise=-40dB:d=0.12 -f null - 2>&1 | awk '
    /silence_start:/ { start = $NF }
    /silence_end:/ { for (i = 1; i < NF; i++) if ($i == "silence_end:") print start, $(i + 1) }' > "$work/$1.silences"
  echo "      $1: $(ffprobe -v error -show_entries format=duration -of csv=p=0 "$work/$1.wav" | cut -c1-5) s of speech ($source)"

  for entry in "${whisper_models[@]}"; do
    # Alignment times need flash attention off.
    whisper-cli -m "${entry%|*}" -dtw "${entry#*|}" -nfa -l en -np -ojf -of "$work/$1" "$work/$1.wav" > "$work/whisper.log" 2>&1 \
      || { tail -5 "$work/whisper.log"; echo "FAIL  $1: Whisper failed" >&2; return 1; }
    echo "      compared with Whisper ${entry#*|}:"
    code=0
    "$tests" compare "$text" "$words" "$work/$1.json" "$work/$1.silences" || code=$?
    [ "$code" = 3 ] || break
    echo "      Whisper's times do not fit the pauses, so they prove nothing."
  done
  [ "$code" = 0 ]
}

for model in "flash speak.gemini" "flash-lite speak.geminiflashlite"; do
  if check_model ${model}; then ok "Gemini ${model% *}"; else echo "FAIL  Gemini ${model% *}" >&2; result=failed; fi
done
echo "      new requests made: $live"
[ "$result" = passed ] || fail "Gemini check"
ok "Gemini check"
