# Speech models: fixes from a code review

| Problem | Fix |
|---|---|
| If macOS could not restart audio output partway through a response (for example, the output device was gone), the rest was lost, the response was marked played, and auto-advance could open the next one | `SpeechPlayer` has an `onFailure` callback. The response fails with a message and goes back to its earlier state; a preview reports the error |
| When no Siri voice was known and reading the list failed once, every later response used Apple until Settings was opened or the app restarted | `SiriSpeech.stream` reads the list again when it knows no voice |
| A Siri voice list that was already being read when a download ended or was cancelled was used as it was. It could hide the new voice, or start the cancelled download again | `refresh(.readAgain)` drops that result and reads the list once more |
| An ElevenLabs voice list that failed once, such as when offline at launch, was not read again until the key changed or the app restarted | It is read again after the next speech that works. A rejected key (401, 403) is not retried, because a key can be allowed to speak but not to list voices |
| Statuses 413 and 422 from a speech service were shown as "Too long to rewrite." and "The rewrite came back unusable." | `helperStatus` turns both into 400. Inworld now goes through `helperStatus` too |
| "Try Again" for Kokoro without a connection deleted the manifest of complete files, so Kokoro was "not downloaded" after a restart | The manifest is removed only after the first part of the download has succeeded |
| A stop while Kokoro was preparing a later sentence could still have it synthesize the passage before that sentence | The cancellation is passed on instead of being handled like a sentence that failed |
| The Cartesia, ElevenLabs and JSON stream decoders kept their state in Booleans | Two- and three-case enums, with the same behavior |

## Checked

Tests ran in small programs built from the app's own source files, with the network blocked and the sound muted.

- Clean Debug and Release builds and a Release archive succeed. The one code warning is the known one in `AppCoordinator.swift`.
- Audio restart: with an error injected into the restart, the response fails with a message, is not marked played, does not auto-advance, and a preview reports the error.
- Siri and ElevenLabs lists: with a stand-in helper, a failed list is read again, a cancelled download is not started again by an older list, a finished download appears, and a refused ElevenLabs list is not retried.
- Kokoro: with the real model and no network, "Try Again" leaves complete files usable after a restart. All 15 cancellations, 20 ms to 1 s after the start, ended within 0.2 s with nothing spoken afterwards.
- The playback, fallback and stale-event tests and the 51 cloud decoder checks still pass.

## Not verified

- No real audio device was removed, and no real Siri download was cancelled.
- No cloud service was called.
