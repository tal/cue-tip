# Project colors: distinct and synced through iCloud

Status: planned. The signing steps (part 3) need the Mac that has the Apple Developer account.

## Goal

Each project's color on the response cards should be:

1. **Stable.** The same project name always gets the same color. The name is the folder name of the git root (`ProjectPalette.projectRoot`), compared case-insensitively.
2. **Distinct.** No two projects share a color, and none look nearly the same.
3. **The same on every Mac.** It should match without any setup on each machine.

A color worked out from the name alone (the uncommitted change in `ProjectPalette.swift`) meets goals 1 and 3 but not goal 2. A machine can't avoid a color that some other project took unless it knows about that other project. So the plan is: the name picks a *preferred* color, the app steers around colors that are already taken, and it saves the result. That saved list syncs through iCloud key-value storage (`NSUbiquitousKeyValueStore`), so every Mac sees the same assignments.

## Current state

- `ProjectPalette` is the only place colors are chosen. `ResponseStackController` uses `project.color`, and `ResponseCardView` applies it to the project band, the abbreviation text and the background wash. Nothing else needs to change for colors.
- Working tree (not committed): colors come from an FNV-1a hash of the lowercased name, and saved colors were removed from `ProjectRecord`. That hash becomes the "preferred color" step below.
- Before that change, colors were saved under the full root path. So a worktree or clone of the same repo counted as a new project, which probably caused the original complaint.
- The app isn't sandboxed and has no `DEVELOPMENT_TEAM`, so builds are currently not signed with a team.

## 1. Set of available colors

Twelve hues isn't enough. Use a fixed, ordered list of *slots*, generated in code so every Mac has the identical list:

- Build the colors in OKLCH (a color model where equal steps look like equal changes to the eye), not HSB.
- Use 24 hues (15° apart) × 3 tiers: normal, lighter and less saturated, deeper. That's 72 slots.
- Clip each color to sRGB. Check contrast against the card's dark background, since the abbreviation text is drawn in this color.
- Leave out slots that are too close to the Clipboard grey (`#9aa6b2`) or to the turn colors (`turnHexes`).
- A slot is identified by its index (`0..<72`). Save the index, not the color value, so the colors can be tuned later without changing assignments.

Open decision: if 72 still isn't enough, add a second channel, such as a two-color band (the band's lower half in a second slot). That gives thousands of combinations. Not needed for the first version.

## 2. How a color gets assigned

```
preferred = fnv1a64(lowercased name) % slotCount
```

1. If the name already has a saved assignment, use it.
2. Otherwise, take `preferred` if it's free and at least `minDistance` (OKLab ΔE, start around 0.08) from every assigned slot's color.
3. Otherwise, take the free slot with the largest minimum distance to the assigned colors. On a tie, take the slot closest to `preferred`, then the lower index.
4. If every slot is taken, reuse the slot whose project was seen least recently. Also log this case, since it means the color list needs to grow.

Every step depends only on the name and on which slots are taken. So two Macs with the same synced assignments always give the same answer.

Save an assignment record per project:

```swift
struct ColorAssignment: Codable {
    var name: String          // original casing, for display/debug
    var slot: Int
    var assignedAt: Date      // used for conflict tie-breaks
    var lastSeen: Date        // used for least-recently-seen reuse; update at most once a day to limit writes
}
```

## 3. Signing and permissions (on the Mac with the developer account)

Keep the repo buildable on a Mac *without* the account. A restricted entitlement on a build with no matching provisioning profile gets killed at launch. So the iCloud entitlement must only be added when a team is configured.

1. Add `Config/Base.xcconfig`, committed, and set it as the base configuration for the app target's Debug and Release builds. It ends with `#include? "Local.xcconfig"`.
2. Add `Config/Local.xcconfig`, gitignored, plus a committed `Config/Local.xcconfig.example`:
   ```
   DEVELOPMENT_TEAM = XXXXXXXXXX
   CODE_SIGN_ENTITLEMENTS = CueTip/CueTip-iCloud.entitlements
   ```
3. Add `CueTip/CueTip-iCloud.entitlements`:
   ```xml
   <key>com.apple.developer.ubiquity-kvstore-identifier</key>
   <string>$(TeamIdentifierPrefix)$(CFBundleIdentifier)</string>
   ```
   Don't turn on the sandbox. The app relies on Accessibility and simulated key presses, which don't work sandboxed.
4. In the developer portal, register the App ID `by.tal.cue-tip` and turn on iCloud with key-value storage. With automatic signing, Xcode does this on the first build when the capability is present.
5. Running on your own Macs:
   - **If you build from source on each Mac:** Apple Development signing with automatic provisioning is enough. Xcode registers each Mac as a device. Every Mac needs the same `Local.xcconfig` team.
   - **If you build once and copy the .app:** sign with a Developer ID Application certificate, embed a Developer ID provisioning profile with the iCloud entitlement, then notarize with `xcrun notarytool submit … --wait` and `xcrun stapler staple`. Document the commands in the README.
6. Check it worked: `codesign -d --entitlements - CueTip.app` shows the kvstore key, and `NSUbiquitousKeyValueStore.default.synchronize()` returns `true` on launch.

## 4. Storage and sync

Write a new `PaletteStore` protocol with two implementations:

- `UbiquitousPaletteStore` wraps `NSUbiquitousKeyValueStore.default`.
- `LocalPaletteStore` is the fallback, using UserDefaults. It's used when the entitlement is missing (builds with no team) or iCloud is signed out (`FileManager.default.ubiquityIdentityToken == nil`).

Always mirror writes into `LocalPaletteStore`, so colors survive signing out of iCloud. When iCloud becomes available, merge the local data into iCloud.

Key layout, which fits the store's limits of 1024 keys, 64-byte keys and 1 MB total:

- One key per project: `pc1.<first 16 hex chars of SHA-256 of the lowercased name>` → JSON-encoded `ColorAssignment`.
- Per-project keys mean two Macs adding *different* projects never overwrite each other. With a single dictionary key, last writer wins and one Mac's additions would be lost.
- `pc1.` is the format version, so the layout can change later.

Keep thread labels (`sessions`) and abbreviations local in the existing `responseCards.palette` data. Session ids are per machine, and abbreviations can be recomputed.

## 5. Conflicts

Two Macs can assign different projects to the same slot before syncing. That gives two different keys but the same `slot`.

- Watch for `NSUbiquitousKeyValueStore.didChangeExternallyNotification`. Also check once on launch after `synchronize()`.
- After any change, look for slots claimed by more than one project. The earliest `assignedAt` keeps the slot; on a tie, the lexicographically smaller lowercased name wins. Every other claimant reruns the assignment in step 2, excluding taken slots, and writes its new slot.
- Every Mac applies the same rule, so they end up agreeing. To avoid a burst of writes when two Macs resolve the same conflict, only the Mac that originally wrote the losing record rewrites it. Track this with a `writerID`, a random UUID per install, stored in the record.
- When the change reason is `NSUbiquitousKeyValueStoreQuotaViolationChange`, log it and fall back to local.
- When the change reason is `NSUbiquitousKeyValueStoreAccountChange`, reload everything.

Cards already on screen keep their color until they're shown again. A recolor only happens when a conflict actually occurred, which should be rare.

## 6. Migration

- On first launch of the new version, import nothing from the old path-keyed `colorHex` values. They were the source of the inconsistency, and the new assignment is stable from now on.
- Old `ProjectRecord` JSON still decodes, because extra keys are ignored.

## 7. Tests

Add a unit test target if there isn't one yet.

- Slot generation is deterministic: snapshot the slot list's sRGB values.
- Assignment is deterministic for a given set of taken slots, and the preferred slot is used when it's free.
- Distance rule: no two assigned slots are closer than `minDistance` until the list fills up.
- Conflict resolution: two simulated stores with crossing writes end up identical. Use an in-memory `PaletteStore`.
- Fallback: with no entitlement and no iCloud account, the local store is used and colors still persist.
- By hand on two Macs: add a project on Mac A, then confirm the same color appears on Mac B within about a minute. Key-value sync isn't instant and can't be forced from outside the app, so allow a few minutes before treating it as a failure.

## Out of scope

- Showing or editing colors in Settings. A "Recolor project" action could come later by writing a new slot.
- Syncing thread labels or other settings.
