#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate a realistic multi-format, tagged audio fixture library for Lumen Music.

Uses ctypes directly against Debian trixie's libsndfile.so.1 and libtag_c.so.2
so no extra CLI encoders are required. Produces real playable FLAC, Ogg Vorbis,
and WAV tracks with musical chord progressions and valid tags, plus M3U and PLS
playlists.
"""

import ctypes
import math
import os
import sys
from pathlib import Path

# libsndfile format constants
SF_FORMAT_WAV = 0x010000
SF_FORMAT_FLAC = 0x170000
SF_FORMAT_OGG = 0x200000
SF_FORMAT_PCM_16 = 0x0002
SF_FORMAT_VORBIS = 0x0060
SFM_WRITE = 0x20

SF_STR_TITLE = 0x01
SF_STR_ARTIST = 0x04
SF_STR_COMMENT = 0x05
SF_STR_DATE = 0x06
SF_STR_ALBUM = 0x07
SF_STR_TRACKNUMBER = 0x09
SF_STR_GENRE = 0x10


class SF_INFO(ctypes.Structure):
    _fields_ = [
        ("frames", ctypes.c_int64),
        ("samplerate", ctypes.c_int),
        ("channels", ctypes.c_int),
        ("format", ctypes.c_int),
        ("sections", ctypes.c_int),
        ("seekable", ctypes.c_int),
    ]


def load_libs():
    sf = ctypes.CDLL("libsndfile.so.1")
    sf.sf_open.argtypes = [ctypes.c_char_p, ctypes.c_int, ctypes.POINTER(SF_INFO)]
    sf.sf_open.restype = ctypes.c_void_p
    sf.sf_writef_float.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_float), ctypes.c_int64]
    sf.sf_writef_float.restype = ctypes.c_int64
    sf.sf_set_string.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p]
    sf.sf_set_string.restype = ctypes.c_int
    sf.sf_close.argtypes = [ctypes.c_void_p]
    sf.sf_close.restype = ctypes.c_int

    taglib = ctypes.CDLL("libtag_c.so.2")
    taglib.taglib_file_new.argtypes = [ctypes.c_char_p]
    taglib.taglib_file_new.restype = ctypes.c_void_p
    taglib.taglib_file_is_valid.argtypes = [ctypes.c_void_p]
    taglib.taglib_file_is_valid.restype = ctypes.c_int
    taglib.taglib_file_tag.argtypes = [ctypes.c_void_p]
    taglib.taglib_file_tag.restype = ctypes.c_void_p
    taglib.taglib_tag_set_title.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    taglib.taglib_tag_set_artist.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    taglib.taglib_tag_set_album.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    taglib.taglib_tag_set_genre.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    taglib.taglib_tag_set_year.argtypes = [ctypes.c_void_p, ctypes.c_uint]
    taglib.taglib_tag_set_track.argtypes = [ctypes.c_void_p, ctypes.c_uint]
    taglib.taglib_file_save.argtypes = [ctypes.c_void_p]
    taglib.taglib_file_save.restype = ctypes.c_int
    taglib.taglib_file_free.argtypes = [ctypes.c_void_p]
    return sf, taglib


TRACKS = [
    {
        "rel": "Northern Lights/01 - Harbor Dawn.flac",
        "fmt": SF_FORMAT_FLAC | SF_FORMAT_PCM_16,
        "title": "Harbor Dawn",
        "artist": "Clara Lindqvist",
        "album": "Northern Lights",
        "genre": "Ambient",
        "year": 2024,
        "track": 1,
        "duration": 18.0,
        "chords": [(261.63, 329.63, 392.00), (220.00, 261.63, 329.63), (174.61, 220.00, 261.63), (196.00, 246.94, 293.66)],
    },
    {
        "rel": "Northern Lights/02 - Ice and Glass.flac",
        "fmt": SF_FORMAT_FLAC | SF_FORMAT_PCM_16,
        "title": "Ice and Glass",
        "artist": "Clara Lindqvist",
        "album": "Northern Lights",
        "genre": "Ambient",
        "year": 2024,
        "track": 2,
        "duration": 16.0,
        "chords": [(293.66, 369.99, 440.00), (246.94, 293.66, 369.99), (196.00, 246.94, 293.66), (220.00, 277.18, 329.63)],
    },
    {
        "rel": "Northern Lights/03 - Cedar Ferry.ogg",
        "fmt": SF_FORMAT_OGG | SF_FORMAT_VORBIS,
        "title": "Cedar Ferry",
        "artist": "Clara Lindqvist",
        "album": "Northern Lights",
        "genre": "Ambient",
        "year": 2024,
        "track": 3,
        "duration": 20.0,
        "chords": [(246.94, 311.13, 369.99), (220.00, 277.18, 329.63), (196.00, 246.94, 293.66), (164.81, 207.65, 246.94)],
    },
    {
        "rel": "Analog Transit/01 - Night Express.ogg",
        "fmt": SF_FORMAT_OGG | SF_FORMAT_VORBIS,
        "title": "Night Express",
        "artist": "Kaito Sato",
        "album": "Analog Transit",
        "genre": "Electronic",
        "year": 2025,
        "track": 1,
        "duration": 22.0,
        "chords": [(220.00, 261.63, 329.63), (174.61, 220.00, 261.63), (261.63, 329.63, 392.00), (196.00, 246.94, 293.66)],
    },
    {
        "rel": "Analog Transit/02 - Platform Nine.flac",
        "fmt": SF_FORMAT_FLAC | SF_FORMAT_PCM_16,
        "title": "Platform Nine",
        "artist": "Kaito Sato",
        "album": "Analog Transit",
        "genre": "Electronic",
        "year": 2025,
        "track": 2,
        "duration": 15.0,
        "chords": [(196.00, 233.08, 293.66), (220.00, 261.63, 329.63), (261.63, 311.13, 392.00), (293.66, 349.23, 440.00)],
    },
    {
        "rel": "Analog Transit/03 - Neon Rain.ogg",
        "fmt": SF_FORMAT_OGG | SF_FORMAT_VORBIS,
        "title": "Neon Rain",
        "artist": "Kaito Sato",
        "album": "Analog Transit",
        "genre": "Electronic",
        "year": 2025,
        "track": 3,
        "duration": 19.0,
        "chords": [(261.63, 311.13, 392.00), (233.08, 293.66, 349.23), (207.65, 261.63, 311.13), (196.00, 246.94, 293.66)],
    },
    {
        "rel": "Field Recordings/01 - Solitude Etude.wav",
        "fmt": SF_FORMAT_WAV | SF_FORMAT_PCM_16,
        "title": "Solitude Etude",
        "artist": "Maren Solberg",
        "album": "Field Recordings",
        "genre": "Classical",
        "year": 2023,
        "track": 1,
        "duration": 14.0,
        "chords": [(261.63, 329.63, 392.00), (293.66, 349.23, 440.00), (329.63, 392.00, 493.88), (261.63, 329.63, 523.25)],
    },
    {
        "rel": "Field Recordings/02 - Blue Ridge Morning.flac",
        "fmt": SF_FORMAT_FLAC | SF_FORMAT_PCM_16,
        "title": "Blue Ridge Morning",
        "artist": "Maren Solberg",
        "album": "Field Recordings",
        "genre": "Acoustic",
        "year": 2023,
        "track": 2,
        "duration": 17.0,
        "chords": [(196.00, 246.94, 293.66), (261.63, 329.63, 392.00), (220.00, 261.63, 329.63), (293.66, 369.99, 440.00)],
    },
    {
        "rel": "Field Recordings/03 - Evening Postlude.wav",
        "fmt": SF_FORMAT_WAV | SF_FORMAT_PCM_16,
        "title": "Evening Postlude",
        "artist": "Maren Solberg",
        "album": "Field Recordings",
        "genre": "Classical",
        "year": 2023,
        "track": 3,
        "duration": 12.0,
        "chords": [(220.00, 277.18, 329.63), (196.00, 246.94, 293.66), (174.61, 220.00, 261.63), (220.00, 261.63, 329.63)],
    },
]


def synthesize_stereo(duration_s, sr, chords):
    nframes = int(duration_s * sr)
    buf = (ctypes.c_float * (nframes * 2))()
    chord_len = max(1, nframes // len(chords))
    twopi = 2.0 * math.pi
    for i in range(nframes):
        t = i / sr
        cidx = min(len(chords) - 1, i // chord_len)
        local = (i % chord_len) / chord_len
        # Smooth envelope per chord + overall fade-in/out
        env = math.sin(math.pi * min(1.0, local / 0.08)) if local < 0.08 else 1.0
        if local > 0.88:
            env *= math.sin(math.pi * max(0.0, (1.0 - local) / 0.12))
        if i < sr * 0.25:
            env *= i / (sr * 0.25)
        elif i > nframes - sr * 0.35:
            env *= max(0.0, (nframes - i) / (sr * 0.35))
        f0, f1, f2 = chords[cidx]
        # Subtle warm stereo detuning and harmonic shimmer
        left = (
            0.26 * math.sin(twopi * f0 * t)
            + 0.20 * math.sin(twopi * f1 * t)
            + 0.16 * math.sin(twopi * f2 * t)
            + 0.06 * math.sin(twopi * (f0 * 2.0) * t)
        )
        right = (
            0.25 * math.sin(twopi * (f0 * 1.0015) * t + 0.2)
            + 0.21 * math.sin(twopi * (f1 * 0.9988) * t + 0.4)
            + 0.16 * math.sin(twopi * (f2 * 1.001) * t + 0.1)
            + 0.06 * math.sin(twopi * (f1 * 2.0) * t)
        )
        buf[2 * i] = left * env * 0.65
        buf[2 * i + 1] = right * env * 0.65
    return nframes, buf


def write_track(sf, taglib, root: Path, spec: dict):
    out_path = root / spec["rel"]
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if out_path.exists() and out_path.stat().st_size > 1024:
        return out_path

    sr = 22050  # Compact, fast generation, real stereo PCM
    nframes, buf = synthesize_stereo(spec["duration"], sr, spec["chords"])

    info = SF_INFO()
    info.samplerate = sr
    info.channels = 2
    info.format = spec["fmt"]
    handle = sf.sf_open(str(out_path).encode("utf-8"), SFM_WRITE, ctypes.byref(info))
    if not handle:
        raise RuntimeError(f"sf_open failed for {out_path}")
    sf.sf_set_string(handle, SF_STR_TITLE, spec["title"].encode("utf-8"))
    sf.sf_set_string(handle, SF_STR_ARTIST, spec["artist"].encode("utf-8"))
    sf.sf_set_string(handle, SF_STR_ALBUM, spec["album"].encode("utf-8"))
    sf.sf_set_string(handle, SF_STR_GENRE, spec["genre"].encode("utf-8"))
    sf.sf_set_string(handle, SF_STR_DATE, str(spec["year"]).encode("utf-8"))
    sf.sf_set_string(handle, SF_STR_TRACKNUMBER, str(spec["track"]).encode("utf-8"))
    written = sf.sf_writef_float(handle, buf, nframes)
    sf.sf_close(handle)
    if written <= 0:
        raise RuntimeError(f"sf_writef_float wrote {written} frames for {out_path}")

    # Write standard TagLib tags (Vorbis comments / FLAC blocks / RIFF ID3)
    tfile = taglib.taglib_file_new(str(out_path).encode("utf-8"))
    if tfile and taglib.taglib_file_is_valid(tfile):
        tag = taglib.taglib_file_tag(tfile)
        if tag:
            taglib.taglib_tag_set_title(tag, spec["title"].encode("utf-8"))
            taglib.taglib_tag_set_artist(tag, spec["artist"].encode("utf-8"))
            taglib.taglib_tag_set_album(tag, spec["album"].encode("utf-8"))
            taglib.taglib_tag_set_genre(tag, spec["genre"].encode("utf-8"))
            taglib.taglib_tag_set_year(tag, int(spec["year"]))
            taglib.taglib_tag_set_track(tag, int(spec["track"]))
            taglib.taglib_file_save(tfile)
        taglib.taglib_file_free(tfile)
    return out_path


def write_playlists(root: Path):
    pl_dir = root / "Playlists"
    pl_dir.mkdir(parents=True, exist_ok=True)

    m3u_path = pl_dir / "Focus & Dusk.m3u"
    m3u_lines = [
        "#EXTM3U",
        "#EXTINF:18,Clara Lindqvist - Harbor Dawn",
        "../Northern Lights/01 - Harbor Dawn.flac",
        "#EXTINF:22,Kaito Sato - Night Express",
        "../Analog Transit/01 - Night Express.ogg",
        "#EXTINF:17,Maren Solberg - Blue Ridge Morning",
        "../Field Recordings/02 - Blue Ridge Morning.flac",
        "#EXTINF:19,Kaito Sato - Neon Rain",
        "../Analog Transit/03 - Neon Rain.ogg",
    ]
    m3u_path.write_text("\n".join(m3u_lines) + "\n", encoding="utf-8")

    pls_path = pl_dir / "Morning Acoustic.pls"
    pls_lines = [
        "[playlist]",
        "File1=../Field Recordings/01 - Solitude Etude.wav",
        "Title1=Maren Solberg - Solitude Etude",
        "Length1=14",
        "File2=../Northern Lights/02 - Ice and Glass.flac",
        "Title2=Clara Lindqvist - Ice and Glass",
        "Length2=16",
        "File3=../Field Recordings/03 - Evening Postlude.wav",
        "Title3=Maren Solberg - Evening Postlude",
        "Length3=12",
        "NumberOfEntries=3",
        "Version=2",
    ]
    pls_path.write_text("\n".join(pls_lines) + "\n", encoding="utf-8")


def main():
    if len(sys.argv) < 2:
        print("Usage: seed_fixtures.py <output-directory>", file=sys.stderr)
        sys.exit(2)
    root = Path(sys.argv[1])
    root.mkdir(parents=True, exist_ok=True)
    sf, taglib = load_libs()
    for spec in TRACKS:
        write_track(sf, taglib, root, spec)
    write_playlists(root)
    print(f"Seeded {len(TRACKS)} multi-format audio tracks and 2 playlists in {root}")


if __name__ == "__main__":
    main()
