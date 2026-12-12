# Kokoro speech, on this Mac

Replaces the Kokoro stubs with a working engine, through FluidAudio 0.18.6.

## Added

| Area | Change |
| --- | --- |
| Download | Only when the user clicks Download. About 216 MB transferred, 158 MB on disk, in `~/Library/Application Support/CueTip/Kokoro`. Progress, cancel, and messages for offline, full disk, incomplete and damaged downloads. |
| Completeness | A manifest of file sizes is written once everything is downloaded and has loaded. Without a matching manifest the model counts as not downloaded. |
| Model | Loaded by the first request, shared by all, dropped after 5 idle minutes. |
| Speech | Spoken in passages: the first is short, later ones about 250 phonemes. Passages over the model's cap of 510 are split. |
| Word times | From the model's own phoneme durations. "$5.50" is several spoken words but one highlighted word. |
| Support | Off on Intel Macs and on macOS 26.4 and 26.5, where FluidAudio documents a Core ML crash. |

## Learned

- FluidAudio's "ensure" calls only check that folders exist, so a canceled download looks finished. The store calls `ModelHub.download`, which compares files, and keeps its own manifest.
- FluidAudio downloads missing files by itself, so files are checked before the library is called.
- The library hides why a voice failed to download, cancellation included. The store retries, and checks for cancellation itself.
- The pronunciation model skips letters in very long words and fails at 64 letters. Long words are cut into pieces of 30.
- It reads "St." as "stat". It is now "Saint" before a capital letter, otherwise "Street".
- British voices use American pronunciations in this library version.

## Bugs found in this work and fixed

- A long first sentence took 2.2 s before any sound. It is now split: about 1.1 s.
- An English sentence followed by one Kokoro cannot read was not spoken at all. It is spoken now, and Apple starts at the other one.
- One very long word made the whole text fail.

## Measured (macOS 27.0.1, Apple silicon)

| Check | Result |
| --- | --- |
| First audio, model loaded | 0.16 to 0.77 s for ordinary texts, up to 1.4 s for one very long sentence |
| 3,500 characters | 294 s of audio in 13.9 s |
| Canceling speech | 0.001 to 0.095 s |
| Word times, all English cases | Rise, stay inside the audio, no aligner misses |
| Against Parakeet speech recognition, 81 matched words | Median difference 0.14 s, 95% within 0.25 s |
| Against the sound itself, 81 words after a pause | Sound starts a median 0.07 s before the highlight |

## Open

- Nobody has listened to the output.
- Not run on macOS 14, 15 or 26, nor on an Intel Mac.
- Files damaged without a size change are only noticed if the model fails to load. The first "Try Again" then reports the damage, the second downloads everything again.
- "St." at the end of what looks like a sentence, as in "near St. Paul", is read as "Street".
- A foreign word inside an English sentence is skipped silently.
- The limit of 2,000 audio frames is handled, but no test text reached it.
