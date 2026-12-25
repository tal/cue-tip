# Keep paragraph breaks in selections, and keep the highlight with the voice

## What was wrong

- Chromium (browsers and Electron apps) returns a selection through accessibility with nothing between paragraphs: `did not pass.One event`. A ready Haiku rewrite put the breaks back, so only items played before their rewrite landed (tagged `fallback`) looked wrong.
- The aligner treated `pass.One` as one token while the voice's timings had two words. Neither matched, so the search widened and took the same words further on. The highlight ran ahead to the end of the text.

## What changed

- `TextCapture`: a web selection (one with accessibility text markers) is also copied with Cmd-C. The words always come from the accessibility text; the copy only shows where line breaks and spaces go.
- `SelectionCopier` (in `TextCapture.swift`): one copy at a time, and the clipboard is restored also when the copy arrives up to 3 seconds late. Something the user copies in the meantime is kept.
- `WordAligner`: several spoken words can make up one token, also across timing batches. Words held for the rest of a token are matched on their own when the request ends.
- `Tests/PlaybackTextTests.swift` covers both. The test command now includes `TextCapture.swift`.

## Learned

- Chromium's `AXStringForTextMarkerRange` is glued in the same way, and its next-paragraph markers did not advance in a probe, so accessibility alone could not supply the breaks. WebKit gives one line break between paragraphs.
- Single line breaks (a heading, list items) still become spaces in the fallback text, because `MarkdownStrip` reads them as soft wraps.
- A code review of the first version found that it could lose the clipboard (a copy slower than 300 ms, or two quick presses), and that using the copied text itself could drop words, list numbers and indented table rows. The copy now supplies only breaks.
- Not covered: when accessibility gives no text at all, a copy that arrives late is not undone, as before, because there is nothing to recognise it by.
