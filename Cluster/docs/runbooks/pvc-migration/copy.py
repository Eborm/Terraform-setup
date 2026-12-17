"""Copy everything from one volume to an empty one and verify the result.

Environment:
  SQLITE_FILES  comma-separated SQLite files, relative to the volume root, that
                must exist and pass PRAGMA integrity_check (may be empty)
  FORCE         "true" ERASES the target before copying; with anything else the
                script refuses to run when the target is not empty
"""

import hashlib
import os
import shutil
import sqlite3
import stat
import sys

SRC = os.environ.get("SRC", "/old")
DST = os.environ.get("DST", "/new")
SQLITE_FILES = [
    os.path.normpath(f.strip())
    for f in os.environ.get("SQLITE_FILES", "").split(",")
    if f.strip()
]
FORCE = os.environ.get("FORCE", "") == "true"


def fail(message):
    sys.exit(f"FAILED: {message}")


def walk_error(error):
    fail(f"cannot read the source: {error}")


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def is_sqlite(path):
    with open(path, "rb") as f:
        return f.read(16) == b"SQLite format 3\x00"


def copy_attributes(src, dst):
    # Mode and times. New files belong to the UID/GID this Job runs as.
    st = os.stat(src)
    os.chmod(dst, stat.S_IMODE(st.st_mode))
    os.utime(dst, ns=(st.st_atime_ns, st.st_mtime_ns))


# Inspect the source before touching the target.
dirs, files, links = [], [], []
for root, dirnames, filenames in os.walk(SRC, onerror=walk_error):
    if root == SRC and "lost+found" in dirnames:
        dirnames.remove("lost+found")
    for name in dirnames + filenames:
        full = os.path.join(root, name)
        rel = os.path.relpath(full, SRC)
        mode = os.lstat(full).st_mode
        if stat.S_ISLNK(mode):
            links.append(rel)
        elif stat.S_ISDIR(mode):
            dirs.append(rel)
        elif stat.S_ISREG(mode):
            files.append(rel)
        else:
            fail(f"not a file, directory or symlink: {rel}")

if not files:
    fail("the source has no files")

databases = [f for f in files if is_sqlite(os.path.join(SRC, f))]
for f in SQLITE_FILES:
    if f not in databases:
        fail(f"missing on the source, or not a SQLite database: {f}")
for f in databases:
    for suffix in ("-journal", "-wal"):
        path = os.path.join(SRC, f + suffix)
        if os.path.exists(path) and os.path.getsize(path) > 0:
            fail(f"{f}{suffix} exists: the app did not close the database cleanly")

# The guard. Only ext4's own lost+found may exist, and it must be empty.
present = []
for name in os.listdir(DST):
    path = os.path.join(DST, name)
    if name == "lost+found" and not os.path.islink(path) and not os.listdir(path):
        continue
    present.append(name)

if present:
    shown = ", ".join(sorted(present)[:10])
    if not FORCE:
        fail(f"the target is not empty ({len(present)} entries: {shown})")
    print(f"FORCE=true: erasing {len(present)} entries from the target: {shown}")
    for name in present:
        path = os.path.join(DST, name)
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path)
        else:
            os.remove(path)

for d in dirs:
    os.mkdir(os.path.join(DST, d))

total = 0
for f in files:
    src, dst = os.path.join(SRC, f), os.path.join(DST, f)
    before = sha256(src)
    shutil.copyfile(src, dst)
    fd = os.open(dst, os.O_RDONLY)
    os.fsync(fd)
    os.close(fd)
    if not before == sha256(dst) == sha256(src):
        fail(f"checksum differs, is the app still running? {f}")
    copy_attributes(src, dst)
    total += os.path.getsize(dst)

for link in links:
    os.symlink(os.readlink(os.path.join(SRC, link)), os.path.join(DST, link))

# Deepest first: adding files changes the times of a directory.
for d in sorted(dirs, key=lambda p: p.count("/"), reverse=True):
    copy_attributes(os.path.join(SRC, d), os.path.join(DST, d))

print(
    f"copied {len(files)} files, {len(dirs)} directories, {len(links)} symlinks, "
    f"{total} bytes; checksums match"
)

# Every SQLite file that was found, not only the required ones.
for f in databases:
    try:
        con = sqlite3.connect(os.path.join(DST, f))
        result = [row[0] for row in con.execute("PRAGMA integrity_check")]
        con.close()
    except sqlite3.DatabaseError as error:
        fail(f"integrity_check {f}: {error}")
    print(f"integrity_check {f}: {', '.join(result[:5])}")
    if result != ["ok"]:
        fail(f"integrity_check {f}")

os.sync()
print("done")
