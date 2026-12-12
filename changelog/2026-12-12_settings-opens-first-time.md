# Settings opens on the first click

- **Settings…** and **Open cue-tip…** in the menu bar now force their window in front of other apps. Settings was reported to need two clicks.
- Likely cause, not reproduced: `NSApp.activate()` is only a request, and macOS can turn it down for an app without a Dock icon, which leaves the window behind the active app.
