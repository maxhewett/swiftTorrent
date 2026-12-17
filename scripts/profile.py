"""Exercise the packaged UI and daemon with a private, localhost-only web seed."""
import argparse
import base64
import hashlib
import http.client
import http.server
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import threading
import time
import urllib.parse

APP = Path(__file__).resolve().parents[1] / os.environ.get("ARTIFACT_DIR", "release-artifacts") / "swiftTorrent.app/Contents"
PIECE = bytes(range(256)) * 1024
COUNT = 256
SIZE = len(PIECE) * COUNT


class Seed(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def serve_art(self):
        if not self.server.posters or self.headers.get("X-Api-Key") != "fixture":
            self.send_error(403)
            return
        service, _, _, action, *tail = self.path.split("?", 1)[0].strip("/").split("/")
        if service not in ["Sonarr", "Radarr"]:
            self.send_error(404)
            return
        if action == "queue":
            items = []
            for index in range(self.server.count):
                if (index % 2 == 0) == (service == "Sonarr"):
                    key = hashlib.sha1(f"fixture-{index}".encode()).hexdigest()
                    field = "seriesId" if service == "Sonarr" else "movieId"
                    items.append({"downloadId": key.upper(), field: index % 6 + 1})
            if self.server.usenet:
                if service == "Sonarr":
                    items.append(dict(downloadId="SABNZBD_NZO_SHOW", seriesId=1,
                                      series=dict(id=1, title="Offline Sample"),
                                      episode=dict(seasonNumber=2, episodeNumber=2)))
                else:
                    items.append(dict(downloadId="SABnzbd_nzo_film", movieId=2,
                                      movie=dict(id=2, title="Movie Sample", year=2025)))
            data = json.dumps({"records": items, "totalRecords": len(items)}).encode()
            mime = "application/json"
        elif action == "mediacover" and tail[1] == "poster-500.jpg":
            with self.server.lock:
                self.server.art_hits.append(self.path)
            data = self.server.posters[(int(tail[0])-1) % len(self.server.posters)].read_bytes()
            mime = "image/jpeg"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        fields = urllib.parse.parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        if (self.path != "/sabnzbd/api" or fields.get("apikey") != ["fixture"]
                or fields.get("mode") != ["queue"] or "name" in fields):
            self.send_error(403)
            return
        self.server.sab_reads += 1
        slots = [dict(nzo_id=f"SABnzbd_nzo_{name}", filename=f"sample-{name}", status="Paused",
                      percentage=35, mb="256", mbleft="166.4") for name in ["show", "film"]]
        data = json.dumps({"queue": dict(paused=True, slots=slots, noofslots_total=len(slots))}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if "/api/v3/" in self.path:
            self.serve_art()
            return
        start, end = map(int, re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers["Range"]).groups())
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {start}-{end}/{SIZE}")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        try:
            while start <= end:
                block = PIECE[:min(65536, end - start + 1)]
                self.wfile.write(block)
                start += len(block)
                time.sleep(0.008)
        except (ConnectionResetError, BrokenPipeError):
            pass


def stats(pids):
    lines = subprocess.check_output(["ps", "-p", ",".join(map(str, pids)), "-o", "pid=,time=,rss="], text=True)
    result = {}
    for line in lines.splitlines():
        pid, cpu, rss = line.split()
        mins, seconds = cpu.split(":")
        result[int(pid)] = (60 * int(mins) + float(seconds), int(rss))
    return result


def measure(label, pids, seconds):
    start = time.monotonic()
    before = stats(pids)
    time.sleep(seconds)
    after = stats(pids)
    elapsed = time.monotonic() - start
    cpu = [100 * (after[p][0] - before[p][0]) / elapsed for p in pids]
    print(f"{label}, {elapsed:.1f}s: UI {cpu[0]:.2f}%, engine {cpu[1]:.2f}%, total {sum(cpu):.2f}%, "
          f"RSS sum {sum(x[1] for x in after.values()) / 1024:.1f} MiB", flush=True)


def profile(app, root, seed):
    headers = {"Content-Type": "application/json"}
    def rpc(method, **params):
        for _ in range(2):
            conn = http.client.HTTPConnection("127.0.0.1", 29091, timeout=4)
            conn.request("POST", "/transmission/rpc", json.dumps(dict(jsonrpc="2.0", id=1, method=method,
                                                                      params=params)), headers)
            response = conn.getresponse()
            data = response.read()
            conn.close()
            if response.status == 409:
                headers["X-Transmission-Session-Id"] = response.getheader("X-Transmission-Session-Id")
                continue
            assert response.status == 200, response.status
            result = json.loads(data)
            assert "result" in result, result.get("error")
            return result["result"]
        raise RuntimeError("Session handshake failed")

    for _ in range(100):
        if app.poll() is not None:
            raise RuntimeError("App stopped during startup")
        try:
            password = (root / "rpc.key").read_text()
            headers["Authorization"] = "Basic " + base64.b64encode(f"swiftTorrent:{password}".encode()).decode()
            info = rpc("session_get", fields=["config_dir"])
            assert Path(info["config_dir"]).resolve() == (root / "Engine").resolve()
            break
        except (FileNotFoundError, ConnectionRefusedError):
            time.sleep(0.1)
    else:
        raise RuntimeError("Isolated app did not start")
    # Transmission can be ready before SwiftUI has started the On Grab listener.
    for _ in range(100):
        try:
            with socket.create_connection(("127.0.0.1", 28180), timeout=1):
                break
        except ConnectionRefusedError:
            time.sleep(0.1)
    else:
        raise RuntimeError("Isolated grab listener did not start")
    child = int(subprocess.check_output(["pgrep", "-P", str(app.pid), "-x", "transmission-daemon"]))
    pids = [app.pid, child]
    # Sonarr and Radarr request their own challenge before the first RPC POST.
    legacy_headers = {"Authorization": headers["Authorization"], "Accept": "application/json"}
    legacy = http.client.HTTPConnection("127.0.0.1", 29091, timeout=4)
    legacy.request("GET", "/transmission/rpc", headers=legacy_headers)
    challenge = legacy.getresponse()
    assert challenge.status == 409 and challenge.getheader("X-Transmission-Session-Id")
    legacy_headers["X-Transmission-Session-Id"] = challenge.getheader("X-Transmission-Session-Id")
    legacy_headers["Content-Type"] = "application/json"
    challenge.read()
    legacy.close()
    legacy = http.client.HTTPConnection("127.0.0.1", 29091, timeout=4)
    legacy.request("POST", "/transmission/rpc", json.dumps({"method": "session-get"}), legacy_headers)
    reply = legacy.getresponse()
    assert reply.status == 200 and json.loads(reply.read())["result"] == "success"
    legacy.close()
    web = http.client.HTTPConnection("127.0.0.1", 29091, timeout=4)
    web.request("GET", "/transmission/web/", headers=headers)
    page = web.getresponse()
    assert page.status == 200 and b"<html" in page.read().lower()
    web.close()

    keyfile = root / "dashboard.key"
    assert keyfile.stat().st_mode & 0o777 == 0o600
    dashboard_key = keyfile.read_text()

    def dashboard(path, action=None, authenticated=True, expected=200, etag=None):
        client = http.client.HTTPConnection("127.0.0.1", 28181, timeout=8)
        fields = {"Content-Type": "application/json"}
        if etag:
            fields["If-None-Match"] = etag
        if authenticated:
            fields["Authorization"] = "Bearer " + dashboard_key
        try:
            client.request("GET" if action is None else "POST", path,
                           None if action is None else json.dumps(action), fields)
            response = client.getresponse()
            data = response.read()
            dashboard.tag = response.getheader("ETag")
            assert response.status == expected, (path, response.status)
            assert dashboard_key.encode() not in data and password.encode() not in data
            return data
        finally:
            client.close()

    assert b"swiftTorrent" in dashboard("/", authenticated=False)
    assert b"api/state" in dashboard("/app.js", authenticated=False)
    assert dashboard("/motion.js", authenticated=False)
    assert json.loads(dashboard("/manifest.webmanifest", authenticated=False))["display"] == "standalone"
    dashboard("/api/state", authenticated=False, expected=401)
    dashboard("/dashboard.key", expected=404)
    dashboard("/transmission/rpc", {}, expected=404)
    dashboard("/api/action", {"action": "pauseQueue", "server": "stale"}, expected=400)
    count = seed.count
    for index in range(count):
        key = hashlib.sha1(f"fixture-{index}".encode()).hexdigest()
        # Match the mock Sonarr ID and distribute each show across multiple seasons.
        title = f"Example.{index}"
        if index % 2 == 0:
            title = f"Example.{index % 6}.S{index // 60 + 1:02d}E{index // 6 % 10 + 1:02d}"
        magnet = f"magnet:?xt=urn:btih:{key}&dn={title}"
        if index == 0:
            dashboard("/api/action", dict(action="magnet", value=magnet, paused=True, category="tv"))
        else:
            rpc("torrent_add", filename=magnet, paused=True, labels=["tv" if index % 2 == 0 else "movie"])
    print(f"Additional paused magnets: {count}", flush=True)
    # One private file with known SHA-1 piece hashes and no trackers.
    url = f"http://127.0.0.1:{seed.server_port}/test.mkv".encode()
    pieces = hashlib.sha1(PIECE).digest() * COUNT
    info = (f"d6:lengthi{SIZE}e4:name8:test.mkv12:piece lengthi{len(PIECE)}e6:pieces{len(pieces)}:".encode()
            + pieces + b"7:privatei1ee")
    torrent = b"d4:info" + info + f"8:url-list{len(url)}:".encode() + url + b"e"
    rpc("session_set", speed_limit_down_enabled=True, speed_limit_down=3072)
    dashboard("/api/action", dict(action="torrent", value=base64.b64encode(torrent).decode(), paused=True))
    subprocess.run([str(APP / "Resources/ArrScripts/sonarr_swifttorrent_grab.sh")], check=True,
                   env=dict(os.environ, sonarr_download_id=hashlib.sha1(info).hexdigest(), sonarr_series_title="Offline Sample", sonarr_series_id="1",
                            sonarr_release_seasonnumber="2", sonarr_release_episodenumbers="1",
                            SWIFTTORRENT_WEBUI_BASE_URL="http://127.0.0.1:28180"))
    film = hashlib.sha1(b"radarr-fixture").hexdigest()
    subprocess.run([str(APP / "Resources/ArrScripts/radarr_swifttorrent_grab.sh")], check=True,
                   env=dict(os.environ, radarr_download_id=film, radarr_movie_title="Movie Sample", radarr_movie_id="2",
                            radarr_movie_year="2025", SWIFTTORRENT_WEBUI_BASE_URL="http://127.0.0.1:28180"))
    time.sleep(3)
    grabs = json.loads((root / "library.json").read_text())["grabs"]
    assert grabs[film]["mediaID"] == 2
    assert grabs[hashlib.sha1(info).hexdigest()]["mediaID"] == 1
    assert grabs[film]["year"] == 2025
    assert grabs[hashlib.sha1(info).hexdigest()]["season"] == 2
    assert len(rpc("torrent_get", fields=["id"])["torrents"]) == count + 1
    if seed.posters:
        assert seed.art_hits, "Gallery did not request any artwork. Check window visibility."
    if seed.usenet:
        assert seed.sab_reads > 0, "The mixed queue never requested SABnzbd jobs"
    measure("Paused", pids, 8)
    queue = json.loads(dashboard("/api/state"))
    assert dashboard.tag
    assert not dashboard("/api/state", etag=dashboard.tag, expected=304)
    assert queue["online"] and queue["sab"] == bool(seed.sab_reads)
    assert sum(row["usenet"] for row in queue["rows"]) == (2 if seed.sab_reads else 0)
    target = hashlib.sha1(info).hexdigest()
    row = next(row for row in queue["rows"] if row["id"] == target)
    assert row["paused"]
    if seed.art_hits:
        assert dashboard("/api/poster/" + target).startswith(b"\xff\xd8")
    def current_files():
        return json.loads(dashboard("/api/action", dict(action="files", id=target)))
    assert current_files()[0]["wanted"]
    for level in (-1, 1, 0):
        dashboard("/api/action", dict(action="filePriority", id=target, index=0, priority=level))
        assert current_files()[0]["priority"] == level
    print("Verified per-file Low, High and Normal priority", flush=True)
    dashboard("/api/action", dict(action="resume", id=target))
    print("Verified bundled dashboard, access controls, queue and transfer actions", flush=True)
    def progress():
        return rpc("torrent_get", ids=[hashlib.sha1(info).hexdigest()], fields=["percent_done", "rate_download", "error_string"])["torrents"][0]
    for _ in range(25):
        time.sleep(1)
        if progress()["percent_done"] > 0.05:
            break
    print("Before", progress(), flush=True)
    measure("Downloading", pids, 10)
    print("After", progress(), flush=True)
    for _ in range(45):
        if progress()["percent_done"] == 1:
            break
        time.sleep(1)
    assert progress()["percent_done"] == 1, progress()
    assert (root / "swiftTorrent/test.mkv").read_bytes() == PIECE * COUNT
    time.sleep(5)
    organized = root / "TV/Offline Sample/Season 02/test.mkv"
    for _ in range(12):
        if organized.exists():
            break
        time.sleep(1)
    assert organized.read_bytes() == (root / "swiftTorrent/test.mkv").read_bytes()
    receipts = json.loads((root / "library.json").read_text())["receipts"]
    assert list(receipts) == [hashlib.sha1(info).hexdigest()]
    print("Verified automatic season import, receipt and intact seeding file", flush=True)
    stamp = organized.stat().st_mtime_ns
    measure("Seeding", pids, 8)
    assert organized.stat().st_mtime_ns == stamp
    if seed.posters:
        cached = list((root / "Posters").glob("*/*.jpg"))
        print(f"Poster requests: {len(seed.art_hits)}, JPEGs cached: {len(cached)}")
        assert 0 < len(seed.art_hits) == len(set(seed.art_hits)) == len(cached)
        if count >= 6:
            assert all(any(s in url for url in seed.art_hits) for s in ("Sonarr", "Radarr"))



if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("count", type=int, nargs="?", default=0)
    parser.add_argument("--posters", type=Path, help="Serve sample JPEGs from this folder to test the gallery")
    parser.add_argument("--usenet", action="store_true", help="Add a simulated SABnzbd queue to the gallery")
    args = parser.parse_args()
    if args.usenet and not args.posters:
        parser.error("--usenet requires --posters")
    for port in [28180, 28181, 29091]:
        with socket.socket() as check:
            if check.connect_ex(("127.0.0.1", port)) == 0:
                raise RuntimeError("The isolated profiling ports are busy.")
    with tempfile.TemporaryDirectory() as folder, http.server.ThreadingHTTPServer(("127.0.0.1", 0), Seed) as seed:
        seed.count = args.count
        seed.usenet = args.usenet
        seed.sab_reads = 0
        seed.posters = sorted(args.posters.glob("*.jpg")) if args.posters else []
        seed.lock = threading.Lock()
        seed.art_hits = []
        env = dict(os.environ, TMPDIR=folder, PATH="/usr/bin:/bin")
        env.pop("ST_TEST_ART_PORT", None)
        env.pop("ST_TEST_SAB_PORT", None)
        if args.usenet:
            env["ST_TEST_SAB_PORT"] = str(seed.server_port)
        launch = [str(APP / "MacOS/swiftTorrent"), "--isolated", "-ApplePersistenceIgnoreState", "YES"]
        if args.posters:
            if not seed.posters:
                raise RuntimeError("Provide a folder containing at least one JPEG.")
            env["ST_TEST_ART_PORT"] = str(seed.server_port)
            launch.extend(["-queueMode", "gallery"])
        threading.Thread(target=seed.serve_forever, daemon=True).start()
        app = subprocess.Popen(launch, env=env)
        try:
            profile(app, Path(folder) / f"swiftTorrent-{app.pid}", seed)
        finally:
            seed.shutdown()
            if app.poll() is None:
                subprocess.run(["swift", "-e", f"import AppKit; _ = NSRunningApplication(processIdentifier: {app.pid})?.terminate()"])
                app.wait(timeout=15)
