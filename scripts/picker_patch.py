"""Byte-patch the Codex desktop model-picker whitelist filter inside app.asar.

The desktop renderer hides every model that is not on a remote allowlist when the
remote flag `use_hidden_models` is on (openai/codex#19694). That strips models which
come from a local model_catalog_json even though app-server returns them. The filter
has this shape:

    <useHiddenModels> && <authMethod> !== `amazonBedrock` ? <allowlist>.has(<m>.model) : !<m>.hidden

This script flips the `!==` to `===` (one byte per site, length-preserving), so for
every non-Bedrock login the list falls through to "show all non-hidden models".
Sites are located by shape rather than by minified names or offsets, so the script
keeps working across builds unless the code shape itself changes.

Usage (stdlib only, run with `python -I`):
    picker_patch.py status  --file <app.asar> [--json <result.json>]
    picker_patch.py apply   --file <app.asar> [--json <result.json>]
    picker_patch.py restore --file <app.asar> [--json <result.json>]

apply/restore need write permission on the file: use them on a writable copy.
Exit codes: 0 ok, 2 no filter site found (build fixed or restructured), 3 write error.
"""
import argparse
import json
import os
import re
import sys

SITE = re.compile(
    rb"(?P<flag>[A-Za-z_$][\w$]*)!==?(?P<q>[`'\"])amazonBedrock(?P=q)\?"
    rb"(?P<allow>[A-Za-z_$][\w$.]*)\.has\((?P<model>[A-Za-z_$][\w$]*)\.model\):!(?P=model)\.hidden\)"
)
# the same shape after patching: `!==` became `===`
SITE_PATCHED = re.compile(
    rb"(?P<flag>[A-Za-z_$][\w$]*)===(?P<q>[`'\"])amazonBedrock(?P=q)\?"
    rb"(?P<allow>[A-Za-z_$][\w$.]*)\.has\((?P<model>[A-Za-z_$][\w$]*)\.model\):!(?P=model)\.hidden\)"
)


def scan(data):
    """Return (sites, note). Each site: offset of the comparison's first byte and its state.

    The regexes are only run in a small window around each `amazonBedrock` literal:
    running them over the whole 200+ MB bundle directly takes minutes because of
    backtracking, while the literal occurs fewer than a hundred times.
    """
    sites = []
    key = b"amazonBedrock"
    window = 200
    pos = data.find(key)
    while pos != -1:
        start = max(0, pos - window)
        chunk = data[start:pos + window]
        key_at = pos - start
        for state, pattern in (("original", SITE), ("patched", SITE_PATCHED)):
            for m in pattern.finditer(chunk):
                if not (m.start() < key_at < m.end()):
                    continue  # a neighbouring occurrence inside the same window, not this one
                sites.append({"state": state, "offset": start + m.start("flag") + len(m.group("flag")),
                              "flag": m.group("flag").decode(), "allowlist": m.group("allow").decode(),
                              "model": m.group("model").decode(),
                              "context": _context(data, start + m.start())})
        pos = data.find(key, pos + 1)
    sites.sort(key=lambda s: s["offset"])
    note = None
    if not sites:
        has_flag_key = b"use_hidden_models" in data
        note = ("no whitelist filter site found; the build may have fixed the picker upstream"
                if not has_flag_key else
                "no whitelist filter site found although `use_hidden_models` is still present; "
                "the filter changed shape, analyze the bundle (see references/how-the-filter-works.md)")
    return sites, note


def _context(data, start, before=70, after=110):
    return data[max(0, start - before):start + after].decode("utf-8", "replace")


def flip(path, sites, target_state):
    """Rewrite the comparison byte of every site that is not already in target_state."""
    wanted = b"=" if target_state == "patched" else b"!"
    pending = [s for s in sites if s["state"] != target_state]
    if not pending:
        return pending, None
    try:
        with open(path, "r+b") as f:
            for s in pending:
                f.seek(s["offset"])
                f.write(wanted)
            f.flush()
            os.fsync(f.fileno())
    except OSError as e:
        return pending, repr(e)
    return pending, None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=("status", "apply", "restore"))
    ap.add_argument("--file", required=True, help="path to app.asar (or a writable copy of it)")
    ap.add_argument("--json", help="also write the result to this JSON file")
    args = ap.parse_args()

    with open(args.file, "rb") as f:
        data = f.read()
    sites, note = scan(data)
    result = {"mode": args.mode, "file": args.file, "sites": sites, "note": note, "ok": True}

    if args.mode != "status" and sites:
        result["changed"], result["error"] = flip(args.file, sites, "patched" if args.mode == "apply" else "original")
        with open(args.file, "rb") as f:
            sites, note = scan(f.read())
        wanted = "patched" if args.mode == "apply" else "original"
        result.update(sites=sites, ok=all(s["state"] == wanted for s in sites) and not result.get("error"))
    elif args.mode != "status":
        result["ok"] = False
    if not sites:
        result["ok"] = False

    states = sorted({s["state"] for s in sites})
    result["summary"] = (f"{len(sites)} site(s), state: {', '.join(states)}" if sites else "no site found")
    if args.json:
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump(result, f, indent=2, ensure_ascii=False)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    if args.file and not sites:
        return 2
    if args.mode != "status" and not result["ok"]:
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
