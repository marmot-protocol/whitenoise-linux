"""Record or restore nanosecond mtimes around a Boat snapshot.

Usage: ci-mtimes.py record LIST DIR... | restore LIST
"""
import os
import sys


def files(directory):
    # The rootless container maps some IDs away from this user. Those files
    # keep the snapshot's own times.
    for entry in os.scandir(directory):
        yield entry
        if entry.is_dir(follow_symlinks=False) and os.access(entry.path, os.R_OK | os.X_OK):
            yield from files(entry.path)


mode, listing, *roots = sys.argv[1:]
if mode == "record":
    with open(listing, "wb") as out:
        for root in roots:
            for entry in files(root):
                mtime = entry.stat(follow_symlinks=False).st_mtime_ns
                out.write(b"%d %s\0" % (mtime, os.fsencode(entry.path)))
elif mode == "restore":
    with open(listing, "rb") as saved:
        entries = saved.read().split(b"\0")[:-1]
    changed = skipped = 0
    for entry in entries:
        mtime, path = entry.split(b" ", 1)
        try:
            if os.lstat(path).st_mtime_ns != int(mtime):
                os.utime(path, ns=(int(mtime), int(mtime)), follow_symlinks=False)
                changed += 1
        except (FileNotFoundError, PermissionError):
            skipped += 1
    print(f"Restored {changed} of {len(entries)} mtimes, skipped {skipped}")
else:
    sys.exit(__doc__)
