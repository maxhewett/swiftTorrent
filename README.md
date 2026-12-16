# swiftTorrent Next

A standalone macOS torrent client for Apple Silicon, targeting macOS 15 and later. The SwiftUI app manages a private Transmission 4.1.5 process. The engine, libraries, web client and Sonarr and Radarr scripts ship inside one app. No separate service or package manager is required at runtime.

## Try the beta

1. Unzip `swiftTorrent-Next.zip` and open `swiftTorrent Next.app`. This local build is ad hoc signed. It has no notarization or automatic updates.
2. Open **Settings → Transfers** to choose the download limit and seed ratio. Set the download location in **Settings → Folders** and select **Save Changes**. The default is `~/Downloads/swiftTorrent Next`.
3. Use **Add Torrent** (⌘N) for magnets and files, or drop a torrent file onto the queue to start it immediately. Under **Filter by type**, click Movies, TV Shows or Other. Click again to clear it. Combine this with an activity or search with ⌘F. Activity counts reflect the selected type. Use the × beside the category in the queue heading to clear it without resetting search or activity. Select a transfer to inspect its progress, priority, category or wanted files. Toggle the inspector with ⌘I. Removing a transfer from the Mac app keeps the files.
4. Follow the [Sonarr and Radarr setup guide](docs/arr-integration.md) for the native Transmission connection and optional On Grab metadata.

The beta keeps its own engine state, password and metadata in `~/Library/Application Support/swiftTorrent Next`. It does not import the 0.35 queue, settings or partially downloaded data. Keep the two clients in separate download directories. Avoid having both clients manage the same release. Quitting Next shuts down its private engine.

## Posters and navigation

Choose **Settings → Posters** and test each service using its server URL and API key. Use the list (⌘1) for speeds and estimates, or the gallery (⌘2) for posters. Both keep the same sort order, filters and selection. In the gallery, select a cover and use the arrow keys to browse. Click the artwork in the inspector for a larger preview. Right-click a transfer and choose **Refresh Poster** to retry a missing or outdated image.

**All Transfers** combines torrents and active SABnzbd queue entries. A blue network icon marks torrents and an orange cloud marks Usenet. Hover for the source name or search for `torrent` or `usenet`. The list, posters, sort options, filters and transfer counts cover both sources. A mixed series shows both icons, with one icon beside each episode.

When multiple TV transfers match, the gallery shows one poster per series. Click the poster or its list row to reveal seasons. Click a season to collapse it. Select an episode to inspect that transfer, or use its pause button and context menu directly. Season packs and multi-episode releases remain single transfers. Progress is weighted by known download sizes. The sidebar counts individual transfers.

Matching uses TVDB IDs, then Sonarr IDs, then the title and year for manually added releases. Different IDs and missing metadata can leave some releases separate. The first matching transfer determines the series position in the current sort. Seasons and episodes use numerical order.

The gallery uses static thumbnails and short transitions for user actions. Reduce Motion in macOS or in **Settings → Transfers** disables those transitions. The [integration guide](docs/arr-integration.md#connect-posters) explains how artwork is matched and cached.

## SABnzbd

1. Open **Settings → SABnzbd**. Enter your existing server URL, including any reverse proxy prefix, and the full API key from **Config → General** in SABnzbd. Use HTTPS outside a trusted network. For the distinction between the full API key and upload-only NZB key, see the [SABnzbd API guide](https://sabnzbd.org/wiki/configuration/5.2/api).
2. Choose **Test & Save**. The app verifies queue access before storing the URL and key together in macOS Keychain. Redirects are refused, so use the final URL.
3. Choose **Server queue → SABnzbd** for the original server order and queue-wide controls. Search by job name or category, pause or resume a job, or use its ••• menu to change priority, move it to the top or remove it. Removal asks for confirmation and requests that SABnzbd keep downloaded files. **Pause Queue** and **Resume Queue** affect every job on that server, including jobs hidden by search.
4. Drop one local `.nzb` file onto either view or choose **Add → Add NZB** in All Transfers. In the SABnzbd view, use **Add NZB** (⌘N). Uploads use the server defaults and support files up to 32 MiB. Click the host to open the server web interface.

Connect Sonarr and Radarr in **Settings → Posters** to match jobs using their download IDs. The [integration guide](docs/arr-integration.md#usenet-and-the-shared-queue) covers automatic matching and optional callbacks. Use the inspector or right-click a Usenet transfer to manage the remote job. SABnzbd handles download paths and processing. Torrent file selection, local copying, seeding and moving stay limited to torrents. Finished Usenet jobs leave the list when they leave the SABnzbd queue.

A single poller serves both views. While visible, the app checks the server every four seconds with queued work and every 15 seconds when empty or paused. Use ⌘R in the SABnzbd view for a manual refresh. Disconnecting removes the saved key and leaves remote jobs running.

## Organize media

If Sonarr or Radarr imports your downloads, keep automatic copying disabled. Otherwise choose destinations for movies and TV shows in **Settings → Folders**. **Copy Media** copies completed, wanted media and sidecar files into folders such as `Film (2025)` or `Series/Season 02`. It preserves the original for seeding and reports a conflict if an existing file differs. Automatic copying requires an On Grab match and remembers successful imports across launches.

**Move Torrent** asks Transmission to relocate the entire payload after confirmation. It requires a new destination and changes the path seen by other clients. Use Copy Media to add an episode to an existing season folder.

## Design and resource use

The new Swift package owns presentation, media organization and metadata. [Transmission](https://github.com/transmission/transmission/releases/tag/4.1.5) handles peer traffic, piece verification, queueing, resume data and its [RPC interface](https://github.com/transmission/transmission/blob/main/docs/rpc-spec.md). This keeps the protocol implementation replaceable and gives Sonarr and Radarr a native endpoint.

Stack samples from 0.35 repeatedly showed store decoding and normalization inside priority lookups and sorting. This build loads metadata once, sorts in memory and only requests file lists for an expanded inspector. The app refreshes after actions and coalesces concurrent refreshes. The normal interval is 2 seconds during traffic or verification, 6 seconds at rest and 12 seconds when hidden. Unchanged snapshots leave the displayed rows alone.

Unmatched media gets a local illustration. The bandwidth graph uses the last 30 queue samples and adds no timer. This beta uses the bundled Transmission web interface and omits the Sparkle updater. The 0.35 project, native bridge and frameworks are retained for comparison. The new build uses the existing icon and grab scripts. Open `Package.swift` for the new code. The Xcode project still builds [0.35](https://github.com/maxhewett/swiftTorrent/tree/a1f138f5).

## Build and verify

Use an Apple Silicon Mac with full Xcode installed. The first build needs network access for four SHA-256-pinned Homebrew bottles. The preparation script relocates the libraries into the app and caches downloads under `.build`.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/build.sh
xcrun swift test
python3 scripts/profile.py 100
```

The build writes an app and ZIP under `release-artifacts/`. Set `SIGN_IDENTITY` to a Developer ID Application identity to sign with the hardened runtime. Notarization is a separate step. License notices are in `Contents/Resources/Licenses`.

The tests use a local daemon with generated fixtures, including restart and paused state. Profiling uses separate loopback ports 29091 and 28180. Set the same ARTIFACT_DIR environment variable for the build and profiler to use a different output folder. The profiler starts the packaged app with a temporary library, checks both grab scripts, the web UI and legacy RPC, then verifies a 64 MiB private download from a loopback web seed alongside 100 paused magnets. It reports process CPU time as a percentage of one core and sums resident memory, which can count shared pages twice. It does not simulate a busy public swarm or a live *arr import.


To profile gallery mode, run `python3 scripts/profile.py 100 --posters /path/to/jpeg-folder` with a folder of sample `.jpg` files. A temporary loopback server emulates both services, maps 100 transfers including multi-season series to six shared covers and checks for duplicate poster fetches. The profiler uses a temporary cache and skips user Keychain access. Add `--usenet` to include two mock SABnzbd jobs matched by Sonarr and Radarr in the same gallery.
