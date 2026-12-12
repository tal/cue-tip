# Inworld steering tags in the speakable rewrite

- The Full and Summary rewrite prompts now ask Haiku for Inworld TTS-2 steering tags, so delivery follows meaning: `[say warmly with an upbeat pace]`, `[sound serious and slow down slightly]`, `[reset]`.
- New `CueTip/SpeechMarkup.swift` separates the tags from the text. The queue, reading pane, word highlight and time estimates use the clean text; the tags go only to Inworld.
- Long responses and restarts from a clicked word start a new request, so the instruction in force at that point is repeated at its start.
- Square brackets in the text itself are sent as parentheses, for every text version. Inworld treats any `[bracketed text]` as an instruction and would not say it.

## Learned

- Steering syntax is free-form English in square brackets before the words, and it persists until the next tag or `[reset]`. Source: https://docs.inworld.ai/tts/capabilities/steering.md
- Inworld's docs do not say whether tags show up in word timestamps. A live probe showed they do, each as a single token such as `"[reset]"`, so `WordAligner` skips them.
