# Sonarr and Radarr with swiftTorrent Next

## Connect the download client

Launch Next and open **Settings → Sonarr & Radarr**. In Sonarr or Radarr, go to **Settings → Download Clients → + → Transmission**. Use these values for apps running on the same Mac.

| Setting | Value |
| --- | --- |
| Host | `127.0.0.1` |
| Port | `19091` |
| SSL | Off for local loopback |
| URL base | Keep the Transmission default of `/transmission/` |
| Username | `swiftTorrent` |
| Password | Use **Copy RPC Password** in Next |
| Category | `tv` for Sonarr and `movies` for Radarr |

Use **Test** before saving. The RPC endpoint is `/transmission/rpc`. **Open Web UI** in Next opens the bundled [Transmission web client](http://127.0.0.1:19091/transmission/web/) with the same credentials. Keep Next running while the services need access.

The RPC listener and the separate metadata listener bind to IPv4 loopback. A container or another host has its own loopback address. In that setup, arrange a private tunnel to the Mac and configure remote path mappings if the service sees a different filesystem path. Keep the metadata listener private because it accepts local callbacks without a password.

## Optional On Grab metadata

The download client works without scripts. A grab callback adds title, year, IDs and episode details keyed by torrent hash. Next accepts a callback before or after a torrent appears.

1. Choose **Show Scripts** in Next. Select the matching `sonarr_swifttorrent_grab.sh` or `radarr_swifttorrent_grab.sh`. Copy it to a stable executable location accessible to the service account if needed.
2. In the service, choose **Settings → Connect → + → Custom Script**. Enable **On Grab** and choose the script. The scripts require a POSIX shell and curl.
3. **Test** checks that the script runs. A real grab is required to confirm the metadata match. Select the transfer in Next and check its source, title and IDs.

The scripts POST to `http://127.0.0.1:18180/api/arr/grab`. For a private tunnel set `SWIFTTORRENT_WEBUI_BASE_URL` to the forwarded callback origin, including the port and excluding the path. The scripts do not need an API key. Alternatively use an **On Grab** webhook posting JSON to the same URL. The receiver needs a hexadecimal download ID and a movie or series title.

If a transfer appears without metadata, check the script event log, the callback port and whether the download ID matches the hash in the inspector. If the service handles completed imports, leave automatic copying off and keep the original download path until import finishes.
