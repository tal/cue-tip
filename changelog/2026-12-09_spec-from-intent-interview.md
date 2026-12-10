# Spec from intent interview

- Added `docs/spec.md`, which resolves every open question in `intent.md` through an interview.
- Decisions:
  - Transport: Unix domain socket. If the app isn't running, the item is dropped silently.
  - Payload: the last assistant message, delivered by the yapsody Claude Code plugin's `Stop` hook.
  - Rewrite: Claude Haiku, run at enqueue. Per item, the user picks Full or Summary. If the rewrite fails, a rules-based markdown strip plays instead.
  - App shell: menu bar app with a window on demand. The queue is in memory only. No auto-play. A subtle sound plays on enqueue.
  - Other sources: a global hotkey for the selection, the clipboard, and a paste box.
  - Playback: global hotkeys and speed control.
  - Floating bar: draggable. It opens on play, on a hotkey, or when the app is relaunched. Words are highlighted from Inworld timestamps.
- Changed from `intent.md`:
  - `intent.md` listed menu bar vs. Dock as open; it is now settled as menu bar only.
  - The hook packaging is now a plugin rather than a plain settings hook.
- Risks found:
  - The App Sandbox blocks the Accessibility API, which reading the selection needs.
  - The socket path in the container is close to the 104-byte `sun_path` limit.
