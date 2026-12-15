"""Exercise the packaged UI and daemon with a private, localhost-only web seed."""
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
import sys
import tempfile
import threading
import time

APP = Path(__file__).resolve().parents[1] / os.environ.get("ARTIFACT_DIR", "release-artifacts") / "swiftTorrent Next.app/Contents"
PIECE = bytes(range(256)) * 1024
COUNT = 256
SIZE = len(PIECE) * COUNT


class Seed(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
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
    child = int(subprocess.check_output(["pgrep", "-P", str(app.pid), "-x", "transmission-daemon"]))
    pids = [app.pid, child]
    # Emulate *arr's legacy Transmission handshake as an independent client.
    legacy = http.client.HTTPConnection("127.0.0.1", 29091, timeout=4)
    legacy.request("POST", "/transmission/rpc", json.dumps({"method": "session-get"}), headers)
    reply = legacy.getresponse()
    assert reply.status == 200 and json.loads(reply.read())["result"] == "success"
    legacy.close()
    web = http.client.HTTPConnection("127.0.0.1", 29091, timeout=4)
    web.request("GET", "/transmission/web/", headers=headers)
    page = web.getresponse()
    assert page.status == 200 and b"<html" in page.read().lower()
    web.close()
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    for index in range(count):
        key = hashlib.sha1(f"fixture-{index}".encode()).hexdigest()
        rpc("torrent_add", filename=f"magnet:?xt=urn:btih:{key}&dn=Example.{index}", paused=True,
            labels=["tv" if index % 2 == 0 else "movie"])
    print(f"Additional paused magnets: {count}", flush=True)
    # One private file with known SHA-1 piece hashes and no trackers.
    url = f"http://127.0.0.1:{seed.server_port}/test.mkv".encode()
    pieces = hashlib.sha1(PIECE).digest() * COUNT
    info = (f"d6:lengthi{SIZE}e4:name8:test.mkv12:piece lengthi{len(PIECE)}e6:pieces{len(pieces)}:".encode()
            + pieces + b"7:privatei1ee")
    torrent = b"d4:info" + info + f"8:url-list{len(url)}:".encode() + url + b"e"
    rpc("session_set", speed_limit_down_enabled=True, speed_limit_down=3072)
    rpc("torrent_add", metainfo=base64.b64encode(torrent).decode(), paused=True)
    subprocess.run([str(APP / "Resources/ArrScripts/sonarr_swifttorrent_grab.sh")], check=True,
                   env=dict(os.environ, sonarr_download_id=hashlib.sha1(info).hexdigest(), sonarr_series_title="Offline Sample",
                            sonarr_release_seasonnumber="2", sonarr_release_episodenumbers="1",
                            SWIFTTORRENT_WEBUI_BASE_URL="http://127.0.0.1:28180"))
    film = hashlib.sha1(b"radarr-fixture").hexdigest()
    subprocess.run([str(APP / "Resources/ArrScripts/radarr_swifttorrent_grab.sh")], check=True,
                   env=dict(os.environ, radarr_download_id=film, radarr_movie_title="Movie Sample",
                            radarr_movie_year="2025", SWIFTTORRENT_WEBUI_BASE_URL="http://127.0.0.1:28180"))
    time.sleep(3)
    grabs = json.loads((root / "library.json").read_text())["grabs"]
    assert grabs[film]["year"] == 2025
    assert grabs[hashlib.sha1(info).hexdigest()]["season"] == 2
    assert len(rpc("torrent_get", fields=["id"])["torrents"]) == count + 1
    measure("Paused", pids, 8)
    rpc("torrent_start", ids=[hashlib.sha1(info).hexdigest()])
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
    assert (root / "swiftTorrent Next/test.mkv").read_bytes() == PIECE * COUNT
    time.sleep(5)
    measure("Seeding", pids, 8)


if __name__ == "__main__":
    for port in [28180, 29091]:
        with socket.socket() as check:
            if check.connect_ex(("127.0.0.1", port)) == 0:
                raise RuntimeError("The isolated profiling ports are busy.")
    with tempfile.TemporaryDirectory() as folder, http.server.ThreadingHTTPServer(("127.0.0.1", 0), Seed) as seed:
        threading.Thread(target=seed.serve_forever, daemon=True).start()
        app = subprocess.Popen([str(APP / "MacOS/swiftTorrent"), "--isolated"],
                               env=dict(os.environ, TMPDIR=folder, PATH="/usr/bin:/bin"))
        try:
            profile(app, Path(folder) / f"swiftTorrent-{app.pid}", seed)
        finally:
            seed.shutdown()
            if app.poll() is None:
                subprocess.run(["swift", "-e", f"import AppKit; _ = NSRunningApplication(processIdentifier: {app.pid})?.terminate()"])
                app.wait(timeout=15)
