#!/usr/bin/env python3
"""Offline tests for phase8_backup.sh (SystemBuild Phase 8, task P8-C2).

The real script is run as a subprocess against a fake tree in a temp dir:
no root, no network, no real /data, /etc, /var/backups, media-vm or Mac.

  * BACKUP_HOST_ROOT (TEST-ONLY hook in phase8_backup.sh) redirects the host
    source paths (/etc/*, /opt/*, /var/lib/*) into the temp tree and skips the
    root check / root:root chown.
  * `ssh` and `scp` are PATH shims (tests/… generated in the temp dir) that run
    locally. Commands for the VM are executed with /data and /tmp rewritten into
    the temp tree and `sudo` removed; commands for the Mac are routed to a temp
    directory standing in for the site user's Mac Documents directory (the
    path is env-derived, FAKE_MAC_REAL). MAC_FAIL=1 makes the Mac
    refuse every connection.
  * GNUPGHOME, HOME, TMPDIR, BACKUP_DEST, the passphrase file, REPO_DIR and the
    flock file all live in the temp dir.

Retention note: phase8_backup.sh prunes by age (RETENTION_DAYS, default 28),
not by count. The retention test therefore expects the archives inside the
28-day window to survive and older ones to go, and that pruning happens only
after the new archive has been verified.

Run:  python3 tests/test_phase8_backup.py
"""
import contextlib
import fcntl
import glob
import hashlib
import io
import os
import re
import secrets
import shutil
import sqlite3
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
SCRIPT = os.path.join(ROOT, "phase8_backup.sh")
DAY = 86400
# Site values (M2 batch B2): no real LAN value or user name lives here. The
# VM target is env-derived with loopback/neutral defaults; the Mac stands in
# at the fake host mac.test. /etc/systembuild/site.env is never read.
SITE_USER = os.environ.get("SITE_USER", "testuser")
VM_IP = os.environ.get("VM_IP", "127.0.0.1")
VM_HOST = "%s@%s" % (SITE_USER, VM_IP)
MAC_HOST = "%s@mac.test" % SITE_USER
MAC_DIR_REAL = "/Users/%s/Documents" % SITE_USER

SHIM_SRC = r'''#!__EXE__
# TEST-ONLY ssh/scp shim: routes media-vm and the Mac into a temp tree.
import os, re, shutil, subprocess, sys

FAKE = os.environ["FAKE_ROOT"]
VM = os.environ["FAKE_VM_HOST"]
MAC = os.environ["FAKE_MAC_HOST"]
MAC_DIR = os.environ["FAKE_MAC_DIR"]
MAC_REAL = os.environ["FAKE_MAC_REAL"]
name = os.path.basename(sys.argv[0])
args = sys.argv[1:]
with open(os.environ["FAKE_LOG"], "a") as fh:
    fh.write(name + " " + " ".join(args) + "\n")


def rewrite(s):
    s = re.sub(r"\bsudo ", "", s)
    s = s.replace(FAKE, "\x01")
    s = re.sub(r"(?<![\w.\x01])/(data|tmp)\b", lambda m: FAKE + "/" + m.group(1), s)
    # The media-vm filesystem ROOT is FAKE_ROOT in the fake tree. The VM-side
    # unit state (etc/media-research.env, var/lib/media-rename,
    # var/lib/media-research) is collected with `tar -C / <members>`, so
    # remapping that root is what makes those members resolve inside the fake
    # tree (and keeps the archive member names relative, exactly as on the
    # real VM).
    s = re.sub(r"(?<![\w.\x01])(-C )/(?=\s|$)", lambda m: m.group(1) + "\x01/", s)
    return s.replace("\x01", FAKE)


def split_opts(a):
    i = 0
    while i < len(a) and a[i].startswith("-"):
        i += 2 if a[i] in ("-i", "-o", "-P", "-F") else 1
    return a[i:]


def refuse():
    sys.stderr.write("ssh: connect to host mac.test port 22: Connection refused\n")
    sys.exit(255)


rest = split_opts(args)
if name == "ssh":
    host, cmd = rest[0], rest[1:]
    if host == VM:
        text = rewrite(" ".join(cmd))
        if "python3 -" in text:
            data = rewrite(sys.stdin.buffer.read().decode()).encode()
            sys.exit(subprocess.run(["bash", "-c", text], input=data).returncode)
        # Real ssh drains and forwards local stdin to the remote command even
        # when that command ignores it; consume stdin here too so the harness
        # reproduces the "ssh ate the DB list" bug it guards against.
        data = sys.stdin.buffer.read()
        sys.exit(subprocess.run(["bash", "-c", text], input=data).returncode)
    if host == MAC:
        if os.environ.get("MAC_FAIL") == "1":
            refuse()
        text = " ".join(cmd).replace(MAC_REAL, MAC_DIR)
        sys.exit(subprocess.run(["bash", "-c", text]).returncode)
    sys.stderr.write("fake ssh: unexpected host %s\n" % host)
    sys.exit(255)
else:
    *srcs, dest = rest
    if dest.split(":", 1)[0] != MAC or os.environ.get("MAC_FAIL") == "1":
        refuse()
    for s in srcs:
        shutil.copy(s, os.path.join(MAC_DIR, os.path.basename(s)))
    sys.exit(0)
'''


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(text)


class Phase8BackupTests(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="p8test-")
        self.home = os.path.join(self.tmp, "home")
        self.tmpd = os.path.join(self.tmp, "tmp")
        self.dest = os.path.join(self.tmp, "dest")
        self.host = os.path.join(self.tmp, "host")
        self.fake = os.path.join(self.tmp, "fake")
        self.fake_mac = os.path.join(self.fake, "mac")
        self.repo = os.path.join(self.tmp, "repo")
        self.lock = os.path.join(self.tmp, "lock", "backup.lock")
        self.bin = os.path.join(self.tmp, "bin")
        self.gnupg_t = os.path.join(self.tmp, "gnupg-test")
        self.pass_file = os.path.join(self.tmp, "backup.passphrase")
        self.shim_log = os.path.join(self.tmp, "shim.log")
        self.key = os.path.join(self.tmp, "deploy_key")
        self.known = os.path.join(self.tmp, "known_hosts")
        for d in (self.home, self.tmpd, self.fake, self.fake_mac, self.host,
                  self.bin, self.repo, os.path.dirname(self.lock)):
            os.makedirs(d, exist_ok=True)
        os.makedirs(self.gnupg_t, mode=0o700)
        os.chmod(self.gnupg_t, 0o700)
        self.conns = []

        self.passphrase = "PASS-" + secrets.token_hex(24)
        write(self.pass_file, self.passphrase + "\n")
        os.chmod(self.pass_file, 0o600)
        self.vm_secret = "VMSECRET-" + secrets.token_hex(16)
        self.host_secret = "HOSTSECRET-" + secrets.token_hex(16)

        for name in ("ssh", "scp"):
            p = os.path.join(self.bin, name)
            write(p, SHIM_SRC.replace("__EXE__", sys.executable))
            os.chmod(p, 0o755)

        self.make_repo()
        self.make_fake_tree()

    def tearDown(self):
        for c in self.conns:
            with contextlib.suppress(Exception):
                c.close()
        with contextlib.suppress(Exception):
            subprocess.run(["gpgconf", "--homedir", self.gnupg_t, "--kill", "all"],
                           capture_output=True, timeout=20)
        shutil.rmtree(self.tmp, ignore_errors=True)

    # ------------------------------------------------------------ fixtures
    def make_repo(self):
        subprocess.run(["git", "-C", self.repo, "init", "-q"], check=True)
        write(os.path.join(self.repo, "README.md"), "fake repo\n")
        subprocess.run(["git", "-C", self.repo, "add", "README.md"], check=True)
        subprocess.run(["git", "-C", self.repo, "-c", "user.name=t",
                        "-c", "user.email=t@example.invalid",
                        "commit", "-qm", "init"], check=True)

    def make_db(self, path, rows, wal):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        conn = sqlite3.connect(path)
        if wal:
            conn.execute("PRAGMA journal_mode=WAL")
            # Keep committed rows in the -wal file: a plain cp of the main file
            # would lose them, a SQLite backup must not.
            conn.execute("PRAGMA wal_autocheckpoint=0")
        conn.execute("CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY, name TEXT)")
        conn.executemany("INSERT INTO items (name) VALUES (?)",
                         [("row-%d" % i,) for i in range(rows)])
        conn.commit()
        self.conns.append(conn)   # stays open: the -wal must not be checkpointed away

    def make_fake_tree(self):
        cfg = os.path.join(self.fake, "data", "config")
        write(os.path.join(cfg, "jellyfin", "config", "api.key"), self.vm_secret + "\n")
        write(os.path.join(cfg, "jellyfin", "config", "system.xml"), "<config/>\n")
        write(os.path.join(cfg, "jellyfin", "cache", "blob.bin"), "CACHE-PAYLOAD\n")
        write(os.path.join(cfg, "jellyfin", "transcodes", "seg0.ts"), "TRANSCODE-PAYLOAD\n")
        write(os.path.join(cfg, "jellyfin", "logs", "server.log"), "LOG-PAYLOAD\n")
        write(os.path.join(cfg, "cache", "top.bin"), "TOP-CACHE-PAYLOAD\n")
        self.make_db(os.path.join(cfg, "jellyfin", "data", "jellyfin.db"), rows=3, wal=True)
        self.make_db(os.path.join(cfg, "jellyfin", "cache", "cache.db"), rows=1, wal=False)
        # Second/third VM service DBs: the safe-copy loop must handle every
        # entry in vm_dbs.list, not just the first one (regression: ssh used to
        # consume the remaining list lines as its stdin).
        self.make_db(os.path.join(cfg, "radarr", "radarr.db"), rows=4, wal=False)
        self.make_db(os.path.join(cfg, "sonarr", "sonarr.db"), rows=5, wal=False)
        os.makedirs(os.path.join(self.fake, "tmp"), exist_ok=True)

        # VM-side unit state. These live INSIDE media-vm (not on the host):
        # the research unit's env file and the two unit state directories.
        # The fake tree models the media-vm filesystem root as FAKE_ROOT, so
        # the paths the collector tars with `tar -C /` resolve here.
        self.vm_state_secret = "RESEARCHSECRET-" + secrets.token_hex(16)
        write(os.path.join(self.fake, "etc", "media-research.env"),
              "RESEARCH_SECRET=" + self.vm_state_secret + "\n")
        write(os.path.join(self.fake, "var", "lib", "media-rename", "done.list"),
              "Movie A (2020)\n")
        write(os.path.join(self.fake, "var", "lib", "media-research", "state.json"),
              '{"1": "Movie A (2020)"}\n')

        write(os.path.join(self.host, "etc", "media-vm", "deploy_ed25519"),
              self.host_secret + "\n")
        write(os.path.join(self.host, "opt", "media-assistant", "app.py"), "print('ok')\n")
        write(os.path.join(self.host, "opt", "media-assistant", ".env"),
              "API_KEY=" + self.host_secret + "\n")
        self.make_db(os.path.join(self.host, "var", "lib", "media-assistant", "requests.db"),
                     rows=2, wal=False)

    # ------------------------------------------------------------- runners
    def env(self, mac_fail=False):
        return {
            "PATH": self.bin + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": self.home,
            "TMPDIR": self.tmpd,
            "LANG": "C.UTF-8",
            "BACKUP_DEST": self.dest,
            "BACKUP_PASSPHRASE_FILE": self.pass_file,
            "BACKUP_HOST_ROOT": self.host,
            "BACKUP_LOCK_FILE": self.lock,
            "REPO_DIR": self.repo,
            "VM_IP": VM_IP,
            "VM_SSH_USER": SITE_USER,
            "SSH_KEY": self.key,
            "SSH_KNOWN_HOSTS": self.known,
            "BACKUP_MAC": MAC_HOST,
            "BACKUP_MAC_DIR": MAC_DIR_REAL,
            "BACKUP_MAC_TIMEOUT": "5",
            "RETENTION_DAYS": "28",
            # Point the optional site-config layer at a nonexistent file so a
            # real /etc/systembuild/site.env never overrides the test's
            # VM_IP / VM_SSH_USER (fake ssh would see the wrong target).
            "SITE_ENV": os.path.join(self.tmpd, "no-site.env"),
            "FAKE_ROOT": self.fake,
            "FAKE_VM_HOST": VM_HOST,
            "FAKE_MAC_HOST": MAC_HOST,
            "FAKE_MAC_REAL": MAC_DIR_REAL,
            "FAKE_MAC_DIR": self.fake_mac,
            "FAKE_LOG": self.shim_log,
            "MAC_FAIL": "1" if mac_fail else "0",
        }

    def run_script(self, *args, mac_fail=False):
        return subprocess.run(["bash", SCRIPT, *args], env=self.env(mac_fail),
                              stdin=subprocess.DEVNULL, capture_output=True,
                              text=True, timeout=300, cwd=self.tmp)

    def apply(self, mac_fail=False):
        return self.run_script("--apply", mac_fail=mac_fail)

    def archives(self):
        return sorted(glob.glob(os.path.join(self.dest, "*-systembuild.tar.gz.gpg")))

    def archive(self):
        found = self.archives()
        self.assertEqual(len(found), 1, "expected exactly one archive in %s" % self.dest)
        return found[0]

    def decrypt(self, archive):
        env = dict(os.environ, GNUPGHOME=self.gnupg_t)
        p = subprocess.run(["gpg", "--batch", "--yes", "--pinentry-mode", "loopback",
                            "--passphrase-file", self.pass_file, "-d", archive],
                           env=env, capture_output=True, check=True)
        return p.stdout

    def members(self, archive):
        with tarfile.open(fileobj=io.BytesIO(self.decrypt(archive)), mode="r:gz") as t:
            return t.getnames()

    def extract(self, archive):
        out = tempfile.mkdtemp(dir=self.tmp)
        subprocess.run(["tar", "-xzf", "-", "-C", out], input=self.decrypt(archive),
                       check=True, capture_output=True)
        return out

    @staticmethod
    def db_integrity(path):
        with contextlib.closing(sqlite3.connect(path)) as c:
            return c.execute("PRAGMA integrity_check").fetchone()[0]

    @staticmethod
    def db_rows(path):
        with contextlib.closing(sqlite3.connect(path)) as c:
            return c.execute("SELECT COUNT(*) FROM items").fetchone()[0]

    @staticmethod
    def rewrite_sha(archive):
        base = os.path.basename(archive)
        with open(archive, "rb") as fh:
            digest = hashlib.sha256(fh.read()).hexdigest()
        write(archive + ".sha256", "%s  %s\n" % (digest, base))

    # --------------------------------------------------------------- tests
    def test_plan_is_read_only(self):
        p = self.run_script("--plan")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("plan done — no changes made", p.stdout + p.stderr)
        self.assertFalse(os.path.exists(self.dest), "--plan must not create the destination")
        self.assertFalse(os.path.exists(self.shim_log), "--plan must not contact the VM or Mac")

    def test_sqlite_safe_copy_keeps_wal_rows_and_passes_integrity(self):
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("safe-copied VM DB: config/jellyfin/data/jellyfin.db", p.stdout)
        # Regression: every VM DB in the list must be safe-copied. The old bug
        # had ssh consume the remaining lines of vm_dbs.list as stdin, so the
        # loop stopped after the first DB (only jellyfin.db was collected).
        for rel, rows in (("config/jellyfin/data/jellyfin.db", 3),
                          ("config/radarr/radarr.db", 4),
                          ("config/sonarr/sonarr.db", 5)):
            self.assertIn("safe-copied VM DB: %s" % rel, p.stdout,
                          "every listed VM DB must be safe-copied, not just the first")
        out = self.extract(self.archive())
        for rel, rows in (("config/jellyfin/data/jellyfin.db", 3),
                          ("config/radarr/radarr.db", 4),
                          ("config/sonarr/sonarr.db", 5)):
            db = os.path.join(out, *rel.split("/"))
            self.assertEqual(self.db_integrity(db), "ok", rel)
            self.assertEqual(self.db_rows(db), rows,
                             "%s: safe-copied rows missing" % rel)
        vm_db = os.path.join(out, "config", "jellyfin", "data", "jellyfin.db")
        self.assertEqual(self.db_rows(vm_db), 3,
                         "rows that exist only in the -wal file must survive (SQLite backup, not cp)")
        host_db = os.path.join(out, "var", "lib", "media-assistant", "requests.db")
        self.assertEqual(self.db_integrity(host_db), "ok")
        self.assertEqual(self.db_rows(host_db), 2)

    def test_cache_and_transcode_dirs_never_archived(self):
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        members = self.members(self.archive())
        leaked = [m for m in members
                  if m.startswith("config/")
                  and re.search(r"(^|/)(cache|Cache|transcodes|logs|log|Logs)(/|$)", m)]
        self.assertEqual(leaked, [], "cache/transcode/log content leaked into the archive")
        self.assertIn("config/jellyfin/config/api.key", members, "positive control: config kept")
        self.assertIn("config/jellyfin/data/jellyfin.db", members)

    def test_retention_prunes_only_old_archives_after_new_one_verifies(self):
        os.makedirs(self.dest, mode=0o700)
        now = time.time()
        ages = [1, 8, 15, 22, 29, 36]
        for age in ages:
            name = time.strftime("%Y-%m-%d", time.gmtime(now - age * DAY)) + "-systembuild.tar.gz.gpg"
            path = os.path.join(self.dest, name)
            write(path, "old-archive-%d\n" % age)
            write(path + ".sha256", "x  %s\n" % name)
            os.utime(path, (now - age * DAY, now - age * DAY))
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        def name_for(age):
            return time.strftime("%Y-%m-%d", time.gmtime(now - age * DAY)) + "-systembuild.tar.gz.gpg"
        for age in (1, 8, 15, 22):
            self.assertTrue(os.path.exists(os.path.join(self.dest, name_for(age))),
                            "archive aged %d days must survive" % age)
        for age in (29, 36):
            self.assertFalse(os.path.exists(os.path.join(self.dest, name_for(age))),
                             "archive aged %d days should be pruned" % age)
            self.assertFalse(os.path.exists(os.path.join(self.dest, name_for(age) + ".sha256")))
        self.assertEqual(len(self.archives()), 5, "4 kept + the new archive")
        out = p.stdout
        self.assertIn("retention: removed", out)
        self.assertLess(out.index("verifying the new archive"), out.index("retention: removed"),
                        "pruning must happen only after the new archive verifies")
        new = os.path.join(self.dest, time.strftime("%Y-%m-%d", time.gmtime()) + "-systembuild.tar.gz.gpg")
        self.assertEqual(self.run_script("--verify", new).returncode, 0)

    def test_flipped_byte_fails_verify(self):
        self.assertEqual(self.apply().returncode, 0)
        arch = self.archive()
        self.assertEqual(self.run_script("--verify", arch).returncode, 0, "positive control")
        with open(arch, "r+b") as fh:
            size = fh.seek(0, os.SEEK_END)
            fh.seek(size // 2)
            byte = fh.read(1)
            fh.seek(size // 2)
            fh.write(bytes([byte[0] ^ 0xFF]))
        p = self.run_script("--verify", arch)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("sha256 mismatch", p.stdout + p.stderr)

    def test_corrupt_checksum_file_fails_verify(self):
        self.assertEqual(self.apply().returncode, 0)
        arch = self.archive()
        write(arch + ".sha256", "0" * 64 + "  " + os.path.basename(arch) + "\n")
        p = self.run_script("--verify", arch)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("sha256 mismatch", p.stdout + p.stderr)

    def test_restore_check_positive_control(self):
        self.assertEqual(self.apply().returncode, 0)
        p = self.run_script("--restore-check", self.archive())
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("restore drill PASSED", p.stdout)

    def test_restore_check_rejects_truncated_archive(self):
        self.assertEqual(self.apply().returncode, 0)
        arch = self.archive()
        with open(arch, "rb") as fh:
            data = fh.read()
        with open(arch, "wb") as fh:
            fh.write(data[: len(data) // 2])
        self.rewrite_sha(arch)   # checksum now matches: the damage must be caught deeper
        p = self.run_script("--restore-check", arch)
        self.assertNotEqual(p.returncode, 0, "truncated archive must not pass restore-check")
        self.assertGreater(p.returncode, 0, "must exit by status, not a signal")
        self.assertNotIn("restore drill PASSED", p.stdout)
        self.assertNotIn("Traceback", p.stdout + p.stderr)

    def test_mac_failure_is_nonzero_and_local_archive_still_verifies(self):
        p = self.apply(mac_fail=True)
        self.assertNotEqual(p.returncode, 0, "Mac failure must be a backup failure")
        self.assertIn("Mac copy failed", p.stdout + p.stderr)
        self.assertEqual(len(self.archives()), 1, "local archive must still exist")
        arch = self.archive()
        self.assertEqual(self.run_script("--verify", arch).returncode, 0)
        self.assertEqual(os.listdir(self.fake_mac), [], "nothing may reach the Mac")

    def test_archive_and_manifest_modes_and_no_secret_values(self):
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        arch = self.archive()
        self.assertEqual(stat.S_IMODE(os.stat(arch).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(arch + ".sha256").st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(self.dest).st_mode), 0o700)
        out = self.extract(arch)
        with open(os.path.join(out, "manifest.txt")) as fh:
            manifest = fh.read()
        self.assertIn("config/jellyfin/data/jellyfin.db", manifest)
        self.assertIn("policy: config + secrets only", manifest)
        for secret in (self.vm_secret, self.host_secret, self.passphrase):
            self.assertNotIn(secret, manifest)
            self.assertNotIn(secret, p.stdout + p.stderr)

    def test_vm_state_and_research_env_archived_from_media_vm(self):
        # The rename/research unit state and /etc/media-research.env live
        # INSIDE media-vm, not on the host. They must be pulled over SSH and
        # archived under vm-state/, and the host collector must no longer
        # report them as "source absent".
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        out = self.extract(self.archive())

        for rel in ("vm-state/etc/media-research.env",
                    "vm-state/var/lib/media-rename/done.list",
                    "vm-state/var/lib/media-research/state.json"):
            self.assertTrue(os.path.exists(os.path.join(out, *rel.split("/"))),
                            "%s missing from the archive" % rel)

        # The host collector must not claim these VM-side paths are missing.
        log = p.stdout + p.stderr
        absent = [ln for ln in log.splitlines() if "source absent" in ln]
        for ln in absent:
            self.assertNotIn("media-rename", ln,
                             "the host collector must not look for media-rename: %s" % ln)
            self.assertNotIn("media-research", ln,
                             "the host collector must not look for media-research: %s" % ln)
        self.assertNotIn("source absent, recorded as missing: /var/lib/media-rename", log)
        self.assertNotIn("source absent, recorded as missing: /var/lib/media-research", log)

        # The manifest must list them (paths + sha256, never secret values).
        with open(os.path.join(out, "manifest.txt")) as fh:
            manifest = fh.read()
        for rel in ("vm-state/etc/media-research.env",
                    "vm-state/var/lib/media-rename/done.list",
                    "vm-state/var/lib/media-research/state.json"):
            self.assertIn(rel, manifest, "%s missing from the manifest" % rel)
        self.assertNotIn(self.vm_state_secret, manifest,
                         "the manifest must never carry secret values")

        # The unit state really came from the VM side.
        with open(os.path.join(out, "vm-state", "etc", "media-research.env")) as fh:
            self.assertIn("RESEARCH_SECRET=", fh.read())

    def test_vm_state_absent_on_vm_is_not_a_backup_failure(self):
        # Fail-open rule: GNU tar with --ignore-failed-read exits 0 and only
        # warns on stderr for an absent member. A unit that has not written
        # its state yet must NOT fail the backup — vm-state/ is simply empty.
        shutil.rmtree(os.path.join(self.fake, "var", "lib", "media-rename"))
        shutil.rmtree(os.path.join(self.fake, "var", "lib", "media-research"))
        os.remove(os.path.join(self.fake, "etc", "media-research.env"))
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("collected vm-state: 0 files", p.stdout)
        out = self.extract(self.archive())
        self.assertTrue(os.path.isdir(os.path.join(out, "vm-state")))
        self.assertEqual(os.listdir(os.path.join(out, "vm-state")), [])
        # The host collector must still not look for those paths.
        log = p.stdout + p.stderr
        for ln in log.splitlines():
            if "source absent" in ln:
                self.assertNotIn("media-rename", ln)
                self.assertNotIn("media-research", ln)

    def test_concurrent_run_refused_by_flock(self):
        fh = open(self.lock, "w")
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            p = self.apply()
        finally:
            fh.close()
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("another backup run holds", p.stdout + p.stderr)
        self.assertEqual(self.archives(), [], "a refused run must not write an archive")

    def test_repo_bundle_collected_and_script_uses_safe_directory(self):
        # The --apply run under the TEST HOOK executes as the invoking user, so
        # this only exercises the plumbing, not real root-vs-user ownership;
        # the safe.directory flag is a no-op there. This assertion pins the
        # flag itself (mutation-proof: removing it from the source must fail).
        with open(SCRIPT) as fh:
            src = fh.read()
        self.assertIn("-c safe.directory=", src,
                      "phase8_backup.sh must pass -c safe.directory to git "
                      "(root runs against a user-owned repo)")
        p = self.apply()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        out = self.extract(self.archive())
        bundle = os.path.join(out, "repo", "systembuild-repo.bundle")
        self.assertTrue(os.path.exists(bundle), "repo bundle missing from archive")
        # cwd=self.repo + safe.directory=*: run as root, a verify from the
        # user-owned project repo would hit "dubious ownership" and leak into
        # this assertion. The scratch repo is owned by whoever runs the suite.
        v = subprocess.run(["git", "-c", "safe.directory=*", "bundle", "verify", bundle],
                           cwd=self.repo, capture_output=True, text=True)
        self.assertEqual(v.returncode, 0, v.stderr)
        # The create failure path must surface git's stderr, not hide it.
        self.assertNotIn("git bundle create failed", p.stdout + p.stderr)


# ----------------------------------------------------------------------------
if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    fails = len(result.failures) + len(result.errors)
    print("VERIFY_FAILS=%d" % fails)
    sys.exit(1 if fails else 0)
