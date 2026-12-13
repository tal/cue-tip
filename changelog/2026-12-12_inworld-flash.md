# Inworld Flash as a speech model

- New **Inworld Flash** option (`inworld-tts-2-flash`) in Settings and on the floating bar, next to Inworld. It uses the same API key and voices, and remembers its own voice.
- Flash ignores steering tags, so Haiku is asked for rewrites without them while Flash is selected. Every other model still gets rewrites the way it did.
- The choice is made when a rewrite starts. A response rewritten under Flash plays without steering if you then switch to Inworld.
- `deliveryMode` and `language` are left out of Flash requests: it has no delivery modes, and detects the language when none is given.
- Square brackets in text for Flash become parentheses, so it does not skip the words in them as instructions.
