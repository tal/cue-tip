# Progress and speed for voice downloads

- **Settings → Speech** shows a bar, a percentage, the amount and the speed ("84 MB of 216 MB · 12.4 MB/s") while Kokoro or a Siri voice downloads. At the end it says "Finishing…", and "Waiting for data…" if nothing arrives.
- The speed is an average over the last five seconds.
- Kokoro: the speed follows the files on disk, because the progress jumps over files that an earlier attempt left. Voice files are stored at a fifth of their download size, which the speed corrects for. The pronunciation list (about 10 MB) arrives in one piece, so the bar pauses there.
- Siri: macOS reports no progress. Its progress callback stayed silent during a real download, and its download status needs an Apple entitlement. The helper measures the folder that macOS unpacks the voice into, which any app may read. With several Siri voices on their way at once, or if a later macOS moves the folder, the row goes back to a spinner.
