# Fix crash while words fade in the reading pane

- **Symptom:** cue-tip quit on its own about a minute after launch (crash report `cue-tip-2026-12-19-005850.ips`).
- **Cause:** `ReadingPaneDriver.advanceFades` removed a word's temporary colour between `beginEditing` and `endEditing`. If glyphs were still pending, the layout manager tried to generate them and threw `NSInternalInconsistencyException` ("attempted glyph generation while textStorage is editing"). It depended on timing. The code dates from 2026-12-10.
- **Fix:** `advanceFades`, `applyCurrent` and `finishFades` now set or remove temporary colours first, collect the stored style changes, and apply them in one batch through `apply(_:)`.
- **Checked:** Debug build passes. A small AppKit script raised the same exception by requesting a glyph mid-edit with glyphs pending. The exact `removeTemporaryAttribute` path did not throw in that script, so the crash was not reproduced end to end.
