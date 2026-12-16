# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthesize a crisp mechanical camera shutter sound WAV without external assets."""
import math
from pathlib import Path
import struct
import sys
import wave


def synthesize_shutter(path: Path, sample_rate: int = 44100) -> Path:
    """Write a ~115 ms crisp two-stage leaf shutter click-clack to `path`."""
    duration = 0.115
    total = int(sample_rate * duration)
    samples = []
    # Deterministic LFSR-like PRNG for subtle mechanical air/blade transient
    seed = 0x5A3C9E17
    for i in range(total):
        t = i / sample_rate
        seed = (seed * 1664525 + 1013904223) & 0xFFFFFFFF
        noise = ((seed >> 16) / 32768.0) - 1.0

        # Stage 1: sharp shutter release snap at t=0.000s
        env1 = math.exp(-t / 0.0085)
        click1 = (
            0.55 * math.sin(2 * math.pi * 1850 * t)
            + 0.30 * math.sin(2 * math.pi * 3400 * t)
            + 0.45 * noise
        ) * env1

        # Stage 2: softer mechanical curtain return at t=0.044s
        t2 = t - 0.044
        if t2 >= 0.0:
            env2 = math.exp(-t2 / 0.014)
            click2 = (
                0.42 * math.sin(2 * math.pi * 1280 * t2)
                + 0.22 * math.sin(2 * math.pi * 2450 * t2)
                + 0.32 * noise
            ) * env2
        else:
            click2 = 0.0

        # Gentle fade-in over first 1 ms to prevent DC pop
        fade_in = min(1.0, t / 0.001)
        val = max(-0.92, min(0.92, (click1 + click2) * 0.65 * fade_in))
        samples.append(int(val * 32767))

    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), 'wb') as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(sample_rate)
        wav.writeframes(struct.pack('<' + 'h' * len(samples), *samples))
    return path


if __name__ == '__main__':
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).with_name('shutter.wav')
    synthesize_shutter(target)
