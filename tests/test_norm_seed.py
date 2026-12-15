#!/usr/bin/env python3
"""Offline tests for fix 106: the normalizer DEFERS a library file that is
still hardlinked to a seeding torrent copy.

Why (2026-12-15): /data inside media-vm is an ext4 HARDLINK layout. Radarr
and Sonarr import a finished torrent by hardlinking /data/torrents/<...> to
/data/media/<...>, so the library path and the seeding copy are ONE inode with
TWO directory entries and the title costs its size ONCE.

media-normalize remuxes into `.$base.norm.$ext` and then `mv -f` over the
library path. That atomic replace gives the library path a NEW inode, while
the seeding torrent copy keeps the OLD full-size inode — so the title is paid
for TWICE (observed: 36G of seeds duplicating 48G of media).

The owner's decision is DEFER: never rewrite a file that is still shared with
a torrent. Skip it, write no "normalized" state, retry each sweep; when
qBittorrent removes the torrent, nlink drops to 1 and the next sweep
normalizes it. Nothing is deleted automatically.

The helper is EXTRACTED from the shipped MEDNORMEOF heredoc of
phase5_apply.sh and run with bash against a temporary tree, so this suite
cannot pass against a copy that has drifted from the shipped script.
"""
import os
import re
import subprocess
import sys
import tempfile

APPLY = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "phase5_apply.sh")

fails = 0


def check(label, cond, detail=""):
    global fails
    print("  %s  %s %s" % ("PASS" if cond else "FAIL", label, "" if cond else detail))
    if not cond:
        fails += 1


def extract_body(src):
    m = re.search(r"<<'MEDNORMEOF'\n(.*?)\nMEDNORMEOF\n", src, re.S)
    if not m:
        sys.exit("could not extract the MEDNORMEOF heredoc from phase5_apply.sh")
    return m.group(1)


def extract_func(body):
    m = re.search(r"^seed_shared\(\) \{.*?^\}", body, re.S | re.M)
    if not m:
        sys.exit("could not extract seed_shared() from the MEDNORMEOF body")
    return m.group(0)


SRC = open(APPLY, encoding="utf-8").read()
BODY = extract_body(SRC)
FUNC = extract_func(BODY)

# the runner: the shipped helper, verbatim, with the torrent root injected.
RUNNER = ("#!/usr/bin/env bash\n"
          'TORRENTS="${TORRENTS:-/data/torrents}"\n'
          + FUNC + "\n"
          'seed_shared "$1"\n')


def write_file(path, data=b"A" * 4096):
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    with open(path, "wb") as fh:
        fh.write(data)
    return path


def run_seed_shared(runner, target, torrents_root):
    """Run the shipped helper on `target`; return the exit status.

    0  -> the file is shared with a torrent copy (DEFER)
    !0 -> it is not shared (normalize as usual)
    """
    env = dict(os.environ)
    env["TORRENTS"] = torrents_root
    p = subprocess.run(["bash", runner, target], env=env,
                       capture_output=True, text=True)
    return p.returncode


def main():
    tmp = tempfile.mkdtemp(prefix="normseed-")
    runner = os.path.join(tmp, "seed_shared.sh")
    with open(runner, "w", encoding="utf-8") as fh:
        fh.write(RUNNER)

    media = os.path.join(tmp, "media", "movies", "Title (2026)")
    torrents = os.path.join(tmp, "torrents")
    outside = os.path.join(tmp, "outside")
    os.makedirs(media, exist_ok=True)
    os.makedirs(torrents, exist_ok=True)
    os.makedirs(outside, exist_ok=True)

    print("== the shipped helper: shape and defaults ==")
    check("the normalizer pins TORRENTS=/data/torrents by default",
          "TORRENTS=/data/torrents" in BODY,
          "TORRENTS is not defaulted to /data/torrents in the MEDNORMEOF body")
    check("the helper counts the hard links with stat -c %h",
          "stat -c %h" in FUNC, FUNC)
    check("the helper matches by INODE with find -samefile",
          "-samefile" in FUNC, FUNC)
    check("the helper searches the torrent root itself",
          '"$TORRENTS"' in FUNC, FUNC)

    print("== a seeding hardlink under the torrent root: DEFER ==")
    f1 = write_file(os.path.join(media, "Seeded (2026).mkv"))
    os.makedirs(os.path.join(torrents, "Seeded (2026)"), exist_ok=True)
    link1 = os.path.join(torrents, "Seeded (2026)", "Seeded (2026).mkv")
    os.link(f1, link1)
    check("the torrent copy is the SAME inode (a hardlink, not a copy)",
          os.stat(f1).st_ino == os.stat(link1).st_ino)
    check("nlink is 2", os.stat(f1).st_nlink == 2, str(os.stat(f1).st_nlink))
    rc = run_seed_shared(runner, f1, torrents)
    check("a file shared with a seeding torrent is DEFERRED (exit 0)",
          rc == 0, "exit=%s" % rc)

    print("== a hardlink OUTSIDE the torrent root: do NOT defer ==")
    f2 = write_file(os.path.join(media, "Linked (2026).mkv"))
    os.link(f2, os.path.join(outside, "Linked (2026).mkv"))
    check("nlink is 2", os.stat(f2).st_nlink == 2, str(os.stat(f2).st_nlink))
    rc = run_seed_shared(runner, f2, torrents)
    check("a hardlink that is not under the torrent root does NOT defer (exit != 0)",
          rc != 0, "exit=%s" % rc)

    print("== a same-size COPY under the torrent root: do NOT defer ==")
    # 4a: the copy alone (nlink 1) — the size/name of the copy must not
    #     matter, it is a different inode.
    f3 = write_file(os.path.join(media, "Copied (2026).mkv"))
    write_file(os.path.join(torrents, "Copied (2026).mkv"), b"A" * 4096)
    copy3 = os.path.join(torrents, "Copied (2026).mkv")
    check("the torrent-root file is the same SIZE", os.stat(copy3).st_size == os.stat(f3).st_size)
    check("but a DIFFERENT inode (a copy, not a hardlink)",
          os.stat(copy3).st_ino != os.stat(f3).st_ino)
    rc = run_seed_shared(runner, f3, torrents)
    check("a same-size copy under the torrent root does NOT defer (exit != 0)",
          rc != 0, "exit=%s" % rc)

    # 4b: the same, but the library file ALSO has a second hardlink (nlink 2)
    #     so the link-count gate passes and only the -samefile match can save
    #     it. A -size / -name implementation would wrongly defer here.
    f4 = write_file(os.path.join(media, "Both (2026).mkv"))
    os.link(f4, os.path.join(outside, "Both (2026).mkv"))
    write_file(os.path.join(torrents, "Both (2026).mkv"), b"A" * 4096)
    copy4 = os.path.join(torrents, "Both (2026).mkv")
    check("nlink is 2", os.stat(f4).st_nlink == 2, str(os.stat(f4).st_nlink))
    check("the torrent-root file is the same SIZE and NAME",
          os.stat(copy4).st_size == os.stat(f4).st_size
          and os.path.basename(copy4) == os.path.basename(f4))
    check("but a DIFFERENT inode", os.stat(copy4).st_ino != os.stat(f4).st_ino)
    rc = run_seed_shared(runner, f4, torrents)
    check("a same-size, same-name COPY under the torrent root does NOT defer (exit != 0)",
          rc != 0, "exit=%s" % rc)

    print("== a file that is not shared at all: do NOT defer ==")
    f5 = write_file(os.path.join(media, "Alone (2026).mkv"))
    check("nlink is 1", os.stat(f5).st_nlink == 1, str(os.stat(f5).st_nlink))
    rc = run_seed_shared(runner, f5, torrents)
    check("a lone library file does NOT defer (exit != 0)", rc != 0, "exit=%s" % rc)

    print("== a path that does not exist: fail open ==")
    missing = os.path.join(media, "Gone (2026).mkv")
    rc = run_seed_shared(runner, missing, torrents)
    check("a nonexistent path does NOT defer (exit != 0)", rc != 0, "exit=%s" % rc)

    print()
    print("%d failure(s)" % fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
