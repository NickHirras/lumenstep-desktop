#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Measure what a screen recording holds against what was on the screen.

`run` records desktop/capture-bench, a client that numbers its frames, through
a recording pipeline inside a running session. `analyze` reads the numbers back
out of the file and reports lost and repeated frames, how far the file's
timeline strays from when frames were shown, how evenly the pointer moves and
how far the sound is from the picture. `run` fails when the file breaks what a
recording holds to on any computer, however busy: see `faults`. How many of the
screen's frames it caught depends on the computer and is only reported. See
desktop/capture-bench-test.

Only the standard library is used, so that the same bench runs against the
installed binaries of a real computer.
"""
from __future__ import annotations

import argparse
from array import array
import bisect
from collections import Counter
import csv
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import signal
import socket
import statistics
import struct
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
STRIP_BLOCKS = 35
# Seconds between flashes and beeps. Not a whole number of frames at 24, 30 or
# 60 fps: at exactly 2 s every one-frame flash would meet the recorder's clock at
# the same point, and all of them would be caught or all lost together.
FLASH_PERIOD = 2.009
AUDIO_RATE = 48000
ONSET_LEVEL = 32768 // 10
ONSET_QUIET = AUDIO_RATE // 2
# What a recording holds to. Sound may be this far ahead of the picture and this
# far behind it, in milliseconds (EBU R37), and a process may hold this much
# more memory at the end than ten seconds in. ffmpeg may add the file's index,
# which it keeps to write at the end: a third of a kilobyte for each frame.
SOUND_EARLY_MS = 40
SOUND_LATE_MS = 60
MEMORY_GROWTH_MB = 64
INDEX_MB_A_MINUTE = 2
# Gray levels by which the pointer differs from the flat background around it.
POINTER_CONTRAST = 30
POINTER_BAND = 64
POINTER_Y = 0.7


# Pipelines. Each is one function from (session, output file, frames a second
# or 0 for its own choice, PulseAudio sources or None) to the helper's and
# FFmpeg's command lines and the frames a second of the file.

def record_pipeline(session, out, fps, monitor, mic):
    """lumen-screencast's recording copied by FFmpeg, as desktop/capture.py runs them."""
    capture = session.capture
    helper = session.helper_dir / 'lumen-screencast'
    extra = os.environ.get('CAPTURE_BENCH_HELPER_ARGS', '').split()
    probe = capture.build_recorder_command(helper, pointer=True, fps=fps or 60, probe=True)
    encoder = subprocess.check_output(probe[:-1] + extra + probe[-1:], text=True, timeout=10).split()[2]
    fps = fps or capture.recording_frame_rate(encoder)
    helper_argv = capture.build_recorder_command(helper, pointer=True, fps=fps, encoder=encoder) + extra
    ffmpeg_argv = capture.build_mux_command(
        out, device_audio=monitor, mic_audio=mic,
        hybrid_flags=capture.ffmpeg_hybrid_movflags(session.ffmpeg), ffmpeg_bin=session.ffmpeg)
    return helper_argv, ffmpeg_argv, fps


PIPELINES = {'record': record_pipeline}


# Recording

def load_capture(path: Path, name='capture'):
    if str(HERE) not in sys.path:
        sys.path.insert(0, str(HERE))
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def _stat(pid):
    """(parent, own CPU ticks, ticks of the children it has waited for)."""
    fields = Path(f'/proc/{pid}/stat').read_bytes().rsplit(b')', 1)[1].split()
    return int(fields[1]), int(fields[11]) + int(fields[12]), int(fields[13]) + int(fields[14])


def cpu_seconds(pid, tree=True):
    """CPU time a process has used, with its children unless tree is False."""
    stats = {}
    for entry in os.listdir('/proc'):
        if entry.isdigit():
            try:
                stats[int(entry)] = _stat(entry)
            except (OSError, IndexError, ValueError):
                pass
    if pid not in stats:
        return None
    total, pending = 0, [pid]
    while pending:
        current = pending.pop()
        _parent, own, waited = stats[current]
        total += own + (waited if tree else 0)
        if tree:
            pending.extend(child for child, stat in stats.items() if stat[0] == current)
    return total / os.sysconf('SC_CLK_TCK')


def resident_mb(pid):
    """Memory a process holds, in megabytes."""
    try:
        status = Path(f'/proc/{pid}/status').read_text()
    except OSError:
        return None
    found = re.search(r'^VmRSS:\s+(\d+) kB', status, re.M)
    return round(int(found[1]) / 1024, 1) if found else None


def gpu_seconds(pid):
    """Time a process has had on each engine of the graphics card, as its driver counts it."""
    clients = {}
    try:
        entries = os.listdir(f'/proc/{pid}/fdinfo')
    except OSError:
        return {}
    for entry in entries:
        try:
            text = Path(f'/proc/{pid}/fdinfo/{entry}').read_text()
        except OSError:
            continue
        fields = dict(line.split(':', 1) for line in text.splitlines() if ':' in line)
        if 'drm-client-id' in fields:    # one client can be open on several descriptors
            clients[fields['drm-client-id'].strip()] = {
                key[len('drm-engine-'):]: int(value.split()[0]) / 1e9
                for key, value in fields.items()
                if key.startswith('drm-engine-') and value.split()[-1:] == ['ns']}
    total = Counter()
    for engines in clients.values():
        total.update(engines)
    return dict(total)


def compositor_pid():
    """The process at the other end of the Wayland socket."""
    name = os.environ.get('WAYLAND_DISPLAY', 'wayland-0')
    path = name if os.path.isabs(name) else os.path.join(os.environ.get('XDG_RUNTIME_DIR', ''), name)
    try:
        with socket.socket(socket.AF_UNIX) as sock:
            sock.connect(path)
            credentials = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
        return struct.unpack('3i', credentials)[0]
    except OSError:
        return None


def stop(process, sig=signal.SIGTERM, timeout=5):
    if process is None:
        return None
    if process.poll() is None:
        process.send_signal(sig)
        try:
            process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    return process.returncode


class Session:
    def __init__(self, args):
        self.helper_dir = Path(args.helper_dir)
        self.ffmpeg = args.ffmpeg
        self.capture = load_capture(Path(args.capture_py))


def record(args):
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    video, client_log, beep_log = out / 'recording.mp4', out / 'client.csv', out / 'beep.csv'
    for name in ('recording.mp4', 'client.csv', 'beep.csv', 'report.json', 'report.txt', 'pipeline.log'):
        (out / name).unlink(missing_ok=True)
    session = Session(args)
    bench = Path(args.bench_bin)
    monitor = session.capture.DEFAULT_AUDIO_MONITOR if args.audio else None

    client_argv = [str(bench / 'capture-bench'), '--log', str(client_log), '--every', str(args.every)]
    if args.still:
        client_argv += ['--still', args.still]
    if args.audio:
        client_argv += ['--flash-period', str(FLASH_PERIOD)]
    if args.pointer:
        client_argv.append('--pointer')

    client = beeper = helper = ffmpeg = None
    load = []
    info = {'pipeline': args.pipeline, 'fps': args.fps, 'seconds': args.seconds, 'audio': args.audio,
            'every': args.every, 'still': args.still, 'pointer': args.pointer, 'load': args.load,
            'stall': args.stall,
            'cpus': os.cpu_count(), 'loadavg_before': os.getloadavg()}
    log = (out / 'pipeline.log').open('w')
    try:
        client = subprocess.Popen(client_argv, stderr=log)
        if args.audio:
            beeper = subprocess.Popen(
                [str(bench / 'capture-bench-beep'), '--period', str(FLASH_PERIOD), '--log', str(beep_log)],
                stderr=log)
        time.sleep(1)
        for name, process in (('capture-bench', client), ('capture-bench-beep', beeper)):
            if process is not None and process.poll() is not None:
                raise RuntimeError(f'{name} exited with status {process.returncode}; see pipeline.log')
        helper_argv, ffmpeg_argv, fps = PIPELINES[args.pipeline](session, video, args.fps, monitor, args.mic)
        info['helper_argv'], info['ffmpeg_argv'], info['fps'] = helper_argv, ffmpeg_argv, fps
        load = [subprocess.Popen([sys.executable, '-c', 'while True: pass']) for _ in range(args.load)]

        # Chained as Capture._start_recording_segment chains them.
        started = time.monotonic()
        helper = subprocess.Popen(helper_argv, stdout=subprocess.PIPE, stderr=log,
                                  preexec_fn=session.capture._end_with_shell)
        ffmpeg = subprocess.Popen(ffmpeg_argv, stdin=helper.stdout, stdout=log, stderr=log,
                                  start_new_session=True)
        helper.stdout.close()

        compositor = compositor_pid()
        processes = {'helper': (helper.pid, True), 'ffmpeg': (ffmpeg.pid, True)}
        if compositor:
            # Its children are the whole session, so only its own time counts.
            processes['labwc'] = (compositor, False)
            info['compositor'] = Path(f'/proc/{compositor}/comm').read_text().strip()
        before = {name: cpu_seconds(*process) for name, process in processes.items()}
        gpu_before = {name: gpu_seconds(process[0]) for name, process in processes.items()}
        sampled = time.monotonic()
        latest = dict(before)
        memory = {}     # early on, and at the end: a recording must not grow with its length
        stalled = not args.stall
        while time.monotonic() - started < args.seconds:
            if not stalled and time.monotonic() - started >= args.seconds / 3:
                # The recorder stands still, as on a computer that is out of memory.
                stalled = True
                helper.send_signal(signal.SIGSTOP)
                time.sleep(args.stall)
                helper.send_signal(signal.SIGCONT)
            if helper.poll() is not None or ffmpeg.poll() is not None:
                info['ended_early'] = True
                break
            if not memory and time.monotonic() - started >= min(10, args.seconds / 2):
                memory = {name: [resident_mb(process[0])] for name, process in processes.items()}
            time.sleep(min(0.25, max(0.0, args.seconds - (time.monotonic() - started))))
        for name, sizes in memory.items():
            sizes.append(resident_mb(processes[name][0]))
        info['resident_mb'] = memory
        for name, process in processes.items():
            value = cpu_seconds(*process)
            if value is not None:
                latest[name] = value
        gpu_after = {name: gpu_seconds(process[0]) for name, process in processes.items()}
        elapsed = time.monotonic() - sampled
        info['recorded_wall_seconds'] = round(time.monotonic() - started, 3)
        info['cpu_seconds_per_second'] = {
            name: round((latest[name] - before[name]) / elapsed, 3)
            for name in processes if before[name] is not None and elapsed > 0}
        info['gpu_seconds_per_second'] = {
            f'{name} {engine}': round((used - gpu_before[name].get(engine, 0)) / elapsed, 3)
            for name in processes for engine, used in gpu_after[name].items() if elapsed > 0}

        # Stopped as Capture.stop_recording stops them.
        info['helper_status'] = stop(helper, signal.SIGINT, 4)
        try:
            ffmpeg.wait(timeout=30)
        except subprocess.TimeoutExpired:
            stop(ffmpeg, signal.SIGINT, 15)
        info['ffmpeg_status'] = ffmpeg.returncode
        info['size_bytes'] = video.stat().st_size if video.exists() else 0
    except (OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
        info['error'] = str(error)
        print(f'capture_bench: {error}', file=sys.stderr)
    finally:
        for process in load:
            process.kill()
        for process in load:
            process.wait()
        stop(helper)
        stop(ffmpeg)
        stop(beeper)
        status = stop(client)
        if status not in (0, None):
            info.setdefault('error', f'capture-bench exited with status {status}')
        log.close()

    report = analyze(video, client_log, beep_log if args.audio else None, info['fps'] or 30,
                     args.ffmpeg, args.ffprobe)
    recorded = re.findall(r'^lumen-screencast: recorded .*$', (out / 'pipeline.log').read_text(), re.M)
    if recorded:
        info['helper_says'] = recorded[-1]
    report['run'] = info
    report['faults'] = faults(report)
    write_report(report, out)
    return 1 if report['faults'] else 0


# Analysis

def read_client_log(path: Path):
    meta, lines = {}, []
    for line in path.read_text().splitlines():
        if line.startswith('#'):
            meta.update(item.split('=', 1) for item in line[1:].split())
        else:
            lines.append(line)
    rows = {}
    for row in csv.DictReader(lines):
        if not row.get('flash'):
            continue  # A line cut short.
        rows[int(row['n'])] = {
            'presented_ns': int(row['presented_ns']) if row['presented_ns'] else None,
            'flash': row['flash'] == '1',
            'ptr_x': int(row['ptr_x']) if row.get('ptr_x') else None,
        }
    width, height = (int(v) for v in meta['surface'].split('x'))
    return {'width': width, 'height': height, 'block': int(meta['block']),
            'pointer_step': int(meta.get('pointer_step', 7))}, rows


def read_beep_log(path: Path):
    with path.open(newline='') as handle:
        return [{'k': int(row['k']), 'heard_ns': int(row['write_ns']) + int(row['latency_us']) * 1000}
                for row in csv.DictReader(handle) if row.get('latency_us')]


def probe_video(path: Path, ffprobe: str):
    def entries(*selection):
        return subprocess.check_output(
            [ffprobe, '-v', 'error', '-select_streams', 'v:0', *selection, '-of', 'csv=p=0', str(path)],
            text=True)
    size = entries('-show_entries', 'stream=width,height').split()[0].split(',')
    pts = []
    for line in entries('-show_entries', 'frame=best_effort_timestamp_time').splitlines():
        value = line.split(',')[0]
        if value and value != 'N/A' and value[0] in '-0123456789':
            pts.append(float(value))
    return int(size[0]), int(size[1]), pts


def gray_frames(path: Path, ffmpeg: str, filters: str, width: int, height: int):
    """Every frame of the file through `filters`, none added or dropped, as gray bytes."""
    size = width * height
    # -nostdin: FFmpeg reads descriptor 0 for key presses. Where a session
    # starts us with it closed, the video it opens can become descriptor 0, and
    # it then eats bytes out of the file it is decoding.
    process = subprocess.Popen(
        [ffmpeg, '-nostdin', '-v', 'error', '-i', str(path), '-map', '0:v:0', '-vf', filters,
         '-fps_mode', 'passthrough', '-f', 'rawvideo', '-pix_fmt', 'gray', '-'],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
    try:
        while len(frame := process.stdout.read(size)) == size:
            yield frame
    finally:
        process.stdout.close()
        process.wait()


def decode_strip(blocks: bytes):
    """The frame number in a strip of one gray pixel per block, or None."""
    if len(blocks) != STRIP_BLOCKS or blocks[0] < 128 or blocks[1] >= 128:
        return None
    bits = [value >= 128 for value in blocks[2:]]
    if sum(bits) % 2:
        return None
    number = 0
    for bit in bits[:32]:
        number = number << 1 | bit
    return number


def pointer_position(band: bytes, width: int):
    """The leftmost column of a band that differs from its flat background."""
    background = sorted(band[:width])[width // 2]
    differs = bytes(abs(value - background) > POINTER_CONTRAST for value in range(256))
    found = [at for row in range(0, len(band), width)
             if (at := band[row:row + width].translate(differs).find(1)) >= 0]
    return min(found) if found else None


def percentile(values, share):
    ordered = sorted(values)
    at = (len(ordered) - 1) * share
    low = math.floor(at)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (at - low)


def rounded(value, digits=3):
    return round(value, digits)


def spread(values):
    return {'count': len(values), 'mean': rounded(statistics.fmean(values)),
            'std': rounded(statistics.pstdev(values)), 'p50': rounded(percentile(values, 0.5)),
            'p95': rounded(percentile(values, 0.95)), 'p99': rounded(percentile(values, 0.99)),
            'max': rounded(max(values))}


def frame_figures(numbers, rows):
    """`numbers` is the N read from each recorded frame in order, or None."""
    readable = [n for n in numbers if n in rows]
    figures = {
        'recorded': len(numbers), 'unreadable': len(numbers) - len(readable),
        'distinct': len(set(readable)),
        'repeated': sum(a is not None and a == b for a, b in zip(numbers, numbers[1:])),
        'first_n': readable[0] if readable else None, 'last_n': readable[-1] if readable else None,
    }
    if not readable:
        return figures
    first, last = rows[readable[0]]['presented_ns'], rows[readable[-1]]['presented_ns']
    if first is not None and last is not None:
        source = [n for n, row in rows.items()
                  if row['presented_ns'] is not None and first <= row['presented_ns'] <= last]
        missing = len(set(source) - set(readable))
        figures.update(source=len(source), missing=missing,
                       missing_percent=rounded(100 * missing / max(1, len(source)), 2))
        shown = sorted(rows[n]['presented_ns'] for n in source)
        if len(shown) > 1:
            figures['source_interval_ms_p50'] = rounded(
                percentile([(b - a) / 1e6 for a, b in zip(shown, shown[1:])], 0.5))
    distinct = [n for i, n in enumerate(readable) if i == 0 or n != readable[i - 1]]
    steps = Counter(b - a for a, b in zip(distinct, distinct[1:]))
    figures['n_delta_histogram'] = {str(step): steps[step] for step in sorted(steps)}
    return figures


def interval_figures(pts, fps):
    steps = [(b - a) * 1000 for a, b in zip(pts, pts[1:])]
    if not steps:
        return None
    nominal = 1000 / fps
    figures = spread(steps)
    figures.update(
        nominal=rounded(nominal),
        within_10_percent=rounded(sum(abs(s - nominal) <= 0.1 * nominal for s in steps) / len(steps), 4),
        above_150_percent=rounded(sum(s > 1.5 * nominal for s in steps) / len(steps), 4),
        # The first step is longer when there is sound: the file starts where
        # the sound's first whole packet does.
        uneven=sum(abs(s - nominal) > 0.5 for s in steps[1:]))
    return figures


def timestamp_figures(pts, numbers, rows):
    """How faithfully the file's timeline follows when frames were shown."""
    shown = [(at, n, rows[n]['presented_ns']) for at, n in zip(pts, numbers)
             if n in rows and rows[n]['presented_ns'] is not None]
    if len(shown) < 2:
        return None

    def strays(entries):
        at0, shown0 = entries[0][0], entries[0][2]
        residual = [(at - at0) - (presented - shown0) / 1e9 for at, _n, presented in entries]
        middle = statistics.median(residual)
        return spread([abs(value - middle) * 1000 for value in residual])

    first = {}
    for entry in shown:
        first.setdefault(entry[1], entry)
    return {'all_frames': strays(shown), 'first_of_each_number': strays(list(first.values()))}


def pointer_figures(video, ffmpeg, width, height, meta, numbers, rows):
    scale = width / meta['width']
    band = round(POINTER_BAND * scale)
    top = round(POINTER_Y * height - band / 2)
    step = meta['pointer_step'] * scale
    found = [pointer_position(frame, width) for frame in
             gray_frames(video, ffmpeg, f'crop={width}:{band}:0:{top}:exact=1,format=gray', width, band)]
    if len(found) != len(numbers):
        raise ValueError(f'{len(found)} frames searched for the pointer of {len(numbers)}')
    steps, off_grid, wraps = Counter(), 0, 0
    for a, b in zip(found, found[1:]):
        if a is None or b is None:
            continue
        if b - a < -width / 2:
            wraps += 1
            continue
        units = (b - a) / step
        off_grid += abs(units - round(units)) > 0.25
        steps[round(units)] += 1
    # Where the pointer is, against where it was put for the frame behind it.
    offsets = [x / scale - rows[n]['ptr_x'] for x, n in zip(found, numbers)
               if x is not None and n in rows and rows[n]['ptr_x'] is not None]
    return {'frames': len(found), 'not_found': found.count(None), 'wraps': wraps, 'off_grid': off_grid,
            'step_histogram': {str(k): steps[k] for k in sorted(steps)},
            'offset_from_commanded_px': spread(offsets) if offsets else None}


def decode_audio(path: Path, ffmpeg: str):
    """Mono samples at 48 kHz and a function from sample index to the file's time."""
    result = subprocess.run(
        [ffmpeg, '-nostdin', '-hide_banner', '-nostats', '-v', 'info', '-copyts', '-i', str(path), '-map', '0:a:0',
         '-af', f'aresample={AUDIO_RATE},aformat=sample_fmts=s16:channel_layouts=mono,ashowinfo',
         '-f', 's16le', '-'],
        stdin=subprocess.DEVNULL, capture_output=True, check=True)
    samples = array('h')
    samples.frombytes(result.stdout[:len(result.stdout) // 2 * 2])
    starts, times, total = [], [], 0
    for match in re.finditer(rb'pts_time:(-?[0-9.]+).*?nb_samples:(\d+)', result.stderr):
        starts.append(total)
        times.append(float(match[1]))
        total += int(match[2])
    if not starts or total != len(samples):
        raise ValueError(f'audio: {total} samples timed, {len(samples)} decoded')

    def time_of(index):
        block = bisect.bisect_right(starts, index) - 1
        return times[block] + (index - starts[block]) / AUDIO_RATE

    return samples, time_of


def onsets(samples):
    """The first loud sample of each burst that follows half a second of quiet."""
    found, last = [], None
    for index, value in enumerate(samples):
        if value > ONSET_LEVEL or value < -ONSET_LEVEL:
            if last is None or index - last >= ONSET_QUIET:
                found.append(index)
            last = index
    return found


def offsets_summary(offsets):
    if not offsets:
        return {'count': 0}
    return {'count': len(offsets), 'mean': rounded(statistics.fmean(offsets)), 'min': rounded(min(offsets)),
            'max': rounded(max(offsets)), 'drift': rounded(offsets[-1] - offsets[0])}


def av_figures(video, ffmpeg, beeps, pts, numbers, rows):
    samples, time_of = decode_audio(video, ffmpeg)
    heard_in_file = [time_of(index) for index in onsets(samples)]
    flashes, seen = [], set()
    for at, n in zip(pts, numbers):
        if n in rows and rows[n]['flash'] and rows[n]['presented_ns'] is not None and n not in seen:
            seen.add(n)
            flashes.append((at, n, rows[n]['presented_ns']))
    shown = [rows[n]['presented_ns'] for n in numbers if n in rows and rows[n]['presented_ns'] is not None]
    presented_flashes = sum(bool(shown) and row['flash'] and row['presented_ns'] is not None
                            and shown[0] <= row['presented_ns'] <= shown[-1] for row in rows.values())

    def logged(estimate_ns):
        beep = min(beeps, key=lambda row: abs(row['heard_ns'] - estimate_ns), default=None)
        return beep if beep and abs(beep['heard_ns'] - estimate_ns) < 0.5e9 * FLASH_PERIOD else None

    pairs = []
    for flash_pts, n, presented in flashes:
        beep_pts = min(heard_in_file, key=lambda at: abs(at - flash_pts), default=None)
        if beep_pts is None or abs(beep_pts - flash_pts) > FLASH_PERIOD / 2:
            continue
        beep = logged(presented + (beep_pts - flash_pts) * 1e9)
        if beep:
            offset = (beep_pts - flash_pts) - (beep['heard_ns'] - presented) / 1e9
            pairs.append({'n': n, 'flash_pts': rounded(flash_pts, 4), 'beep_pts': rounded(beep_pts, 4),
                          'offset_ms': rounded(offset * 1000, 2)})

    # The same from every beep, against the video's timeline around it: half
    # of the one-frame flashes of a 60 Hz screen are not in a 30 fps file.
    # Only the first frame of each number: a repeat says nothing about when it was shown.
    first = {}
    for at, n in zip(pts, numbers):
        if n in rows and rows[n]['presented_ns'] is not None:
            first.setdefault(n, (at, at - rows[n]['presented_ns'] / 1e9))
    every = []
    for beep_pts in heard_in_file:
        nearby = [mapped for at, mapped in first.values() if abs(at - beep_pts) <= 1]
        if not nearby:
            continue
        video_map = statistics.median(nearby)
        beep = logged((beep_pts - video_map) * 1e9)
        if beep:
            every.append(rounded(((beep_pts - beep['heard_ns'] / 1e9) - video_map) * 1000, 2))

    return {
        'flashes_presented': presented_flashes, 'flashes_recorded': len(flashes),
        'beeps_logged': len(beeps), 'beeps_heard_in_file': len(heard_in_file),
        'pairs': pairs, 'offset_ms': offsets_summary([pair['offset_ms'] for pair in pairs]),
        'offset_all_beeps_ms': offsets_summary(every),
        'first_audio_pts': rounded(time_of(0), 4), 'first_video_pts': rounded(pts[0], 4) if pts else None,
    }


def analyze(video, client_log, beep_log, fps, ffmpeg='ffmpeg', ffprobe='ffprobe'):
    """A report as a dictionary. Trouble is reported in it, not raised."""
    report = {'video': str(video)}
    try:
        meta, rows = read_client_log(Path(client_log))
        width, height, pts = probe_video(Path(video), ffprobe)
        scale = width / meta['width']
        strip_width = round(STRIP_BLOCKS * meta['block'] * scale)
        strip_height = round(meta['block'] * scale)
        filters = f'crop={strip_width}:{strip_height}:0:0:exact=1,format=gray,scale={STRIP_BLOCKS}:1:flags=area'
        numbers = [decode_strip(frame) for frame in
                   gray_frames(Path(video), ffmpeg, filters, STRIP_BLOCKS, 1)]
        report.update(size=f'{width}x{height}', surface=f"{meta['width']}x{meta['height']}")
        if len(numbers) != len(pts):
            # Which number belongs to which time would be a guess.
            raise ValueError(f'{len(numbers)} frames decoded but {len(pts)} have a time')
        report['frames'] = frame_figures(numbers, rows)
        report['intervals_ms'] = interval_figures(pts, fps)
        report['timestamps_ms'] = timestamp_figures(pts, numbers, rows)
        report['pointer'] = None
        if any(row['ptr_x'] is not None for row in rows.values()):
            report['pointer'] = pointer_figures(Path(video), ffmpeg, width, height, meta, numbers, rows)
        report['av'] = None
        if beep_log:
            report['av'] = av_figures(Path(video), ffmpeg, read_beep_log(Path(beep_log)), pts, numbers, rows)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError) as error:
        report['error'] = f'{type(error).__name__}: {error}'
    return report


def faults(report):
    """What the file breaks of what a recording holds to, as sentences."""
    found = []
    run = report.get('run') or {}
    if run.get('error'):
        found.append(f"The run failed: {run['error']}")
    if run.get('ended_early'):
        found.append('The recorder ended by itself')
    if report.get('error'):
        found.append(f"The file could not be read: {report['error']}")
    for name in ('helper', 'ffmpeg'):
        if run and run.get(f'{name}_status') != 0:
            found.append(f"{name} ended with status {run.get(f'{name}_status')}")
    frames, gaps = report.get('frames'), report.get('intervals_ms')
    if frames and frames['unreadable']:
        found.append(f"{frames['unreadable']} frames do not show the screen's own pixels")
    if gaps and gaps['uneven']:
        found.append(f"{gaps['uneven']} frames are not one {gaps['nominal']} ms step after the one before")
    if frames and run.get('recorded_wall_seconds'):
        length = frames['recorded'] / run['fps']
        if abs(length - run['recorded_wall_seconds']) > 1:
            found.append(f"The file is {length:.2f} s long after {run['recorded_wall_seconds']:.2f} s of recording")
    if stalls := re.search(r'(\d+) stalls', run.get('helper_says', '')):
        if int(stalls[1]):
            found.append(f'The recorder stood still {stalls[1]} times')
    sound = (report.get('av') or {}).get('offset_all_beeps_ms') or {}
    if report.get('av') and not sound.get('count'):
        found.append('No beep in the file could be matched to the one played')
    elif sound.get('count') and (sound['min'] < -SOUND_EARLY_MS or sound['max'] > SOUND_LATE_MS):
        found.append(f"Sound is between {sound['min']} and {sound['max']} ms after the picture")
    for name, sizes in (run.get('resident_mb') or {}).items():
        index = INDEX_MB_A_MINUTE * run.get('recorded_wall_seconds', 0) / 60 if name == 'ffmpeg' else 0
        if None not in sizes and sizes[-1] - sizes[0] > MEMORY_GROWTH_MB + index:
            found.append(f'{name} grew from {sizes[0]} to {sizes[-1]} MB')
    return found


def report_text(report):
    lines = []
    run = report.get('run')
    if run:
        lines.append(f"Pipeline {run['pipeline']}, {run['fps']} fps, {run['seconds']} s, "
                     f"audio={run['audio']}, load={run['load']}, every={run['every']}, "
                     f"still={run['still']}, pointer={run['pointer']}, stall={run.get('stall', 0)}")
        if run.get('cpu_seconds_per_second') is not None:
            cpu = ', '.join(f'{k} {v}' for k, v in run['cpu_seconds_per_second'].items())
            lines.append(f'CPU seconds per second: {cpu}')
        if run.get('gpu_seconds_per_second'):
            gpu = ', '.join(f'{k} {v}' for k, v in run['gpu_seconds_per_second'].items())
            lines.append(f'GPU seconds per second: {gpu}')
        if run.get('resident_mb'):
            held = ', '.join(f'{k} {v[0]} then {v[-1]}' for k, v in run['resident_mb'].items())
            lines.append(f'Memory in MB, early then at the end: {held}')
        if run.get('helper_says'):
            lines.append(run['helper_says'])
        if run.get('size_bytes'):
            lines.append(f"File: {run['size_bytes'] / 1e6:.2f} MB, {run['size_bytes'] * 8 / 1e6 / run['seconds']:.2f} Mbit/s")
        lines.append(f"Exit status: helper {run.get('helper_status')}, ffmpeg {run.get('ffmpeg_status')}")
        if run.get('error'):
            lines.append(f"Run error: {run['error']}")
    if report.get('error'):
        lines.append(f"Analysis error: {report['error']}")
    if frames := report.get('frames'):
        lines.append(f"Frames ({report['size']}): {frames['recorded']} recorded, {frames['unreadable']} unreadable, "
                     f"{frames['distinct']} distinct, {frames['repeated']} repeated, "
                     f"N {frames['first_n']}..{frames['last_n']}")
        if 'source' in frames:
            lines.append(f"Source: {frames['source']} frames every {frames.get('source_interval_ms_p50')} ms, "
                         f"{frames['missing']} missing ({frames['missing_percent']}%)")
            lines.append(f"N deltas: {frames['n_delta_histogram']}")
    if gaps := report.get('intervals_ms'):
        lines.append(f"Intervals ms: nominal {gaps['nominal']}, mean {gaps['mean']}, p50 {gaps['p50']}, "
                     f"p95 {gaps['p95']}, p99 {gaps['p99']}, max {gaps['max']}; "
                     f"{gaps['within_10_percent']:.1%} within 10%, {gaps['above_150_percent']:.1%} above 150%, "
                     f"{gaps['uneven']} uneven")
    if stamps := report.get('timestamps_ms'):
        for name, label in (('all_frames', 'all frames'), ('first_of_each_number', 'first of each N')):
            values = stamps[name]
            lines.append(f"Timestamp error ms ({label}): mean {values['mean']}, std {values['std']}, "
                         f"p95 {values['p95']}, p99 {values['p99']}, max {values['max']}")
    if pointer := report.get('pointer'):
        lines.append(f"Pointer steps (source steps: count): {pointer['step_histogram']}; "
                     f"{pointer['not_found']} frames without a pointer, {pointer['off_grid']} off the grid, "
                     f"{pointer['wraps']} wraps")
    if av := report.get('av'):
        lines.append(f"Flashes: {av['flashes_presented']} shown, {av['flashes_recorded']} recorded; beeps: "
                     f"{av['beeps_logged']} played, {av['beeps_heard_in_file']} in the file")
        for key, label in (('offset_ms', 'flash/beep pairs'), ('offset_all_beeps_ms', 'all beeps')):
            values = av[key]
            if values['count']:
                lines.append(f"A/V offset ms ({label}, positive = sound late): {values['count']} pairs, "
                             f"mean {values['mean']}, min {values['min']}, max {values['max']}, "
                             f"drift {values['drift']}")
            else:
                lines.append(f'A/V offset ({label}): no pairs')
        lines.append(f"First audio pts {av['first_audio_pts']}, first video pts {av['first_video_pts']}")
    lines.extend(f'Not held: {fault}' for fault in report.get('faults', ()))
    return '\n'.join(lines) + '\n'


def write_report(report, out: Path):
    out.mkdir(parents=True, exist_ok=True)
    (out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    text = report_text(report)
    (out / 'report.txt').write_text(text)
    print(text, end='', flush=True)


def main(argv=None):
    env = os.environ.get
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    commands = parser.add_subparsers(dest='command', required=True)
    run = commands.add_parser('run', help='record the test client and analyze the file')
    run.add_argument('--pipeline', choices=sorted(PIPELINES), default='record')
    run.add_argument('--fps', type=int, default=0, help='frames a second, or 0 for the pipeline\'s own choice')
    run.add_argument('--seconds', type=float, default=20)
    run.add_argument('--audio', action='store_true', help='record the default sink, with flashes and beeps')
    run.add_argument('--mic', help='also record this PulseAudio source as the microphone')
    run.add_argument('--every', type=int, default=1, help='new content every K refreshes')
    run.add_argument('--still', metavar='FROM:TO', help='draw nothing from one refresh to another')
    run.add_argument('--pointer', action='store_true', help='move the pointer evenly')
    run.add_argument('--load', type=int, default=0, help='busy processes beside the recording')
    run.add_argument('--stall', type=float, default=0, help='stop the recorder for this many seconds on the way')
    run.add_argument('--bench-bin', default=env('LUMEN_CAPTURE_BENCH_BIN', '/opt/bench'))
    run.add_argument('--helper-dir', default=env('LUMEN_CAPTURE_BENCH_HELPERS', '/opt/lumen'))
    run.add_argument('--capture-py', default=env('LUMEN_CAPTURE_BENCH_CAPTURE_PY', str(HERE / 'capture.py')))
    again = commands.add_parser('analyze', help='analyze a recording of the test client')
    again.add_argument('--video', required=True)
    again.add_argument('--client-log', required=True)
    again.add_argument('--beep-log')
    again.add_argument('--fps', type=int, default=30)
    for command in (run, again):
        command.add_argument('--out', required=True)
        command.add_argument('--ffmpeg', default=env('LUMEN_CAPTURE_BENCH_FFMPEG', 'ffmpeg'))
        command.add_argument('--ffprobe', default=env('LUMEN_CAPTURE_BENCH_FFPROBE', 'ffprobe'))
    args = parser.parse_args(argv)
    if args.command == 'run':
        return record(args)
    write_report(analyze(args.video, args.client_log, args.beep_log, args.fps,
                         args.ffmpeg, args.ffprobe), Path(args.out))
    return 0


if __name__ == '__main__':
    sys.exit(main())
