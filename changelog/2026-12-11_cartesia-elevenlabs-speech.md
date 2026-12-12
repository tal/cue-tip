# Cartesia and ElevenLabs speech

Replaces the two helper stubs with real streaming clients. No live request was made to either vendor; everything below was tested against fixtures built from the docs.

## Added

| Area | Change |
| --- | --- |
| Cartesia | `POST /tts/sse`, `Cartesia-Version: 2026-08-14`, model `sonic-3.6`, raw `pcm_s16le` at 24 kHz, `add_timestamps`. Word timestamps pass through (empty words dropped). |
| ElevenLabs | `POST /v1/text-to-speech/{voice}/stream/with-timestamps?output_format=pcm_24000`, model `eleven_multilingual_v2`. Per-character alignment is grouped into whitespace-delimited words, including words that continue into the next chunk. |
| ElevenLabs voices | New helper op `voices.elevenlabs` reads `GET /v2/voices` (paged). `ElevenLabsSpeech` runs it when the saved key changes, caches the list in `UserDefaults` and posts `speechVoicesChanged`. |
| Shared | `LineSplitter`, `JSONObjectFramer` (byte-level, so network cuts and split UTF-8 are safe), `WordTimebase`, `helperStatus` in `HelperProtocol.swift`. |
| Errors | HTTP and mid-stream errors map to 401, 402, 429, 502 or 503. Quota is 429 even when ElevenLabs sends it as 401. A stream that ends before Cartesia's `done`, or in the middle of a JSON object, or without audio, is 502. |
| Main | The empty-text check in `SpeechService/main.swift` now applies per op, so the voice-list op needs no text. |

## Decisions and open questions

- Unconfirmed and handled defensively: whether word times restart per chunk or continue (`WordTimebase` moves a batch that starts before the previous one ended), and ElevenLabs framing (the framer accepts newline-delimited, `data:`-prefixed and pretty-printed).
- Unconfirmed and not handled: the sample format of ElevenLabs `pcm_24000` is read as 16-bit little-endian; timestamp support outside `eleven_multilingual_v2`.
- Cartesia speed range (0.6 to 1.5) is not used. The app synthesizes at normal speed and the player applies the rate.
- ElevenLabs words are sent before the audio of the same chunk. A word that finishes in the next chunk is reported with that chunk, so a failure between the two repeats at most that word on fallback.
- ElevenLabs voice IDs are not in the docs, so none are hard-coded beyond the API reference's example.

## Tests

Ran with swiftc against the real helper source and a fixture harness (51 checks): every two-way cut and 1-byte pieces of each fixture give identical output; words split across chunks; double spaces, newlines, empty characters, standalone punctuation, null alignment, normalized-only alignment; per-chunk and cumulative times; mid-stream and HTTP errors; truncation; invalid base64; voice list paging.
