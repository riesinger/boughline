# House Panel

## iOS design

- Build a native SwiftUI app for iOS 27 and later. Use current system APIs directly; don’t add compatibility layers for older iOS releases.
- Follow Apple Home for density and hierarchy. Prefer system navigation, the native Search tab, sheets, menus, SF Symbols, and Liquid Glass controls. Keep the dark evergreen accent and respect light/dark appearance, Dynamic Type, and VoiceOver.
- Keep routine connection status off the dashboard. Put connection and sign-in information in Connection Settings.
- Localize user-facing strings in English and German using the string catalogs. Don’t translate user-supplied names or change the raw values sent to Home Assistant. Check long German labels and accessibility text sizes when touching controls.

## Simulator and verification

- When running inside Orca, use Orca’s integrated simulator. Outside Orca, start and run the simulator headlessly in the background by default. Use `xcrun simctl` and `xcodebuild` to boot, install, launch, and test. Open the standalone Simulator window only if the user asks to see or use it.
- Keep UI tests on a separate simulator from the user’s preview. Use the loopback Home Assistant fixture, not the user’s server or saved credentials. For visual verification, use `xcrun simctl io "$SIMULATOR_ID" screenshot` or inspect XCTest attachments without opening a window.
- Use the `HousePanel` scheme in `HousePanel.xcodeproj`. Run the narrowest XCTest cases that cover the change and its callers. Keep `DerivedData` and `.xcresult` bundles out of commits.

## Home Assistant and resource use

- Keep realtime state streaming foreground-only and scoped to the active tab’s entities and their dependencies. Visibility rules, ETA sources, and linked vacuum settings need updates even when they aren’t visible. A lights overview must still count and control unpinned lights.
- Discover all entities on demand for Search and the editor. Subscribe only to the entity opened from Search. Never pass an empty subscription filter to Home Assistant: that subscribes to everything.
- Rebuild state from the scoped snapshot on reconnect. Don’t let a late HTTP command reply overwrite a newer WebSocket update. Use compact deltas, and measure traffic or decoding when claiming resource improvements.

## Changes

- Make focused, independently buildable commits. Keep related app code, localization, and tests together; don’t mix user changes or generated artifacts into a commit.
