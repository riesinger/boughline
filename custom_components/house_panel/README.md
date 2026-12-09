# House Panel integration

1. Copy the `house_panel` folder into `custom_components` in your Home Assistant configuration directory.
2. Add `house_panel:` to `configuration.yaml` and restart Home Assistant.
3. In House Panel, sign in and open **Dashboard options → Dashboard sync**. Enable sync on each device using the same Home Assistant account.

Devices save layout changes locally and sync in the foreground. When two devices edit independently, open **Dashboard sync** and choose the version to keep. Each device keeps its own selected tab.

To share a copy, create a code in **Dashboard sync** and send it to the recipient. They sign in to the same Home Assistant server with their own account, enter the code, and confirm the replacement of their dashboard. The code expires after one hour and can be claimed by one account. Creating another code invalidates the previous one. Imported copies can be edited and synced independently.

The integration stores versioned layout data using Home Assistant's private storage. A saved layout belongs to the authenticated user. Sync and sharing include entity references and layout settings. Home Assistant continues to enforce its usual entity permissions.
