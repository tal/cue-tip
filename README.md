# cue-tip

A native macOS AppKit mock for a listening queue. Requires macOS 14 or later and Xcode 15 or later.

Open `CueTip.xcodeproj`, select the **cue-tip** scheme, and run. The bundle identifier is `by.tal.cue-tip` in both Debug and Release configurations. Select a development team in Signing & Capabilities if needed for signing.

The mock includes three sample sessions, selection in the queue, original/rewritten text switching, and a play/pause preview. Playback changes the interface state only; speech, Claude hooks, LLM rewriting, and the floating highlight bar are not implemented.

To build locally without a signing team:

```sh
xcodebuild -project CueTip.xcodeproj -scheme cue-tip -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
open build/Build/Products/Debug/cue-tip.app
```
