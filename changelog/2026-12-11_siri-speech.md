# Siri voices as a speech model

Adds Siri as a sixth model, separate from Apple. Apple still speaks when it fails.

## Added

| Area | Change |
| --- | --- |
| Model selector | "Siri (On This Mac)". Lists the installed voices by name and language. |
| Settings → Playback | "Siri Voices" row: downloadable voices with size, Download, Cancel, and the error if one fails. Own language first. |
| Helper | `voices.siri`, `speak.siri`, `download.siri`, `withdraw.siri`. Statuses 520 (not available on this macOS), 521 (voice missing), 522 (no answer), 523 (failed). |
| Private API | Only in `SpeechService/SiriService.swift`. Frameworks, classes, selectors and signatures are checked first, replies have a time limit, and a crash ends the helper, not the app. |
| Downloads | Only on a click, under the client ID `by.tal.cue-tip`. Other apps' and Siri's own requests are not touched, and voices are never removed. |

## Word times

- Quinn, Simone and Voice 6 report word starts. Catherine reports none.
- Text goes to the service one sentence at a time, because one awkward symbol removes the times of everything after it.
- Sentences without usable times get an estimate: speaking time is shared out by word length, and punctuation is lined up with pauses. Voices that always need this are labeled "approximate highlighting".

30 sentences, 285 words. Seconds:

| | Quinn | Simone | Voice 6 |
| --- | --- | --- | --- |
| Sentences timed by the service | 29 of 30 | 29 of 30 | 29 of 30 |
| Service start against sound after a pause: median, 90% within, worst | -0.06, 0.18, 0.38 | -0.06, 0.19, 0.36 | -0.04, 0.32, 0.38 |
| Estimate against service: median, 90% within, worst | 0.09, 0.24, 0.75 | 0.09, 0.25, 1.60 | 0.09, 0.25, 0.63 |

- Catherine's estimates have no reference to compare with, so their error is assumed to be similar, not measured.
- The estimator's pause threshold was chosen on these same 30 sentences, so other text may do worse.

## Learned

- Audio streams as 16-bit 48 kHz mono PCM. Repeated sentences come from a cache as Opus. Long text is not cut short: 9,431 characters gave 539 s.
- The service handles one request at a time. A second one waits, and ending the helper stops the work.
- A missing voice is silently replaced unless the compact voice is turned off in the request.
- Some short phrases are stock recordings with wrong word times.
- Emoji shift text ranges, and SSML tags in the text are obeyed, so both are cleaned out first.
- A bare `init` on the voice class ends the process.

## Bugs found and fixed

- **Apple engine, from the earlier work:** macOS 27 speaks text over about 240 characters in parts and restarts marker times in each. Highlighting jumped about after the first part, for the Apple model and for every fallback. Earlier checks used one sentence, so they missed it. A slow part could also have cut the text short.
- Own: a download that failed at once would have been restarted without end while macOS still listed it.
- Own: the first text cleaning garbled `run(x)` and HTML tags.

## Also kept from the interrupted integration pass

- `ThirdPartyNotices.txt` in the app, and a build phase that removes FluidAudio's unused LuxTTS files.
- Small fixes to voice names in previews, and to the ElevenLabs, Cartesia and helper code.

## Not verified

- A real download, its cancellation, and the change to "installed". None was run, as it would add about 300 MB to this Mac.
- Any macOS other than 27.0.1, and Intel. If the private API differs, the helper is designed to report 520 and Apple speaks. Tested only by naming a framework that does not exist.
- Nobody has listened to the output. Sound was measured, not heard.
