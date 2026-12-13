#!/usr/bin/env python3
"""Mock command TTS provider for the isolated lab dashboard: ignores the text, writes a 0.6 s 440 Hz tone.

Usage: tts_tone.py <output_path>   (24 kHz, mono, 16-bit WAV; the server reads WAV by its RIFF header)
"""
import math
import struct
import sys
import wave

RATE = 24000
SECONDS = 0.6
FREQUENCY = 440.0
AMPLITUDE = 0.3


def main() -> None:
    out = sys.argv[1]
    count = int(RATE * SECONDS)
    frames = b"".join(
        struct.pack("<h", int(AMPLITUDE * 32767 * math.sin(2 * math.pi * FREQUENCY * i / RATE))) for i in range(count)
    )
    with wave.open(out, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(RATE)
        wav.writeframes(frames)


if __name__ == "__main__":
    main()
