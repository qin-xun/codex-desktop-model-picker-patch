"""Read-only: verify every asar entry's whole-file SHA256 against the header; list differing blocks on mismatch."""
import hashlib
import json
import mmap
import struct
import sys


def main():
    path = sys.argv[1]
    with open(path, "rb") as f:
        _, pickle_size, _, json_len = struct.unpack("<IIII", f.read(16))
        header = json.loads(f.read(json_len))
    base = 8 + pickle_size
    checked, bad = 0, []
    with open(path, "rb") as f:
        mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)

        def walk(node, prefix):
            nonlocal checked
            for name, child in node.get("files", {}).items():
                p = prefix + "/" + name
                if "files" in child:
                    walk(child, p)
                    continue
                if child.get("unpacked") or "integrity" not in child:
                    continue
                start, size = base + int(child["offset"]), int(child["size"])
                integ = child["integrity"]
                checked += 1
                if hashlib.sha256(mm[start:start + size]).hexdigest() != integ["hash"]:
                    bs = integ["blockSize"]
                    blocks = [hashlib.sha256(mm[start + i:start + min(i + bs, size)]).hexdigest()
                              for i in range(0, size, bs)]
                    diff = [i for i, (a, b) in enumerate(zip(blocks, integ["blocks"])) if a != b]
                    bad.append((p, size, diff))

        walk(header, "")
        mm.close()
    print(f"{path}\n  checked {checked} files, {len(bad)} with a hash mismatch")
    for p, size, diff in bad:
        print(f"  MISMATCH {p} size={size} differing blocks={diff}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
