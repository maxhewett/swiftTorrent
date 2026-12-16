# swiftTorrent

## Users and purpose
People run swiftTorrent on a Mac with active downloads. They check progress and control the queue from the Mac and from other devices on their home network. The Mac should stay responsive with many transfers and use little CPU when idle.

## Platform
The Apple silicon macOS app hosts the web interface and bundles Transmission. The browser needs no separate installation. The server owns credentials for Sonarr, Radarr and an optional existing SABnzbd installation.

## Core workflows
One Transfers list brings torrents and Usenet together. Identify each source, find a release, expand series into seasons and episodes, inspect individual jobs and manage transfers. Grouping must preserve each actionable download, including multi-season packs. Keep files when removing a transfer. Show locally cached posters where available.

## Constraints
Keep the swiftTorrent name, application icon and single-app distribution. Maintain the existing local RPC and grab integration. Make remote access explicit. Keep motion responsive to interaction and respect reduced motion. Avoid continuous work in hidden browser tabs.
