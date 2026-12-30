#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Makes an encrypted channel in two qualities with its sound apart, and serves
it on the loopback address, its pictures now fast and now slow."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os
import subprocess
import sys
import time

PORT = 18924
SECONDS = 150


def make(root: Path) -> None:
    key = root / "key"
    key.write_bytes(os.urandom(16))
    (root / "key.info").write_text(f"http://127.0.0.1:{PORT}/key\n{key}\n")

    def encode(name: str, source: str, *codec: str) -> subprocess.Popen:
        return subprocess.Popen([
            "ffmpeg", "-v", "error", "-f", "lavfi", "-i", source, "-t", str(SECONDS), *codec,
            "-f", "hls", "-hls_time", "1", "-hls_list_size", "0",
            "-hls_key_info_file", str(root / "key.info"),
            "-hls_segment_filename", str(root / f"{name}-%d.ts"), str(root / f"{name}.m3u8")])

    jobs = [encode("sound", "sine", "-c:a", "aac", "-b:a", "96k")]
    for name, rate in (("low", "150k"), ("high", "900k")):
        jobs.append(encode(name, "testsrc2=s=320x180:r=15", "-c:v", "libx264", "-preset", "ultrafast",
                           "-b:v", rate, "-minrate", rate, "-maxrate", rate, "-bufsize", rate, "-g", "15"))
    if any(job.wait() for job in jobs):
        raise SystemExit("Could not make the channel")
    lines = ["#EXTM3U", '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="a",DEFAULT=YES,AUTOSELECT=YES,URI="sound.m3u8"']
    for name, rate in (("low", 260000), ("high", 1100000)):
        lines += [f'#EXT-X-STREAM-INF:BANDWIDTH={rate},RESOLUTION=320x180,'
                  'CODECS="avc1.42c01e,mp4a.40.2",AUDIO="a"', f"{name}.m3u8"]
    (root / "master.m3u8").write_text("\n".join(lines) + "\n")


class Channel(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    root: Path

    def log_message(self, *_args) -> None:
        pass

    def do_GET(self) -> None:
        path = self.root / Path(self.path).name
        if not path.is_file():
            self.send_error(404)
            return
        data = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        slow = path.suffix == ".ts" and not path.name.startswith("sound") and int(time.time() / 5) % 2
        for start in range(0, len(data), 16384):
            part = data[start:start + 16384]
            try:
                self.wfile.write(part)
            except OSError:
                return
            time.sleep(min(len(part) / (60e3 if slow else 20e6), 0.5))


if __name__ == "__main__":
    Channel.root = Path(sys.argv[1])
    make(Channel.root)
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Channel)
    (Channel.root / "ready").touch()
    server.serve_forever()
