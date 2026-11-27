#!/usr/bin/env python3
"""Generate launcher manifest with Adler-32 checksums for all parts."""

import sys
import zlib
from pathlib import Path

def adler32_checksum(data: bytes) -> str:
    """Calculate Adler-32 checksum and return as hex string."""
    return f"{zlib.adler32(data):08x}"

def main():
    script_dir = Path(__file__).parent
    parts = ["network.lua", "tasks.lua", "system.lua", "apps.lua", "boot.lua"]
    entries = []

    for part_name in parts:
        part_path = script_dir / part_name
        
        try:
            # Read with UTF-8 BOM removal and normalize line endings
            data = part_path.read_text(encoding="utf-8-sig")
            data = data.replace("\r\n", "\n").replace("\r", "\n")
            data_bytes = data.encode("utf-8")
            
            checksum = adler32_checksum(data_bytes)
            size = len(data_bytes)
            entries.append(f"{part_name} {size} {checksum}")
            print(f"[OK] {part_name:20} {size:7} bytes {checksum}")
            
        except FileNotFoundError:
            print(f"[ERROR] {part_name}: file not found", file=sys.stderr)
            return 1
        except Exception as e:
            print(f"[ERROR] {part_name}: {e}", file=sys.stderr)
            return 1

    # Write manifest
    manifest_path = script_dir / "manifest.txt"
    manifest_content = "\n".join(entries) + "\n"
    
    try:
        manifest_path.write_text(manifest_content, encoding="ascii", newline="\n")
        print(f"\nUpdated {manifest_path.relative_to(script_dir.parent.parent)}")
        return 0
    except Exception as e:
        print(f"[ERROR] Could not write manifest: {e}", file=sys.stderr)
        return 1

if __name__ == "__main__":
    sys.exit(main())
