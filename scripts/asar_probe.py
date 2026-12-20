"""Read-only: map absolute byte offsets in an asar back to its entries and report integrity metadata."""
import json
import struct
import sys


def read_header(path):
    with open(path, "rb") as f:
        _, pickle_size, _, json_len = struct.unpack("<IIII", f.read(16))
        raw = f.read(json_len)
    return json.loads(raw), 8 + pickle_size, raw


def walk(node, prefix=""):
    for name, child in node.get("files", {}).items():
        p = prefix + "/" + name
        if "files" in child:
            yield from walk(child, p)
        else:
            yield p, child


def main():
    path = sys.argv[1]
    header, base, raw = read_header(path)
    entries = list(walk(header))
    with_integrity = [p for p, m in entries if "integrity" in m]
    unpacked = [p for p, m in entries if m.get("unpacked")]
    print(path)
    print(f"  header json bytes={len(raw)} base={base} entries={len(entries)} "
          f"with_integrity={len(with_integrity)} unpacked={len(unpacked)}")
    for off in map(int, sys.argv[2:]):
        hits = []
        for p, m in entries:
            if m.get("unpacked"):
                continue
            start = int(m.get("offset", -1))
            if start <= off - base < start + int(m["size"]):
                hits.append((p, m))
        if not hits:
            print(f"  @{off} -> no entry" + (" (inside header)" if off < base else ""))
        for p, m in hits:
            rel = off - base - int(m["offset"])
            print(f"  @{off} -> {p} size={m['size']} rel={rel}")
            integ = m.get("integrity")
            if integ:
                block = rel // integ["blockSize"]
                print(f"     integrity: alg={integ['algorithm']} blockSize={integ['blockSize']} "
                      f"blocks={len(integ['blocks'])} patched byte is in block {block}")
            else:
                print("     integrity: none")
    if with_integrity:
        p, m = next((p, m) for p, m in entries if "integrity" in m)
        print("  sample entry:", p, json.dumps(m["integrity"])[:300])


if __name__ == "__main__":
    main()
