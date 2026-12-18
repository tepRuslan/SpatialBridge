#!/usr/bin/env python3
"""Publish a fresh signed bundle without merging files from an older release."""
import ctypes
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

source, target = (Path(path).absolute() for path in sys.argv[1:])
target.parent.mkdir(parents=True, exist_ok=True)
rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int

def bundle_id(bundle):
    with (bundle / "Contents/Info.plist").open("rb") as f:
        return plistlib.load(f)["CFBundleIdentifier"]

if source == target or target.suffix != ".app" or target.is_symlink():
    raise SystemExit("Specify a distinct .app destination.")
with tempfile.TemporaryDirectory(prefix=".spatial-bridge-", dir=target.parent) as tmp:
    staged = Path(tmp) / target.name
    subprocess.run(["/usr/bin/ditto", "--norsrc", "--noextattr", source, staged], check=True)
    subprocess.run(["/usr/bin/xattr", "-cr", staged], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", staged], check=True)
    exists = target.exists()
    if exists and bundle_id(target) != bundle_id(source):
        raise SystemExit("Destination belongs to a different application.")
    # macOS renamex_np atomically publishes a new name or exchanges whole bundles.
    flag = 0x2 if exists else 0x4  # RENAME_SWAP / RENAME_EXCL
    if rename(os.fsencode(staged), os.fsencode(target), flag) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), target)
