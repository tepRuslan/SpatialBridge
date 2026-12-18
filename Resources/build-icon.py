#!/usr/bin/env python3
"""Package standard and Retina PNG representations into a macOS ICNS container."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

master, destination = map(Path, sys.argv[1:])
representations = [
    (b"icp4", 16), (b"ic11", 32), (b"icp5", 32), (b"ic12", 64),
    (b"ic07", 128), (b"ic13", 256), (b"ic08", 256), (b"ic14", 512),
    (b"ic09", 512), (b"ic10", 1024),
]
blocks = []
with tempfile.TemporaryDirectory() as work:
    for kind, pixels in representations:
        png = Path(work) / f"{pixels}.png"
        if not png.exists():
            subprocess.run(["/usr/bin/sips", "-s", "format", "png", "-z", str(pixels),
                            str(pixels), str(master), "--out", str(png)], check=True,
                           stdout=subprocess.DEVNULL)
        data = png.read_bytes()
        if data[:8] != b"\x89PNG\r\n\x1a\n" or struct.unpack(">II", data[16:24]) != (pixels, pixels):
            raise ValueError(f"Invalid {pixels}-pixel icon representation")
        blocks.append(struct.pack(">4sI", kind, 8 + len(data)) + data)
payload = b"".join(blocks)
destination.write_bytes(struct.pack(">4sI", b"icns", 8 + len(payload)) + payload)
