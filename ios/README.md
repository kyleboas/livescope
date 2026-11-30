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
