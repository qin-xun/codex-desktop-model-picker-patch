"""Patch the Codex desktop model-picker filter (26.1215 line) while keeping asar integrity consistent.

Three things must change together; the runtime verifies each layer and kills the app when any
of them disagrees ("Integrity check failed for asar archive"):
  1. JS content inside webview.asar: two length-preserving edits to the picker filters
  2. the per-file SHA256 values stored in the webview.asar header for those two files
  3. the webview.asar header hash pinned in ChatGPT.exe (resource INTEGRITY/ELECTRONASAR)

Usage (stdlib only, run with `python -I`):
    patch_webview.py status --asar <webview.asar> --exe <ChatGPT.exe>
    patch_webview.py apply  --asar <writable webview.asar> --exe <writable ChatGPT.exe>
Exit codes: 0 consistent, 2 layout not recognised, 3 write error.
"""
import argparse
import hashlib
import json
import mmap
import os
import struct
import sys

# (anchor containing the edit, original bytes, replacement of the same length)
SITES = [
    # catalog filter: keep every model except the auto-review one, hidden or not
    (b'codex-auto-review"!==r.model&&!r.hidden', b"!r.hidden", b"!0       "),
    # composer picker filter: same idea
    (b"nQ=({hidden:e,model:t})=>!e||", b"!e||", b"!0||"),
]
EXE_ASAR_ENTRY = b'"file":"resources\\\\webview.asar","alg":"SHA256","value":"'
HEX = b"0123456789abcdef"


def read_header(path):
    """Return (raw header bytes, offset of the first file's data, header length)."""
    with open(path, "rb") as f:
        _, pickle_size, _, json_len = struct.unpack("<IIII", f.read(16))
        raw = f.read(json_len)
    return raw, 8 + pickle_size, json_len


def walk(node, prefix=""):
    for name, child in node.get("files", {}).items():
        path = f"{prefix}/{name}"
        if "files" in child:
            yield from walk(child, path)
        else:
            yield path, child


def count(haystack, needle):
    n, pos = 0, haystack.find(needle)
    while pos != -1:
        n += 1
        pos = haystack.find(needle, pos + 1)
    return n


def entry_at(header, base, pos):
    """Return (path, meta) for the packed entry that holds absolute file offset pos."""
    for path, meta in walk(header):
        if meta.get("unpacked"):
            continue
        start = int(meta["offset"])
        if start <= pos - base < start + int(meta["size"]):
            return path, meta
    raise LookupError(f"no asar entry at offset {pos}")


def file_integrity(mm, start, size, block_size):
    def digest(lo, hi):
        return hashlib.sha256(mm[lo:hi]).hexdigest()

    return {"algorithm": "SHA256", "hash": digest(start, start + size), "blockSize": block_size,
            "blocks": [digest(start + i, start + min(i + block_size, size))
                       for i in range(0, size, block_size)]}


def site_states(mm):
    """Return [(state, absolute offset of the edited bytes)] for both filter sites."""
    out = []
    for anchor, old, new in SITES:
        patched = anchor.replace(old, new)
        n_orig, n_patched = count(mm, anchor), count(mm, patched)
        if (n_orig, n_patched) == (1, 0):
            state = "original"
        elif (n_orig, n_patched) == (0, 1):
            state = "patched"
        else:
            raise LookupError(f"expected one filter site, found original={n_orig} patched={n_patched}: {anchor!r}")
        pos = mm.find(anchor if state == "original" else patched)
        out.append((state, pos + anchor.find(old)))
    return out


def pinned_hash(exe):
    """Return (hash hex pinned in the exe for webview.asar, file offset of its first char)."""
    positions, pos = [], exe.find(EXE_ASAR_ENTRY)
    while pos != -1:
        positions.append(pos)
        pos = exe.find(EXE_ASAR_ENTRY, pos + 1)
    if len(positions) != 1:
        raise LookupError(f"expected one webview.asar entry in the exe integrity resource, found {len(positions)}")
    start = positions[0] + len(EXE_ASAR_ENTRY)
    value = exe[start:start + 64]
    if len(value) != 64 or any(b not in HEX for b in value):
        raise LookupError("webview.asar entry in the exe is not a SHA256 hex value")
    return value.decode(), start


def inspect(asar, exe):
    raw, base, _ = read_header(asar)
    header = json.loads(raw)
    report = {"asar": os.path.basename(asar), "sites": []}
    with open(asar, "rb") as f:
        mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        try:
            for state, edit in site_states(mm):
                path, meta = entry_at(header, base, edit)
                start = base + int(meta["offset"])
                actual = file_integrity(mm, start, int(meta["size"]), meta["integrity"]["blockSize"])
                report["sites"].append({"state": state, "file": path,
                                        "header_matches_content": actual == meta["integrity"]})
        finally:
            mm.close()
    report["header_hash"] = hashlib.sha256(raw).hexdigest()
    with open(exe, "rb") as f:
        report["exe_pinned_hash"], _ = pinned_hash(f.read())
    report["exe_matches_header"] = report["exe_pinned_hash"] == report["header_hash"]
    report["ok"] = (all(s["state"] == "patched" and s["header_matches_content"] for s in report["sites"])
                    and report["exe_matches_header"])
    return report, raw, base


def replace_entry_integrity(raw, path, meta, new_integrity):
    """Swap one entry's integrity object inside the raw header, keeping the byte length."""
    old_blob = json.dumps(meta["integrity"], separators=(",", ":")).encode()
    new_blob = json.dumps(new_integrity, separators=(",", ":")).encode()
    if len(old_blob) != len(new_blob):
        raise ValueError("integrity serialization changed length")
    marker = f'"{path.rsplit("/", 1)[-1]}":'.encode()
    head = f'{{"size":{meta["size"]},"offset":"{meta["offset"]}",'.encode()
    pos = raw.find(marker)
    while pos != -1:
        if raw.startswith(head, pos + len(marker)):
            at = raw.find(old_blob, pos, pos + 1200)
            if pos < at < pos + 300:  # the blob must sit right behind this entry's head
                return raw[:at] + new_blob + raw[at + len(old_blob):]
        pos = raw.find(marker, pos + 1)
    raise LookupError(f"cannot locate the header entry of {path}")


def write_at(path, offset, data):
    with open(path, "r+b") as f:
        f.seek(offset)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())


def apply(asar, exe):
    # 1. JS content
    with open(asar, "rb") as f:
        mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        try:
            pending = [(edit, old, new) for (state, edit), (_, old, new) in zip(site_states(mm), SITES)
                       if state == "original"]
        finally:
            mm.close()
    for edit, old, new in pending:
        write_at(asar, edit, new)

    # 2. per-file hashes in the header, recomputed from the content now on disk
    raw, base, json_len = read_header(asar)
    header = json.loads(raw)
    with open(asar, "rb") as f:
        mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        try:
            for _, edit in site_states(mm):
                path, meta = entry_at(header, base, edit)
                start = base + int(meta["offset"])
                actual = file_integrity(mm, start, int(meta["size"]), meta["integrity"]["blockSize"])
                if actual != meta["integrity"]:
                    raw = replace_entry_integrity(raw, path, meta, actual)
        finally:
            mm.close()
    if len(raw) != json_len:
        raise ValueError("header length changed")
    write_at(asar, 16, raw)

    # 3. header hash pinned in the exe
    with open(exe, "rb") as f:
        old_hash, offset = pinned_hash(f.read())
    new_hash = hashlib.sha256(raw).hexdigest()
    if old_hash != new_hash:
        write_at(exe, offset, new_hash.encode())
    return len(pending)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("mode", choices=("status", "apply"))
    parser.add_argument("--asar", required=True, help="webview.asar (apply needs a writable copy)")
    parser.add_argument("--exe", required=True, help="ChatGPT.exe from the same package")
    args = parser.parse_args()
    try:
        if args.mode == "apply":
            print(f"content edits applied: {apply(args.asar, args.exe)}")
        report, _, _ = inspect(args.asar, args.exe)
    except (LookupError, ValueError) as e:
        print(f"NOT RECOGNISED: {e}")
        return 2
    except OSError as e:
        print(f"WRITE ERROR: {e!r}")
        return 3
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
