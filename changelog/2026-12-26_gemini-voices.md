# Gemini speech

Adds Google Gemini as two cloud speech models: **Gemini** (`gemini-3.8-flash-tts`) and **Gemini Flash-Lite** (`gemini-3.8-flash-lite-tts`). Both use the same `GEMINI_API_KEY`, the same voices and the same helper code.

## Added

| Area | Change |
| --- | --- |
| Models | `SpeechModel.gemini` and `.geminiFlashLite`, after ElevenLabs in the list. `APIKey.gemini` is `GEMINI_API_KEY`, provider "Gemini". |
| Helper ops | `speak.gemini` and `speak.geminiflashlite`, same envelope as the other speak ops. Output is NDJSON: audio (base64 16-bit little-endian mono PCM, 24 kHz), words, then status. |
| Request | `POST /v1beta/models/MODEL:streamGenerateContent?alt=sse` with `x-goog-api-key`. `responseModalities: ["AUDIO"]`, `speechConfig` with the voice. No temperature, topP, topK or system instruction (3.8 rejects them). |
| Voices | Google's 30 main voices, default Kore, plus typed custom voice IDs (same shape check as Inworld, `isValidVoiceID`). |
| Delivery | `OutputControl.none`: Gemini gets clean text, no delivery cues. |
| Speed | No numeric speed, so `speedRange` is nil. The helper always asks for 1 and the player does all of the rate. |
| Chunks | One request per chunk the app sends (up to 3,500 UTF-16 units), not one per sentence, because of the daily request limit. |
| Word times | Gemini returns none. `GeminiTiming` finds the pause that ends each sentence in the streamed audio, estimates that sentence's word starts, and sends the sentence's words and audio together. Audio is held until the sentence's end is found, so playback starts slightly late on purpose. |
| Settings | Speech model and voice rows, a note that with a free key Google can use the text to improve its products and people may review it, and a Custom row for voice IDs. |
| Check | `scripts/check-gemini.sh`: unit tests, app build, one live request per model through the built helper (or saved answers), and a comparison of the estimated word times with a local Whisper transcription. |
| CI | A step in `.github/workflows/build.yml`. Xcode target file lists updated. |

## Decisions

- Kore is the default voice. Google's 30 voices are listed, and other voice IDs are typed in.
- No delivery cues for Gemini for now. A test with an excited line followed by a whispered one in one request was accepted, but the loudness did not show a change of delivery, so mid-reply switching is unproven.
- Word highlighting is estimated from the sound, not from timestamps.
- The free tier may use text to improve Google's products and allows about 10 requests a day per model. The Settings note says so. Claude and Codex replies would be that text.

## What was learned about the API

- v1beta is required. Both `{"voice":"Kore"}` and `{"prebuiltVoiceConfig":{"voiceName":"Kore"}}` are accepted.
- First audio arrives after about 0.65 to 0.75 s. 7.8 s of speech was fully delivered in about 2 s.
- About 100 SSE events for 8 s of speech. The last event carries `finishReason` `STOP` and `usageMetadata`.
- A bad key is HTTP 400 with `API_KEY_INVALID`, mapped to 401. Quota is 429 `RESOURCE_EXHAUSTED`.
- An HTTP 200 with no audio, a `finishReason` other than STOP, a `promptFeedback` block with a `blockReason`, or a stream that ends without a `finishReason` is a 502.
- Reported (docs, not seen in our calls): the model sometimes adds speech that is not in the text, or stops early with STOP.
- Limits (docs): 8,192 tokens in, 16,384 out, 25 audio tokens per second.

## Bugs found and fixed

- **Chinese and Japanese lines.** Word breaks came only from spaces, so a whole line was one word. `GeminiTiming` now also breaks at `。！？` and `，、；：`. It tracks position by amount of text, so a word can be split across sound. New test `noSpaces`: six multi-sentence paragraphs at six speeds, every line starting within 0.6 s of the truth. Cuts at 35, 55 and 75% resume exactly at the start of the cut line.
- **Early stop reported as STOP.** `GeminiSegmenter.finish()` now says whether the ending was complete or early. An early ending sends only the words heard, then their sound, then the helper ends with 502, so the app's fallback voice speaks the rest. "Early" means more than about 3 s of expected speech is missing and more than 60% of the text since the last matched pause. Tests cut made-up speech at 25, 50 and 80% with six seeds; the reported words were within 3 of those really spoken. `relaySpeech` gained an optional decoder `failure`, sent after the last events.
- **Check passed with the ending missing.** `compare` now needs 95% of words matched (was 80%), at most 4 missing in a row, and one of the last 3 words heard. Recordings cut to 95% and 85% now fail.
- **`promptFeedback` alone failed a good response.** It now fails only when it has a `blockReason`.
- **Emoji-only chunks.** A request whose text had no letters or digits, such as "⚠️", returned 200 at once without calling Google. The guard now tests for real letters and digits. An emoji-only chunk still goes to the fallback voice, because `WordAligner.normalize` is shared by every engine.
- **Voice ID case.** Typed voice IDs now match listed voices without regard to letter case.
- **Settings Variant column** is 108 pt wide so "Knowledgeable" shows in full.

## Measured word-time accuracy

Compared with a Whisper transcription of the Gemini audio (`large-v3-turbo`, or `base.en` where noted):

| Clip | Reference | Sentences at pauses | Words matched | Half within | 90% within | Average difference |
| --- | --- | --- | --- | --- | --- | --- |
| flash | large-v3-turbo | 6 of 11 (rejected, needs 80%) | 154 of 154 | 0.137 s | 0.315 s | +0.095 s |
| flash | base.en | 11 of 12 | 150 of 154 | 0.171 s | 0.328 s | +0.124 s |
| flash-lite | large-v3-turbo | 11 of 11 | 154 of 154 | 0.109 s | 0.250 s | +0.106 s |

Limits: 0.25 s half-within and 0.6 s 90% within.

- On flash, the large Whisper model's times did not fit the pauses; our sentence starts fall at the ends of measured silences, so the evidence points to Whisper's timestamps, not our estimates. Both recordings were cut at our sentence times and transcribed piece by piece: all 24 pieces held exactly their own sentence.
- The one flash start without a silence ("Older", 32.15 s) matches a jump in loudness at about 32.13 s.
- Word times run about 0.10 to 0.12 s later than Whisper's on average.

## Check reference test changed

- The first run on fresh recordings failed for flash: sentence pauses in the Gemini recording can be as short as 0.13 s, and the reference test required pauses of at least 0.25 s.
- The test now accepts any detected pause of 0.12 s or more, with a tighter window after the pause (0.15 s instead of 0.3 s). The 80% limit and both timing limits are unchanged.
- Tested on four recordings with both Whisper models: a clearly poor reference is still rejected; shifting our word times by 0.35 s or 0.5 s never passed.
- A rejected reference now prints "poor" instead of "FAIL", so a passing run contains no FAIL line.

## Simplified

- The matcher uses the text's own break type instead of a copy.
- Early endings no longer need a separate path when sound is released.
- An unused field was removed.

## Known limits

- The flash result rests on the fallback Whisper model. Its large model was rejected as a reference for that recording.
- An early stop that leaves out less than about 3 s (roughly one short sentence) is treated as complete, so those words are skipped silently.
- A false early stop is possible with a voice about 1.5 times faster than Kore, or with speech that has no pause between lines. In made-up speech at 1.5 times Kore's speed with normal pauses it happened in 1 of 15 runs on two test texts. The fallback voice then repeats the end and speaks the rest.
- Chinese and Japanese were tested only with made-up sound. A line without spaces is one word for the app, so a failure partway repeats that line from its start.
- Not tested in the running app: playback and highlighting, the real Settings screen, voices other than Kore, text near 3,500 characters, and a real early stop from Gemini.
- Live calls used: one per model for the first check run, then saved answers. The free daily limit is about 10 per model.
