# Gemini voice shortlist

The Gemini and Gemini Flash-Lite voice pickers now list 14 chosen voices instead of Google's 30 main ones.

| From | Voices |
|---|---|
| Google's voice library (new) | Fola, Jori, Kira, Nyla, Sami, Tova, Zali (IDs `en-us-fola` and so on) |
| Google's main voices (kept) | Aoede, Callirrhoe, Kore (still the default), Laomedeia, Leda, Sulafat, Zephyr |

- The other 23 main voices are no longer listed. Their IDs still work under **Custom**. If one of them was selected, the selection falls back to Kore.
- The list is in `CueTip/GeminiSpeech.swift`.
- Checked: all 14 IDs are in Google's live voice list, and the speech helper got sound and words back for `en-us-fola`.
