# House Panel

House Panel is a native SwiftUI dashboard for Home Assistant. The iOS app and the optional Home Assistant integration live in this repository.

## iOS app

Open `HousePanel.xcodeproj` and run the `HousePanel` scheme using Xcode with the iOS 27 SDK or later. House Panel supports iOS 27 and later. Sign in to your Home Assistant server from the app to create and use your dashboard.

## Dashboard sync with HACS

The integration requires Home Assistant 2026.12.0 or later.

1. Open HACS and choose **Custom repositories** from the three-dot menu.
2. Enter `https://github.com/riesinger/native-home-assistant` and select **Integration**.
3. Download **House Panel**.
4. Add `house_panel:` to `configuration.yaml` and restart Home Assistant.
5. In House Panel, open **Dashboard options → Dashboard sync**. Enable sync on each device using the same Home Assistant account.

See the [integration guide](custom_components/house_panel/README.md) for manual installation and dashboard sharing.
