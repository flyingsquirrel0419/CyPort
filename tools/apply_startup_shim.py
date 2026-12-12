#!/usr/bin/env python3
"""Replace only the stock v1.7 shim in a locally built IPA; re-sign afterward."""
import argparse
import shutil
import struct
import uuid
import zipfile
from pathlib import Path

STOCK_UUID = uuid.UUID("cca675ea-7245-38bc-bcdc-8a85c2dc4158")
SHIM_PATH = "Payload/Cyberpunk2077.app/Frameworks/libMacShim.dylib"
FIX_MARKER = b"retrying with compact bounds"


def dylib_uuid(data):
    if len(data) < 32:
        raise ValueError("truncated Mach-O")
    magic, cpu, _, kind, count, size = struct.unpack_from("<6I", data)
    if (magic, cpu, kind) != (0xfeedfacf, 0x0100000C, 6) or size > len(data) - 32:
        raise ValueError("expected a thin arm64 Mach-O dylib")
    offset = 32
    for _ in range(count):
        if offset + 8 > 32 + size:
            break
        command, length = struct.unpack_from("<2I", data, offset)
        if length < 8 or offset + length > 32 + size:
            break
        if command == 0x1B and length >= 24:
            return uuid.UUID(bytes=data[offset + 8:offset + 24])
        offset += length
    raise ValueError("missing Mach-O UUID")


def repack(source, rebuilt, output):
    new = rebuilt.read_bytes()
    if dylib_uuid(new) == STOCK_UUID or FIX_MARKER not in new:
        raise ValueError("the replacement does not contain the startup pool fix")
    if output.exists() or output.resolve() == source.resolve():
        raise ValueError("choose a new output path")
    with zipfile.ZipFile(source) as original:
        names = original.namelist()
        if len(names) != len(set(names)) or SHIM_PATH not in names:
            raise ValueError("unexpected or ambiguous CyPort IPA structure")
        if dylib_uuid(original.read(SHIM_PATH)) != STOCK_UUID:
            raise ValueError("this patch requires the stock CyPort 1.7 shim UUID")
        created = False
        try:
            with output.open("xb") as dest:
                created = True
                with zipfile.ZipFile(dest, "w") as patched:
                    for info in original.infolist():
                        if info.filename == SHIM_PATH:
                            patched.writestr(info, new)
                        else:
                            with original.open(info) as src, patched.open(
                                info, "w", force_zip64=info.file_size >= 2**31
                            ) as dst:
                                shutil.copyfileobj(src, dst)
        except BaseException:
            if created:
                output.unlink(missing_ok=True)
            raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("source", "rebuilt", "output"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    try:
        repack(args.source, args.rebuilt, args.output)
    except (OSError, ValueError, zipfile.BadZipFile) as exc:
        parser.exit(1, f"{exc}\n")
    print(f"Wrote {args.output}; re-sign it before installation.")
