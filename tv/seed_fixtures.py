#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline fixture generator for Lumen Watch (IPTV).

Generates 6 distinct playable streams (HLS, MPEG-TS, MKV with multi-audio & SRT
subtitles), PNG channel logos, channels.m3u, guide.xml, and guide.xml.gz.
Idempotent: when <target_dir>/.ready exists, media streams and logos are reused
while XMLTV guide timestamps are refreshed around the current local time.
"""

from __future__ import annotations

import gzip
import json
import os
import struct
import subprocess
import sys
import zlib
from datetime import datetime, timedelta
from pathlib import Path
from xml.sax.saxutils import escape


FFMPEG = "/usr/bin/ffmpeg"

CHANNELS = [
    {
        "id": "ch1",
        "language": "English",
        "name": "Lumen Public HD",
        "chno": "101",
        "group": "Public Media",
        "logo": "logos/ch1.png",
        "stream": "streams/public/index.m3u8",
        "color": (38, 102, 178),
        "accent": (122, 194, 255),
    },
    {
        "id": "ch2",
        "language": "eng;nor",
        "name": "North Shore News 24",
        "chno": "102",
        "group": "News",
        "logo": "logos/ch2.png",
        "stream": "streams/news.ts",
        "color": (176, 46, 52),
        "accent": (255, 198, 112),
    },
    {
        "id": "ch3",
        "language": "English",
        "name": "Aurora Science",
        "chno": "103",
        "group": "Science & Nature",
        "logo": "logos/ch3.png",
        "stream": "streams/science.mkv",
        "color": (28, 128, 104),
        "accent": (128, 244, 198),
    },
    {
        "id": "ch4",
        "language": "Norwegian",
        "name": "Fjord Cinema",
        "chno": "104",
        "group": "Cinema",
        "logo": "logos/ch4.png",
        "stream": "streams/cinema/index.m3u8",
        "color": (92, 56, 146),
        "accent": (222, 178, 255),
    },
    {
        "id": "ch5",
        "tvg": "HarborWeather.no", # the public list of feeds knows it, the channel list says nothing
        "name": "Maritime Weather",
        "chno": "105",
        "group": "Weather",
        "logo": "logos/ch5.png",
        "stream": "streams/weather.ts",
        "color": (32, 126, 152),
        "accent": (172, 236, 250),
    },
    {
        "id": "ch6",
        "language": "fra",
        "name": "Studio Classics",
        "chno": "106",
        "group": "Arts & Music",
        "logo": "logos/ch6.png",
        "stream": "streams/classics.ts",
        "color": (148, 96, 36),
        "accent": (252, 218, 140),
    },
]

PROGRAM_TEMPLATES = {
    "ch1": [
        ("Morning Almanac", "Regional Dispatch", "News & Culture", "Daily civic reporting, regional interviews, and transit briefings across the northern coast.", "S04E12", 60),
        ("Civic Forum Live", "Port & Ferry Modernization", "Public Affairs", "Town-hall debate examining electric ferry terminals and regional rail links.", "S02E08", 60),
        ("Nordic Architecture", "Timber & Daylight", "Documentary", "How coastal studios combine cross-laminated timber with winter daylight geometry.", "S01E03", 45),
        ("Harborline Stories", "Night Shift Pilots", "Documentary", "Aboard the harbor pilot boats guiding winter cargo traffic through narrow channels.", "S03E05", 45),
        ("Evening NewsHour", "National & World Edition", "News", "In-depth analysis of economic policy, science, and municipal governance.", "S11E44", 60),
        ("Soundstage Sessions", "Acoustic Quartet", "Music", "Live studio performance recorded in four-channel spatial audio.", "S05E02", 30),
    ],
    "ch2": [
        ("Headline Briefing", "Top Stories on the Hour", "News", "Continuous breaking coverage, market opens, and regional correspondents.", "", 30),
        ("Capital & Policy Desk", "Budget Committee Live", "News", "Live reporters break down infrastructure allocations and energy pricing.", "", 30),
        ("Tech & Grid Watch", "Subsea Fiber Routes", "Technology", "Inspecting arctic subsea cable resilience and local data center heat recovery.", "S02E19", 30),
        ("Global Markets Wrap", "European & Atlantic Close", "Finance", "Currency moves, maritime freight indices, and industrial output figures.", "", 30),
        ("Nightly Desk", "Late Edition", "News", "Summary of the day's top regional, national, and international developments.", "", 60),
    ],
    "ch3": [
        ("Aurora Borealis Live", "Tromso Observatory Feed", "Science", "Real-time 557.7 nm oxygen emission imaging with geomagnetic telemetry overlays.", "S01E10", 60),
        ("Deep Fjord Telemetry", "Benthic ROV Survey", "Nature", "Mapping cold-water coral reefs and salinity currents at 400 meters depth.", "S02E04", 45),
        ("Cryosphere Report", "Glacier Mass Balance", "Science", "Field glaciologists calibrate radar altimetry across seasonal ice shelves.", "S01E07", 45),
        ("Quantum Optics Lab", "Atomic Clock Synchronization", "Science", "Inside optical lattice clocks achieving femtosecond stability over fiber links.", "S03E01", 60),
        ("Night Sky Atlas", "Winter Constellations", "Astronomy", "Telescope tour of Orion, Taurus, and open star clusters visible at high latitudes.", "S02E11", 60),
    ],
    "ch4": [
        ("The Glass Lighthouse", "Restored 4K Print", "Drama", "A winter caretaker restores an abandoned coastal beacon as supply ships stop arriving.", "", 90),
        ("Midnight Train to Bergen", "Director's Cut", "Thriller", "Two archivists uncover an uncatalogued film reel aboard an overnight mountain express.", "", 90),
        ("Short Film Anthology", "Nordic New Wave", "Cinema", "Three award-winning short narratives exploring memory, sea fog, and solitude.", "S01E06", 60),
        ("Silver Screen Craft", "Anamorphic Lenses", "Documentary", "Cinematographers demonstrate vintage widescreen optics and practical lighting rigs.", "S02E03", 60),
    ],
    "ch5": [
        ("Coastal Marine Forecast", "North Atlantic & Fjords", "Weather", "Surface pressure charts, gale warnings, wave height models, and tide tables.", "", 30),
        ("Radar & Satellite Loop", "Infrared Cloud Top View", "Weather", "High-resolution precipitation radar and jet stream wind shear analysis.", "", 30),
        ("Mountain Pass & Aviation", "Visibility & Icing Outlook", "Weather", "Ceiling forecasts, crosswind advisories, and road surface temperatures.", "", 30),
        ("Extended 7-Day Outlook", "Synoptic Pattern Review", "Weather", "Ensemble guidance comparing blocking highs and incoming Atlantic lows.", "", 30),
    ],
    "ch6": [
        ("Chamber Works in D Minor", "Conservatory Ensemble", "Classical", "Live concert hall recording featuring strings, clarinet, and fortepiano.", "S06E04", 60),
        ("Late Night Vinyl", "Modal Jazz Archive", "Jazz", "Curated archival quartet sessions from 1962–1974 with liner-note commentary.", "S04E18", 60),
        ("Choral Evensong", "Cathedral Acoustics", "Arts", "Polyphonic vocal works performed by candlelight in resonant stone acoustics.", "S02E09", 45),
        ("Synthesizer Pioneers", "Tape Loops & Buchla", "Music", "Exploring early electronic studio instruments and tape-splice composition.", "S01E05", 45),
    ],
}


def write_png_badge(path: Path, bg: tuple[int, int, int], accent: tuple[int, int, int], index: int) -> None:
    """Write a crisp 64x64 RGBA PNG channel badge using pure stdlib zlib/struct."""
    width = 64
    height = 64
    rows = bytearray()
    cx, cy = 31.5, 31.5

    for y in range(height):
        rows.append(0)  # PNG filter type 0 (None)
        for x in range(width):
            dx = abs(x - cx)
            dy = abs(y - cy)
            # Rounded square mask
            in_badge = True
            if dx > 20 and dy > 20:
                if (dx - 20) ** 2 + (dy - 20) ** 2 > 9.5 ** 2:
                    in_badge = False
            elif dx > 29.5 or dy > 29.5:
                in_badge = False

            if not in_badge:
                rows.extend((0, 0, 0, 0))
                continue

            # Subtle border and geometric emblem per channel index
            border = dx > 27.0 or dy > 27.0
            emblem = False
            if index % 3 == 0:
                emblem = ((x - cx) ** 2 + (y - cy) ** 2) <= 13.0 ** 2 and ((x - cx) ** 2 + (y - cy) ** 2) >= 7.0 ** 2
            elif index % 3 == 1:
                emblem = (abs(x - cx) + abs(y - cy)) <= 13.0
            else:
                emblem = abs(x - cx) <= 12.0 and abs(y - cy) <= 8.0

            if border:
                r, g, b = accent
            elif emblem:
                r, g, b = (248, 250, 252)
            else:
                # Slight vertical gradient
                t = y / float(height - 1)
                r = max(0, min(255, int(bg[0] * (1.10 - 0.25 * t))))
                g = max(0, min(255, int(bg[1] * (1.10 - 0.25 * t))))
                b = max(0, min(255, int(bg[2] * (1.10 - 0.25 * t))))
            rows.extend((r, g, b, 255))

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(rows), level=6)
    png_bytes = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", idat)
        + chunk(b"IEND", b"")
    )
    path.write_bytes(png_bytes)


def run_ffmpeg(args: list[str]) -> None:
    cmd = [FFMPEG, "-hide_banner", "-loglevel", "error", "-y"] + args
    subprocess.run(cmd, check=True)


def generate_media(target_dir: Path) -> None:
    logos_dir = target_dir / "logos"
    streams_dir = target_dir / "streams"
    public_hls_dir = streams_dir / "public"
    cinema_hls_dir = streams_dir / "cinema"

    for d in (logos_dir, streams_dir, public_hls_dir, cinema_hls_dir):
        d.mkdir(parents=True, exist_ok=True)

    for idx, ch in enumerate(CHANNELS):
        write_png_badge(logos_dir / f"{ch['id']}.png", ch["color"], ch["accent"], idx)

    # Channel 1: Lumen Public HD — 6s 640x360 HLS (3x2s .ts segments) with 2 audio tracks
    run_ffmpeg([
        "-threads", "2",
        "-f", "lavfi", "-i", "gradients=size=640x360:rate=15:duration=6:c0=#0b2545:c1=#1d4ed8:c2=#38bdf8:c3=#1e293b:speed=0.05",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=6",
        "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=44100:duration=6",
        "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
        "-g", "30", "-keyint_min", "30", "-sc_threshold", "0",
        "-c:a", "aac", "-b:a", "48k", "-ac", "2",
        "-metadata:s:a:0", "language=eng", "-metadata:s:a:0", "title=English Stereo",
        "-metadata:s:a:1", "language=und", "-metadata:s:a:1", "title=Ambient Feed",
        "-f", "hls",
        "-hls_time", "2",
        "-hls_list_size", "0",
        "-hls_playlist_type", "vod",
        "-hls_segment_filename", str(public_hls_dir / "seg_%03d.ts"),
        str(public_hls_dir / "index.m3u8"),
    ])

    # Channel 2: North Shore News 24 — 6s 640x360 MPEG-TS
    run_ffmpeg([
        "-threads", "2",
        "-f", "lavfi", "-i", "gradients=size=640x360:rate=15:duration=6:c0=#1e1b4b:c1=#991b1b:c2=#dc2626:c3=#0f172a:speed=0.06",
        "-f", "lavfi", "-i", "sine=frequency=523:sample_rate=44100:duration=6",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
        "-g", "30",
        "-c:a", "aac", "-b:a", "48k", "-ac", "2",
        "-f", "mpegts",
        str(streams_dir / "news.ts"),
    ])

    # Channel 3: Aurora Science — 8s 640x360 MKV with 2 audio tracks + 1 embedded SRT subtitle track
    srt_path = streams_dir / "_aurora.srt"
    srt_path.write_text(
        "1\n"
        "00:00:00,000 --> 00:00:08,000\n"
        "Aurora Borealis live observatory feed — 557.7 nm oxygen emission\n",
        encoding="utf-8",
    )
    try:
        run_ffmpeg([
            "-threads", "2",
            "-f", "lavfi", "-i", "gradients=size=640x360:rate=15:duration=8:c0=#041326:c1=#0d9488:c2=#10b981:c3=#4c1d95:speed=0.05",
            "-f", "lavfi", "-i", "sine=frequency=392:sample_rate=44100:duration=8",
            "-f", "lavfi", "-i", "sine=frequency=587:sample_rate=44100:duration=8",
            "-i", str(srt_path),
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0", "-map", "3:s:0",
            "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
            "-g", "30",
            "-c:a", "aac", "-b:a", "48k", "-ac", "2",
            "-c:s", "srt",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:0", "title=Narration",
            "-metadata:s:a:1", "language=nor", "-metadata:s:a:1", "title=Observatory Telemetry",
            "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "title=English Captions",
            str(streams_dir / "science.mkv"),
        ])
    finally:
        if srt_path.exists():
            srt_path.unlink()

    # Channel 4: Fjord Cinema — 6s widescreen 640x270 HLS
    run_ffmpeg([
        "-threads", "2",
        "-f", "lavfi", "-i", "gradients=size=640x270:rate=15:duration=6:c0=#18102b:c1=#5b21b6:c2=#c084fc:c3=#0f172a:speed=0.04",
        "-f", "lavfi", "-i", "sine=frequency=330:sample_rate=44100:duration=6",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
        "-g", "30", "-keyint_min", "30", "-sc_threshold", "0",
        "-c:a", "aac", "-b:a", "48k", "-ac", "2",
        "-f", "hls",
        "-hls_time", "2",
        "-hls_list_size", "0",
        "-hls_playlist_type", "vod",
        "-hls_segment_filename", str(cinema_hls_dir / "seg_%03d.ts"),
        str(cinema_hls_dir / "index.m3u8"),
    ])

    # Channel 5: Maritime Weather — 6s 640x360 MPEG-TS
    run_ffmpeg([
        "-threads", "2",
        "-f", "lavfi", "-i", "gradients=size=640x360:rate=15:duration=6:c0=#082f49:c1=#0284c7:c2=#38bdf8:c3=#0f766e:speed=0.05",
        "-f", "lavfi", "-i", "sine=frequency=494:sample_rate=44100:duration=6",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
        "-g", "30",
        "-c:a", "aac", "-b:a", "48k", "-ac", "2",
        "-f", "mpegts",
        str(streams_dir / "weather.ts"),
    ])

    # Channel 6: Studio Classics — 6s 640x360 MPEG-TS
    run_ffmpeg([
        "-threads", "2",
        "-f", "lavfi", "-i", "gradients=size=640x360:rate=15:duration=6:c0=#271609:c1=#92400e:c2=#f59e0b:c3=#1c1917:speed=0.04",
        "-f", "lavfi", "-i", "sine=frequency=294:sample_rate=44100:duration=6",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
        "-g", "30",
        "-c:a", "aac", "-b:a", "48k", "-ac", "2",
        "-f", "mpegts",
        str(streams_dir / "classics.ts"),
    ])


def write_m3u(target_dir: Path) -> None:
    lines = ['#EXTM3U url-tvg="guide.xml"']
    for ch in CHANNELS:
        lines.append(
            f'#EXTINF:-1 tvg-id="{ch.get("tvg", ch["id"])}" tvg-name="{ch["name"]}" '
            f'tvg-chno="{ch["chno"]}" tvg-logo="{ch["logo"]}" '
            + (f'tvg-language="{ch["language"]}" ' if "language" in ch else "")
            + f'group-title="{ch["group"]}",{ch["name"]}'
        )
        lines.append(ch["stream"])
    (target_dir / "channels.m3u").write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_feeds(target_dir: Path) -> None:
    """The public list of feeds, as iptv-org publishes it, for the channels of the tests."""
    def feed(channel, name, main, *languages):
        return {"channel": channel, "id": name, "name": name, "alt_names": ["a \"} name"], "is_main": main,
                "broadcast_area": ["c/NO"], "timezones": ["Europe/Oslo"], "languages": list(languages), "format": "576i"}

    feeds = [
        feed("HarborWeather.no", "SD", True, "nor"),
        feed("ch1", "SD", True, "deu"),  # the list itself says English
        feed("ERT1.gr", "SD", True, "ell"),
        feed("Euronews.fr", "French", True, "fra"),
        feed("Euronews.fr", "English", False, "eng"),
        feed("Nobody.xx", "SD", True),
    ]
    (target_dir / "feeds.json").write_text(json.dumps(feeds, separators=(",", ":")), encoding="utf-8")


def format_xmltv_dt(dt: datetime) -> str:
    offset = dt.utcoffset() or timedelta(0)
    total_mins = int(offset.total_seconds() // 60)
    sign = "+" if total_mins >= 0 else "-"
    total_mins = abs(total_mins)
    oh, om = divmod(total_mins, 60)
    return f"{dt.strftime('%Y%m%d%H%M%S')} {sign}{oh:02d}{om:02d}"


def write_xmltv(target_dir: Path) -> None:
    now = datetime.now().astimezone()
    # Align window start to 30-minute boundary ~3 hours before now, spanning +12 hours
    aligned_minute = 30 if now.minute >= 30 else 0
    anchor = now.replace(minute=aligned_minute, second=0, microsecond=0)
    window_start = anchor - timedelta(hours=3)
    window_end = anchor + timedelta(hours=12)

    parts = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<tv generator-info-name="LumenWatchSeedFixtures">',
    ]

    for ch in CHANNELS:
        parts.append(f'  <channel id="{escape(ch.get("tvg", ch["id"]))}">')
        parts.append(f'    <display-name lang="en">{escape(ch["name"])}</display-name>')
        parts.append(f'    <icon src="{escape(ch["logo"])}" />')
        parts.append("  </channel>")

    for ch in CHANNELS:
        templates = PROGRAM_TEMPLATES[ch["id"]]
        cursor = window_start
        idx = 0
        while cursor < window_end:
            title, subtitle, category, desc, episode, mins = templates[idx % len(templates)]
            end_dt = cursor + timedelta(minutes=mins)
            parts.append(
                f'  <programme start="{format_xmltv_dt(cursor)}" '
                f'stop="{format_xmltv_dt(end_dt)}" channel="{escape(ch.get("tvg", ch["id"]))}">'
            )
            parts.append(f'    <title lang="en">{escape(title)}</title>')
            if subtitle:
                parts.append(f'    <sub-title lang="en">{escape(subtitle)}</sub-title>')
            parts.append(f'    <desc lang="en">{escape(desc)}</desc>')
            parts.append(f'    <category lang="en">{escape(category)}</category>')
            if episode:
                parts.append(f'    <episode-num system="onscreen">{escape(episode)}</episode-num>')
            parts.append("  </programme>")
            cursor = end_dt
            idx += 1

    parts.append("</tv>")
    xml_bytes = ("\n".join(parts) + "\n").encode("utf-8")

    (target_dir / "guide.xml").write_bytes(xml_bytes)
    with gzip.open(target_dir / "guide.xml.gz", "wb", compresslevel=6) as gz:
        gz.write(xml_bytes)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        sys.stderr.write("Usage: seed_fixtures.py <target_dir>\n")
        return 2

    target_dir = Path(argv[1]).resolve()
    target_dir.mkdir(parents=True, exist_ok=True)
    ready_marker = target_dir / ".ready"

    if not ready_marker.exists():
        generate_media(target_dir)
        ready_marker.write_text("ok\n", encoding="utf-8")

    write_m3u(target_dir)
    write_feeds(target_dir)
    write_xmltv(target_dir)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
