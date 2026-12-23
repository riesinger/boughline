# Boughline

Boughline is a native SwiftUI renderer for Home Assistant. It shows your Home Assistant dashboards with native controls. The iOS app and the optional Home Assistant integration live in this repository.

## iOS app

Open `Boughline.xcodeproj` and run the `Boughline` scheme using Xcode with the iOS 27 SDK or later. Boughline supports iOS 27 and later. Sign in to your Home Assistant server from the app to see your dashboards.

Boughline reads the dashboards you configure in Home Assistant. Each view becomes a tab. These cards are native: tile, light, button, entity, sensor, entities, glance, heading, markdown without templates, grid, conditional, and the horizontal and vertical stacks. Masonry, sections, and panel views are native, and visibility conditions are supported. Boughline shows everything else in the Home Assistant web frontend for now. This includes other cards, Settings, Energy, Map, and generated dashboards such as an untouched Overview. Choose **Edit dashboard** to edit a dashboard in the frontend.

### TestFlight

Run `scripts/testflight.sh` to archive the app and upload it to App Store Connect. The script signs and uploads with the Apple ID signed in to Xcode (team `S7245DPLBK`). App Store Connect sets each upload's build number above the latest one. The app record for `dev.riesinger.boughline` must exist in App Store Connect. Processed builds appear in TestFlight after a few minutes.

## Dashboard sync with HACS

The integration requires Home Assistant 2026.12.0 or later.

1. Open HACS and choose **Custom repositories** from the three-dot menu.
2. Enter `https://github.com/riesinger/boughline` and select **Integration**.
3. Download **Boughline**.
4. Add `boughline:` to `configuration.yaml` and restart Home Assistant.
5. In Boughline, open **Dashboard options → Dashboard sync**. Enable sync on each device using the same Home Assistant account.

See the [integration guide](custom_components/boughline/README.md) for manual installation and dashboard sharing, or follow the [upgrade steps](custom_components/boughline/README.md#upgrade-from-version-010) for version 0.1.0.
