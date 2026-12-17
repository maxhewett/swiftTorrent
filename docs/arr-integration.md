# Sonarr and Radarr with swiftTorrent

## Connect the download client

Launch swiftTorrent and open **Settings → Download Client**. In Sonarr or Radarr, go to **Settings → Download Clients → + → Transmission**. Use these values for apps running on the same Mac.

| Setting | Value |
| --- | --- |
| Host | `127.0.0.1` |
| Port | As shown in Settings, usually `19091` |
| SSL | Off for local loopback |
| URL base | Keep the Transmission default of `/transmission/` |
| Username | `swiftTorrent` |
| Password | Use the copy button beside **Password** in swiftTorrent |
| Category | `tv` for Sonarr and `movies` for Radarr |

Use **Test** before saving. In swiftTorrent, **Settings → Web UI → Download Client** takes you to these credentials. The Web UI access key is for browsers only. The RPC endpoint is `/transmission/rpc`. **Open Transmission Web UI** under **Settings → Download Client** opens the bundled [Transmission web client](http://127.0.0.1:19091/transmission/web/) with the same credentials. Keep swiftTorrent running while the services need access.

Upgrades from 0.35 also listen locally on the previous Web UI port (normally 8080). Sonarr and Radarr request a session ID with `GET /transmission/rpc` and use it with `POST /transmission/rpc`. Grab callbacks use `POST /api/arr/grab`. The compatibility RPC endpoint honors your previous login, including an empty login if you had none. Use `127.0.0.1` or `localhost`. If the old port was 19091, the private engine moves to 19092. The [swiftTorrent dashboard](../README.md#web-ui) uses a separate port and access key. Enable home network access in **Settings → Web UI**. RPC and grab endpoints remain local.

**Authentication failure after upgrading?** Versions 1.0 through 1.0.2 only handled POST on the old port. If Sonarr or Radarr runs on this Mac, edit the existing Transmission entry. Keep its host (`localhost` or `127.0.0.1`) so remote path mappings continue to match. Update the port, username and password together from **Settings → Download Client**, keep the category and directory settings, then choose **Test → Save**. There is no need to enable dashboard sharing.

The RPC listener and the separate metadata listener bind to IPv4 loopback. A container or another host has its own loopback address. In that setup, arrange a private tunnel to the Mac and configure remote path mappings if the service sees a different filesystem path. Keep the metadata listener private because it accepts local callbacks without a password.

## Connect posters

1. Open **Settings → Sonarr & Radarr** in swiftTorrent. Choose **Connect…** next to a service and enter the URL that this Mac uses to reach it. Include any reverse proxy base path, such as `https://media.example/sonarr`. swiftTorrent appends `/api/v3` automatically. Use the final address because redirects are blocked.
2. Copy the service’s API key from its **Settings → General → Security** page. Paste it in the secure field and choose **Test & Connect**. Use HTTPS outside loopback. The URL and key are stored together in macOS Keychain after the service identifies itself.
3. For new grabs, replace any copied scripts with the bundled versions or use the JSON On Grab webhook. These include the service’s own series or movie ID. An older callback with a TVDB or TMDB ID can also resolve a poster from that service’s library.

For a TV or movie transfer without a usable ID, swiftTorrent checks up to 1,000 queue entries for an exact download ID. It reuses matches after the import leaves the queue. An item already gone from the queue with no saved match may keep the local illustration. For these transfers, choose **Match Title…** in the inspector.

**Search** submits the title to the selected provider. [Sonarr series lookup](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V3/Series/SeriesLookupController.cs) and [Radarr movie lookup](https://github.com/Radarr/Radarr/blob/develop/src/Radarr.Api.V3/Movies/MovieLookupController.cs) can query their upstream catalogues. Selecting a result does not add or monitor anything on the server. Choose **My Sonarr library** or **My Radarr library** to fetch your existing library and search it on the Mac. The local catalogue stays in memory for five minutes.

For previous installations, the search menu also checks for enabled Trakt and TheTVDB accounts. It reads the original Keychain entries when you search, including an optional TVDB subscriber PIN. Older preferences are a fallback for missing entries. These accounts are optional. The app does not copy keys to the server or include them in poster requests to image hosts.

Library posters come from the connected service. Lookup results can also include links to artwork on TheTVDB, TMDB or Trakt. swiftTorrent downloads those thumbnails over HTTPS, checks the hostname and caches a local copy. A saved match retains the poster reference across launches.

The app requests the service’s 500-pixel poster on demand. Episodes of the same series share a cache entry. It writes downsampled JPEGs under `~/Library/Caches/swiftTorrent/Posters`, with an 8 MiB decoded image cache per service and periodic disk trimming to 64 MiB per server. After seven days, loading the artwork tries a refresh and falls back to the saved image if the server is unavailable. Right-click a transfer and choose **Refresh Poster** to retry sooner.

To change an address or key, open the menu beside **Test** and choose **Edit Connection…**. The old connection stays active until the new one passes its test.

**Disconnect** removes the server connection from Keychain. Manually selected artwork from an image host can still display. To clear cached images and automatic ID mappings, quit swiftTorrent and remove the Posters cache directory above. This leaves manual title matches intact.

## Usenet and the shared queue

Keep SABnzbd configured as a download client in Sonarr or Radarr. In swiftTorrent, connect the same SABnzbd server under **Settings → SABnzbd** and configure **Settings → Sonarr & Radarr** as above. No additional download client or script is needed for current queue matches.

swiftTorrent joins SABnzbd job IDs to the download IDs returned by [Sonarr](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V3/Queue/QueueController.cs) and [Radarr](https://github.com/Radarr/Radarr/blob/develop/src/Radarr.Api.V3/Queue/QueueController.cs). It requests series and episode details or movie details with the queue page. One cached lookup per service supplies both transfer metadata and poster matches. If the download appears before the metadata, swiftTorrent retries twice at roughly one-minute intervals while the window is visible. On Grab callbacks take precedence and survive a restart.

Episodes with the same series ID share a poster across both sources. SABnzbd controls run on the connected server. Choose **Filter** in Transfers to filter by source. Use **Filter → SABnzbd Queue** to pause or resume the Usenet queue. If multiple jobs are downloading, the sidebar includes their combined speed and the app leaves individual Usenet rates unspecified.

## Optional On Grab metadata

The download client works without scripts. A grab callback adds title, year, IDs and episode details keyed by torrent hash or SABnzbd job ID. swiftTorrent accepts a callback before or after the transfer appears.

1. Choose **Show Scripts** in swiftTorrent. Select the matching `sonarr_swifttorrent_grab.sh` or `radarr_swifttorrent_grab.sh`. Copy it to a stable executable location accessible to the service account if needed.
2. In the service, choose **Settings → Connect → + → Custom Script**. Enable **On Grab** and choose the script. The scripts require a POSIX shell and curl.
3. **Test** checks that the script runs. A real grab is required to confirm the metadata match. Select the transfer in swiftTorrent and check its source, title and IDs.

The scripts POST to `http://127.0.0.1:18180/api/arr/grab`. For a private tunnel set `SWIFTTORRENT_WEBUI_BASE_URL` to the forwarded callback origin, including the port and excluding the path. The scripts do not need an API key. Alternatively use an **On Grab** webhook posting JSON to the same URL. The receiver needs a torrent hash or a `SABnzbd_nzo_…` job ID and a movie or series title.

If a transfer appears without metadata, check the script event log, the callback port and whether the download ID matches the hash or SABnzbd job ID in the inspector. If the service handles completed imports, leave automatic copying off and keep the original download path until import finishes.
