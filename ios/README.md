# livescope for iPhone and iPad

The site's scope as a native SwiftUI app (no web view). Core Graphics draws the map and traffic; the data comes
from the live site, https://livescope.kyleboas.com (`API.swift`), so there is nothing else to run.

    brew install xcodegen
    xcodegen generate        # makes Livescope.xcodeproj from project.yml
    open Livescope.xcodeproj

Bundle id com.kyleboas.livescope, iOS 17 or later. Signing needs an Apple account in Xcode > Settings > Accounts, and
`DEVELOPMENT_TEAM = <team id>` in `Local.xcconfig` (not in git).

It's a port of `web/scope.html` in [scope](https://github.com/kyleboas/scope): a change there has to be made here
too. A change to the API reaches the app as well as the site, so keep the answers' shapes.

- `Store.swift`: the app's state and the feeds. `Motion.swift`: where aircraft are drawn between reports.
- `ScopeCanvas.swift`: a scope and its touches. `MapRenderer.swift`, `Diagram.swift` and `Tiles.swift` draw the
  map under it, `Traffic.swift` the aircraft.
- `RootView.swift`: the layout. `Header.swift`, `BottomMenu.swift`, `Tile.swift` and `Popups.swift` are the controls over the map;
  `Side.swift`, `Board.swift` and `Profile.swift` are the panel's contents. `Replay.swift` and `Timelapse.swift` play the past.
- `Geo/`: map data that comes with the app.

Not in the app: LISTEN (the speech model runs in the browser). LiveATC links open in Safari, so its player can keep
going; other links open in the app.

## TestFlight

    ios/alpha               # build origin/main and upload it for internal testers
    ios/beta                # the same, then beta review and every external tester group
    ios/alpha upload:false  # only build it, into a temporary folder

It works the way Expected Weather's and Divernote's `ios/alpha` and `ios/beta` do. Fastlane builds exactly what is on
GitHub's `main`, in a temporary worktree, whatever the local checkout looks like. The build number is `main`'s commit
count; if App Store Connect already has it, the export raises it past the latest upload. `BUILD_NUMBER=… ios/alpha`
overrides it. What to Test is `fastlane/what-to-test.txt`, plus a line for each merge into `main` that touched `ios/`
since the last upload.

The archive is built unsigned and signed on export with the Apple Distribution identity in Divernote's
`divernote-signing.keychain` (the lane asks for its password) and the App Store profile **"livescope"**. The upload
goes through `livescope-upload`, so the App Store Connect key never leaves its root-only file in `/etc/agent-secrets`.
It accepts only a `com.kyleboas.livescope` build in `~/livescope-builds`.

Once per Mac:

1. On developer.apple.com, register the App ID: Identifiers → + → App IDs → App, Explicit bundle ID
   `com.kyleboas.livescope`, no capabilities.
2. Make the profile: Profiles → + → App Store Connect → `com.kyleboas.livescope` → the Apple Distribution
   certificate. Name it `livescope`, download it and double-click it.
3. In App Store Connect, create the app record for bundle ID `com.kyleboas.livescope`.
4. Install the upload command: `sudo ios/upload-broker/install-upload`.
5. For `ios/beta`, add an external tester group in TestFlight. The first external build waits for Beta App Review
   (about a day); internal builds don't.
