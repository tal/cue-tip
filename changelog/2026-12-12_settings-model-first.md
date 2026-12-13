# Settings start with the speech model

- New **Speech** pane, first in Settings. All six models are listed under **On This Mac** and **Cloud**, each with a status: Ready, Needs API Key, Needs Download, Downloading, Checking or Unavailable.
- The section below the list follows the selected model: its API key, its download or Siri's voices, then its voice, and a line on where speech is made and what takes over if it fails. The voice picker is disabled until the model is ready. Before, the Kokoro and Siri rows showed whichever model was selected.
- The **API Keys** pane is gone. Each speech key is with its model, and the Anthropic key is in **Playback → Speakable Rewrites**. Each key has its own **Save** / **Remove** button.
- **Playback** keeps speed, auto-advance, response cards and glass tuning.
- Settings now recognises keys from the environment or the `.env` files. The lookup moved to `SpeechService/Credentials.swift`, compiled into both the helper and the app. "Ready" means a key was found, not that the service accepted it.
- Settings no longer opens with the first control focused, because the focus ring on the first model looked like a selection.

Tested in the running app with a separate bundle ID: each model's section, switching models, saving and removing a key, and a key from an `.env` file. Not tested: a Kokoro or Siri download from the new pane.

Learned: `CFFIXED_USER_HOME` does not isolate `UserDefaults`. A test copy needs its own bundle ID, or it reads the real settings.
