# swiftTorrent

A standalone macOS torrent client for Apple Silicon, targeting macOS 15 and later. The SwiftUI app manages a private Transmission 4.1.5 process. The engine, libraries, web client and Sonarr and Radarr scripts ship inside one app. No separate service or package manager is required at runtime.

## Get started

1. Unzip `swiftTorrent.zip` and open `swiftTorrent.app`. The swiftTorrent menu includes **Check for Updates…** and stable and beta update channels.
2. Open **Settings → Transfers** to choose the download limit. Set a seed ratio in **Seeding & Cleanup**. Set the download location in **Settings → Folders** and select **Save Changes**. The default is `~/Downloads/swiftTorrent`.
3. Use **Add Torrent** (⌘N) for magnets and files, or drop a torrent file onto the queue to start it immediately. Choose TV Shows, Movies or Other in the sidebar. Use **Filter** under the heading to choose a status or source or press ⌘F to search. **All Transfers** resets the filters. Select a transfer to inspect its progress, priority, category or wanted files. Toggle the inspector with ⌘I. Removing a transfer from the Mac app keeps the files.
4. Follow the [Sonarr and Radarr setup guide](docs/arr-integration.md) for the native Transmission connection and optional On Grab metadata.

The Dock icon shows download and upload speeds and a badge with the number of active downloads. Both include SABnzbd when connected. In **Settings → Dock & Motion** you can hide the badge or overlay, pick one speed or the estimated time remaining, and change the style. swiftTorrent reuses your Dock preferences from 0.35.

## Choose torrent files

Select a torrent and open **Files** in the inspector, or right-click a transfer and choose **Choose Files…**. Uncheck a file to skip it. Use **File Options** to change a whole file type or all matching search results. The search includes folder names so you can find a season in a large pack. Set **High**, **Normal** or **Low** beside each selected file. **File Options → Priority for Selected Matches** updates only checked files in the current search. On the web, open a torrent’s **Details and actions → Files** to set individual priorities. Higher priority asks Transmission to favour those files within that torrent. Skipping keeps any data already on disk.

In **Add Torrent**, select **Choose files before downloading** to review a torrent file while it’s paused. A paused magnet must be resumed to fetch its file list.

In **Settings → Transfers → Torrent files**, enable **Limit file types** and save. Expand **Allowed extensions** and enter types such as `mkv, mp4, srt` or choose a preset from **Download**. Matching ignores case and accepts a leading dot. The rule skips other extensions and extensionless files. A torrent with no wanted files pauses until you choose files and resume it. SABnzbd manages its own files.

The rule runs once per new torrent. Changing it leaves existing choices intact. To apply it to an existing torrent use **Files → Select → Skip Disallowed Types**. Direct torrent file adds wait for filtering before starting. Magnets and transfers added directly to Transmission, including by Sonarr and Radarr, are filtered on the first refresh with metadata. They can receive some data before that refresh. BitTorrent pieces can also contain bytes from adjacent skipped files.

## Web UI

For Sonarr and Radarr, use the Transmission port, username and password in **Settings → Download Client**. [Troubleshoot a login failure after upgrading](docs/arr-integration.md#connect-the-download-client).

On this Mac choose **Window → Open Web UI**. The app opens a signed-in browser tab. The dashboard listens only on this Mac by default, normally at `http://127.0.0.1:18181/`. If an earlier client uses that port, the dashboard uses 18182.

To use a phone or another computer on your home network, keep swiftTorrent running on the Mac.

1. Open **Settings → Web UI**. Under **Share on**, select this Mac’s private IPv4 address for your home network.
2. On the other device, open the displayed HTTP address, including its port. Select **Copy Key** on the Mac and paste the key into the browser. Only select **Remember this browser** on a trusted device. This stores the key in that browser’s local storage.
3. To stop sharing, set **Share on** to **Off**. Use **Reset Key** to revoke every browser’s access. If the Mac’s address changes, refresh the addresses and select the new one.

Use only on a trusted network. HTTP transmits the access key and queue data without encryption. Anyone with the key and network access can manage your downloads. Never forward the port to the internet. The browser does not need your Transmission password or media server API keys.

On iPhone, open the address in Safari and choose **Share → Add to Home Screen**. Enable **Open as Web App** if offered. Open swiftTorrent from the Home Screen and enter the key there if prompted. The Mac and home network connection are still required.

Scroll down to keep live rates and status filters at the top. Tap the app name to return to the graph. On touch screens, the bottom bar holds search, filters, sorting and Add. Swipe the status row sideways for more filters. On narrow screens, drag a sheet down by its handle to close it.

Choose gallery or list, select a show to see its seasons and episodes, or filter by source or category. Drag across the graph to inspect recent samples. Use **Add transfer** for a magnet or a single torrent file, or an NZB when SABnzbd is connected. The file limit is 8 MiB. Removing a job keeps the downloaded files. Web settings include compact mode, reduced motion and controls for the entire SABnzbd queue.

## Upgrading from 0.35

Keep your download drives connected and quit any earlier beta before opening the update. swiftTorrent keeps its original bundle identifier and uses `~/Library/Application Support/swiftTorrent`. An existing beta engine directory is reused in place. The engine stops when you quit.

On first launch swiftTorrent reads the old queue, save paths, categories, pause choices, media hints, import history and compatible folder and seeding settings. It keeps the old files. Previously imported hashes are recorded so removing a torrent won't bring it back on the next launch. Missing directories are retried at startup. The app reports how many transfers it couldn't restore.

Transmission starts with the saved v1 magnets. It may need peers to fetch metadata and must verify existing data. Libtorrent resume data, per-file priorities, skipped-file choices and previous upload statistics don't transfer. Review selective downloads before resuming. Pure v2 magnets can't be restored by this importer. The old web interface has been replaced. See the [local client compatibility notes](docs/arr-integration.md#connect-the-download-client).

## Posters and navigation

Choose **Settings → Sonarr & Radarr** and test each service using its server URL and API key. Use the list (⌘1) for speeds and estimates, or the gallery (⌘2) for posters. Both keep the same sort order, filters and selection. The gallery’s size slider changes how many covers fit per row. Use ⌘− and ⌘= to step through sizes. The app remembers the cover size and adjusts the column count when you resize the window or open the inspector. In the gallery, use the arrow keys to browse and press Return to open a series. Click the artwork in the inspector for a larger preview. Right-click a transfer and choose **Refresh Poster** to retry a missing or outdated image.

**All Transfers** combines torrents and active SABnzbd queue entries. Blue **Torrent** and green **Usenet** labels identify the source. Search for either name to filter the list. The list, posters, sort options, filters and transfer counts cover both sources. A mixed series shows both icons, with the source beside each episode.

When multiple TV transfers match, the gallery shows one poster per series. Select its poster to focus on a single series. **Back to Transfers** or Escape takes you back to its place in the gallery. In the list, select the show row to expand its seasons inline. Click a season to collapse it. Select an episode to inspect that transfer, or use its pause button and context menu directly. Season packs and multi-episode releases remain single transfers. Progress is weighted by known download sizes. The sidebar counts individual transfers.

Open, drop or paste a magnet link in **Add Torrent**. Choose **Match Title…** to search by title or reuse a match from the queue. You can also open **Match Title…** or **Edit Match…** in the inspector for a torrent or SABnzbd job.

1. Choose **TV show** or **Movie** and enter the title. Choose Sonarr or Radarr for a full lookup, including titles outside your library. **My Sonarr library** and **My Radarr library** restrict results to existing entries.
2. Press **Search**, select a result by its poster and year, then choose **Use Match**. For a season pack, enter comma-separated season numbers and leave Episodes empty. **Save Title Only** stores a custom title without a poster.
3. The match updates local metadata and the torrent category. Existing imports, original filenames and SABnzbd categories stay in place. Manual decisions take precedence over later grab callbacks.

Enabled Trakt and TheTVDB credentials saved in earlier versions also appear as search options on this Mac. See [title search and artwork](docs/arr-integration.md#connect-posters) for details about requests and caching.

Matching uses TVDB IDs, then Sonarr IDs, then the title and year for manually added releases. Different IDs and missing metadata can leave some releases separate. The first matching transfer determines the series position in the current sort. Seasons and episodes use numerical order.

Gallery covers tilt with the pointer. Reduce Motion in macOS or **Settings → Dock & Motion** turns off this effect and the transitions. The [integration guide](docs/arr-integration.md#connect-posters) explains how artwork is matched and cached.

## SABnzbd

1. Open **Settings → SABnzbd**. Enter your existing server URL, including any reverse proxy prefix, and the full API key from **Config → General** in SABnzbd. Use HTTPS outside a trusted network. For the distinction between the full API key and upload-only NZB key, see the [SABnzbd API guide](https://sabnzbd.org/wiki/configuration/5.2/api).
2. Choose **Test & Save**. The app verifies queue access before storing the URL and key together in macOS Keychain. Redirects are refused, so use the final URL.
3. Use **Filter** to show all sources, torrents or Usenet. **Filter → SABnzbd Queue** pauses or resumes the entire Usenet queue, including hidden jobs. Select a job for its priority and position controls. Removing a job asks SABnzbd to keep its files.
4. Drop one local `.nzb` file onto Transfers or choose **Add → Add NZB** (⇧⌘N). Uploads use the server defaults and support files up to 32 MiB.

Connect Sonarr and Radarr in **Settings → Sonarr & Radarr** to match jobs using their download IDs. The [integration guide](docs/arr-integration.md#usenet-and-the-shared-queue) covers automatic matching and optional callbacks. Use the inspector or right-click a Usenet transfer to manage the remote job. SABnzbd handles download paths and processing. Torrent file selection, local copying, seeding and moving stay limited to torrents. Finished Usenet jobs leave the list when they leave the SABnzbd queue.

While visible, the app checks the server every four seconds with queued work and every 15 seconds when empty or paused. Use ⌘R for a manual refresh. Disconnecting removes the saved key and leaves remote jobs running.

## Organise media

Open **Organise** in the sidebar. Set separate, non-overlapping Downloads, Movies and TV folders in **Settings → Folders**. Only one media destination is required. **Scan Folders** looks for named releases in Downloads and recognised category folders, movie folders with a release year, show names containing dots or underscores, and season names like S01. **Scan every 6 hours** is optional and works while swiftTorrent is running. Scans skip recent changes (ten minutes), hidden items, links and known queue paths. They stop after 20,000 directory entries. The queue refresh timer never scans folders.

Choose **Review Next** to work through the list, or open any item in **To review**. Each decision opens the next item for review. **Later** sets an item aside and **Worklist** returns to the list without making a decision. Open the **Later** tab to resume saved items. They carry over between scans while the app is open if the suggestion is unchanged. **Done** lists decisions from the current scan, including skipped items. The sidebar count tracks **To review**.

Compare the original and proposed locations before approving a change. Expand **Files and locations** to see the full paths and individual files. **Copy to Movies** and **Copy to TV Shows** keep the originals. If every proposed library file exists with the expected size, **Verify & Move to Trash…** asks for confirmation, compares contents and checks the queue again before moving verified download files to the Mac Trash. It leaves the enclosing folder and unlisted files alone. **Rename Folder** changes the name in place without merging. Check any paths managed by other apps before renaming. **Skip** and **Keep Both** leave the files untouched and move the item to **Done** until the next scan. Scheduled checks never approve changes.

Use **Review Folder…** to check a specific folder. Use the **…** menu to copy completed torrents or open cleanup settings. Only local files and mounted folders are accessible. Connecting SABnzbd does not give swiftTorrent access to remote files.

If Sonarr or Radarr imports your downloads, keep automatic copying disabled. Otherwise choose destinations for movies and TV shows in **Settings → Folders**. **Copy Media** copies completed, wanted media and sidecar files into folders such as `Film (2025)` or `Series/Season 02`. It preserves the original for seeding and reports a conflict if an existing file differs. **Copy completed media** organizes new completions and existing finished transfers with a recognized media type. **Copy Completed Torrents** runs a single batch and retries failures. The app remembers successful imports across launches.

A pack remains one transfer. Each file’s episode marker takes precedence over its season folder and then the release season. For example, `S01E04.mkv` and `Season 2/03.mkv` go into separate seasons. A multi-season pack with an ambiguous episode stops for review. Files with the same destination never overwrite one another.

**Review Folder…** inspects one movie or series directory on demand. Preview the proposed library paths before copying. Optionally confirm moving newly copied originals to the Trash after verification. Active torrent folders and the configured download directory are protected. Unrelated files and existing duplicates stay in place.

**Settings → Seeding & Cleanup** can remove completed torrents from the queue at a target ratio or after a chosen amount of seeding time. Both options default to off. Queue removal keeps files on disk. Configured imports must finish before removal.

**Move Torrent** asks Transmission to relocate the entire payload after confirmation. It requires a new destination and changes the path seen by other clients. Use Copy Media to add an episode to an existing season folder.

## Design and resource use

The new Swift package owns presentation, media organization and metadata. [Transmission](https://github.com/transmission/transmission/releases/tag/4.1.5) handles peer traffic, piece verification, queueing, resume data and its [RPC interface](https://github.com/transmission/transmission/blob/main/docs/rpc-spec.md). This keeps the protocol implementation replaceable and gives Sonarr and Radarr a native endpoint.

Stack samples from 0.35 repeatedly showed store decoding and normalization inside priority lookups and sorting. This build loads metadata once, sorts in memory and requests torrent manifests only when showing files or processing a completed transfer. A single background worker imports media without polling the filesystem. Time-based cleanup requests cumulative seeding times in one batch at most once a minute. The app refreshes after actions and coalesces concurrent refreshes. The normal interval is 2 seconds during traffic or verification, 6 seconds at rest and 12 seconds when hidden. Unchanged snapshots leave the displayed rows alone.

Unmatched media gets a local illustration. The bandwidth graph uses the last 30 queue samples and adds no timer. The `swiftTorrent` Xcode scheme builds the sources under `Sources/` with Sparkle, the original icon and the updater. Swift Package Manager supports development and tests. The legacy bridge and client sources remain for reference.

## Build and verify

Use an Apple Silicon Mac with full Xcode installed. The first build needs network access for the pinned Sparkle package and four SHA-256-pinned Homebrew bottles. The preparation script relocates the libraries into the app and caches downloads under `.build`.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/build.sh
xcrun swift test
python3 scripts/profile.py 100
```

The Xcode archive build writes an ad hoc signed app and ZIP under `release-artifacts/`. Set `SIGN_IDENTITY` to a Developer ID Application identity to sign with the hardened runtime. Notarization is a separate step. License notices are in `Contents/Resources/Licenses`.

ShipHook uses `swiftTorrent.xcodeproj` and the shared `swiftTorrent` scheme. Archive the Release configuration with Developer ID, notarize and publish through ShipHook using the existing Sparkle signing key. The archive phase embeds and signs Transmission. Keep the build number increasing and place optional HTML notes under `docs/release-notes/<version>.html`. ShipHook manages the stable and beta appcasts. A local build does not publish an update.

The tests use a local daemon with generated fixtures, including restart and paused state. Profiling uses separate loopback ports 29091, 28180 and 28181. Set the same ARTIFACT_DIR environment variable for the build and profiler to use a different output folder. The profiler starts the packaged app with a temporary library, checks both grab scripts, dashboard authentication, transfer controls, the Transmission web client and legacy RPC, then verifies a 64 MiB private download from a loopback web seed alongside 100 paused magnets. It checks the organized season copy, intact original and saved receipt. It reports process CPU time as a percentage of one core and sums resident memory, which can count shared pages twice. It does not simulate a busy public swarm or a live *arr import.


To profile gallery mode, run `python3 scripts/profile.py 100 --posters /path/to/jpeg-folder` with a folder of sample `.jpg` files. A temporary loopback server emulates both services, maps 100 transfers including multi-season series to six shared covers and checks for duplicate poster fetches. The profiler uses a temporary cache and skips user Keychain access. Add `--usenet` to include two mock SABnzbd jobs matched by Sonarr and Radarr in the same gallery.
