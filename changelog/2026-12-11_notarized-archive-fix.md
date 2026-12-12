# Notarized archive fix

- Set `SKIP_INSTALL = YES` on the `CueTipSpeechService` target (Debug and Release). Without it, the archive also installed the helper at `/usr/local/bin`, so Xcode treated it as a generic archive and the Developer ID export failed with `expected one {} but found developer-id`. The helper is still embedded in `cue-tip.app/Contents/Helpers`.
- Built, notarized and stapled a universal 0.1.0 (1) build. Gatekeeper reports `accepted, source=Notarized Developer ID`.
- That build includes the then-uncommitted name-derived project colours in `ProjectPalette.swift`.
- Output: `build/notarization/2026-12-11_1943/` (not tracked by git).
