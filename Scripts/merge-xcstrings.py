#!/usr/bin/env python3
"""Three-way merge of Sources/Localizable.xcstrings, key by key.

Git merges the catalogue as text, and two sides adding strings near each
other always conflict. As JSON it never really does: a key either changed on
one side, both, or neither. Run from inside the codenotch submodule while a
merge of upstream is stopped on conflicts:

    ../Scripts/merge-xcstrings.py upstream/main

The base is the merge base. A key only we changed keeps our version; any
other key takes upstream's; keys only we added are kept, placed after the
key that precedes them in our file. Output keeps upstream's formatting
exactly, so the diff against upstream is only what is ours.
"""
import json
import subprocess
import sys

PATH = "Sources/Localizable.xcstrings"


def blob(ref):
    return json.loads(subprocess.check_output(["git", "show", f"{ref}:{PATH}"], text=True))


def main():
    theirs_ref = sys.argv[1] if len(sys.argv) > 1 else "upstream/main"
    base_ref = subprocess.check_output(["git", "merge-base", "HEAD", theirs_ref], text=True).strip()
    ours, theirs, base = blob("HEAD"), blob(theirs_ref), blob(base_ref)
    raw = subprocess.check_output(["git", "show", f"{theirs_ref}:{PATH}"], text=True)

    def fmt(x):
        return json.dumps(x, ensure_ascii=False, indent=2, separators=(",", ": "))

    tail = "\n" if raw.endswith("\n") else ""
    if fmt(theirs) + tail != raw:
        sys.exit("upstream's catalogue is not in the format this script writes; stop and merge by hand")

    o, t, b = ours["strings"], theirs["strings"], base["strings"]
    merged = {k: (o[k] if k in o and v == b.get(k) and o[k] != b.get(k) else v) for k, v in t.items()}

    keys = list(o)
    added = [k for k in keys if k not in t and k not in b]
    after = {}
    for k in added:
        i, prev = keys.index(k), None
        while i > 0:
            i -= 1
            if keys[i] in merged:
                prev = keys[i]
                break
        after.setdefault(prev, []).append(k)
    final = {k: o[k] for k in after.get(None, [])}
    for k, v in merged.items():
        final[k] = v
        for n in after.get(k, []):
            final[n] = o[n]

    theirs["strings"] = final
    with open(PATH, "w") as f:
        f.write(fmt(theirs) + tail)
    print(f"merged {PATH}: {len(added)} of our own keys kept")


main()
