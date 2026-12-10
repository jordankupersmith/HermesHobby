#!/usr/bin/env bash
#
# phase8_backup.sh — SystemBuild weekly encrypted backup (config + secrets, NOT media).
#
# Modes
#   --plan                     (DEFAULT) print what a run would collect and do.
#                              No writes, no secrets read, no network required.
#   --apply | --run            Collect, manifest, tar+gzip, GPG-encrypt (AES256),
#                              checksum, verify, prune retention, copy to the Mac.
#                              Requires root. Any failure exits non-zero so the
#                              systemd unit (Restart=on-failure, RestartSec=3600,
#                              StartLimitIntervalSec=0) retries hourly.
#   --verify <archive>         sha256 + mode 0600 + decrypt + member list +
#                              required members. No extraction.
#   --restore-check <archive>  --verify, then extract to a private temp dir and
#                              validate: PRAGMA integrity_check on every DB copy,
#                              git bundle verify. Never touches live services.
#   --help
#
# Scope (config + secrets; media under /data/media is deliberately NOT backed up)
#   media-vm : /data/config  (pull over SSH with the deploy key; cache,
#              transcodes and logs excluded; SQLite DBs via safe .backup copies)
#              /etc/media-research.env  /var/lib/media-rename/
#              /var/lib/media-research/   (archived under vm-state/ so it can
#              never collide with the host var/lib/... tree)
#   host     : /etc/media-vm/  /etc/litellm/  /etc/hermes/
#              /opt/media-assistant/  (code + .env)
#              /var/lib/media-assistant/  (requests.db via safe .backup)
#              /var/backups/phase5/
#   repo     : git bundle (--all) of $REPO_DIR   (committed state only)
#
# Archive : <UTC-date>-systembuild.tar.gz.gpg (+ .sha256) in $BACKUP_DEST,
#           dir 0700, archive 0600. Manifest (paths + sha256 + counts, no
#           secret values) lives INSIDE the archive as manifest.txt.
# Retention: archives older than RETENTION_DAYS (default 28) are deleted, but
#           only AFTER the new archive has verified.
# Offsite : copy to $BACKUP_MAC:$BACKUP_MAC_DIR after local verification.
#           A Mac failure is a backup failure (non-zero exit → hourly retry).
#
# Passphrase: $BACKUP_PASSPHRASE_FILE (default /etc/systembuild/backup.passphrase,
#           root:root 0600). Its value is never echoed, never placed on argv
#           (only its PATH reaches gpg via --passphrase-file), never written
#           anywhere by this script. Keep a LastPass copy of the value.
#
# Docs: OPERATIONS.md §9 (backup & restore), phase5_manual_steps.md Phase 8.
#
set -euo pipefail
umask 077

# ------------------------------------------------------------------ defaults
# Optional site-config layer (Phase 8 M2): real operational constants move to
# /etc/systembuild/site.env (root-only). Absent → built-in defaults still work.
# Overridable so tests (tests/test_phase8_backup.py) can point it at a
# nonexistent path — a production site.env must never leak into a test run.
SITE_ENV="${SITE_ENV:-/etc/systembuild/site.env}"
if [ -r "$SITE_ENV" ]; then
    # shellcheck disable=SC1090
    . "$SITE_ENV"
fi

BACKUP_DEST="${BACKUP_DEST:-/var/backups/systembuild}"
PASS_FILE="${BACKUP_PASSPHRASE_FILE:-/etc/systembuild/backup.passphrase}"

# VM_IP / VM_SSH_USER / BACKUP_MAC / BACKUP_MAC_DIR / REPO_DIR default from
# /etc/systembuild/site.env (sourced above; an explicit environment override
# still wins). There is NO hardcoded fallback: without site.env the values are
# empty and do_apply fails closed (do_plan still prints a useful plan).
VM_IP="${VM_IP:-}"
VM_SSH_USER="${VM_SSH_USER:-${SITE_USER:-}}"
SSH_KEY="${SSH_KEY:-/etc/media-vm/deploy_ed25519}"
SSH_KNOWN_HOSTS="${SSH_KNOWN_HOSTS:-/etc/media-vm/known_hosts}"

BACKUP_MAC="${BACKUP_MAC:-${SITE_USER:+${SITE_USER}@}${MAC_HOST:-}}"
BACKUP_MAC_DIR="${BACKUP_MAC_DIR:-${MAC_DIR:-}}"
BACKUP_MAC_TIMEOUT="${BACKUP_MAC_TIMEOUT:-10}"

REPO_DIR="${REPO_DIR:-${SITE_HOME:+${SITE_HOME}/Documents/SystemBuild}}"
RETENTION_DAYS="${RETENTION_DAYS:-28}"

LOCK_FILE="${BACKUP_LOCK_FILE:-/run/lock/systembuild-backup.lock}"

# TEST-ONLY hook (tests/test_phase8_backup.py). Production leaves it unset.
#   BACKUP_HOST_ROOT  non-empty → host source paths are read under this prefix,
#                     root check and root:root ownership are skipped (loud warn).
HOST_ROOT="${BACKUP_HOST_ROOT:-}"

# Archive members that MUST exist for verify/restore-check to pass.
REQUIRED_MEMBERS=(
    "manifest.txt"
    "repo/systembuild-repo.bundle"
    "etc/media-vm"
    "opt/media-assistant"
    "var/lib/media-assistant/requests.db"
    "config/jellyfin"
    "config/jellyfin/data/jellyfin.db"
)

# ------------------------------------------------------------------- helpers
log() { printf '[backup %s] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"; }
err() { printf '[backup %s] FAIL: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >&2; }
die() { err "$*"; exit 1; }

WORK=""
RESTORE_TMP=""
cleanup() {
    if [ -n "$RESTORE_TMP" ]; then rm -rf -- "$RESTORE_TMP" || true; fi
    if [ -n "$WORK" ]; then rm -rf -- "$WORK" || true; fi
}
trap cleanup EXIT

init_work() {
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/systembuild-backup.XXXXXX")"
    mkdir -m 0700 -p "$WORK/gnupg"
    export GNUPGHOME="$WORK/gnupg"
}

require_root() {
    if [ -n "$HOST_ROOT" ]; then
        log "warn: TEST HOOK BACKUP_HOST_ROOT set — root check skipped, reading $HOST_ROOT"
        return 0
    fi
    [ "$(id -u)" -eq 0 ] || die "must run as root (sudo) — reads /etc/media-vm and /var/backups"
}

own_root() {  # paths… — chown root:root, skipped only under the TEST HOOK
    if [ -n "$HOST_ROOT" ]; then return 0; fi
    chown root:root -- "$@"
}

rq() { printf '%q ' "$@"; }   # quote args for the remote shell

SSH_OPTS=(-i "$SSH_KEY"
          -o IdentitiesOnly=yes
          -o UserKnownHostsFile="$SSH_KNOWN_HOSTS"
          -o StrictHostKeyChecking=yes
          -o BatchMode=yes
          -o ConnectTimeout=15)
VM="${VM_SSH_USER}@${VM_IP}"
vm_ssh() { ssh "${SSH_OPTS[@]}" "$VM" "$@"; }

have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- sqlite kit
# Never cp a live database: every *.db / *.sqlite* goes through sqlite3's
# .backup (or the python3 sqlite3 backup API when the CLI is absent), then the
# COPY is integrity-checked before it is trusted.

file_is_sqlite() {  # path -> 0 if the file carries the SQLite magic header
    local m
    m="$(head -c 16 -- "$1" 2>/dev/null | tr -d '\0')" || return 1
    [ "${m#SQLite format 3}" != "$m" ]
}

sqlite_integrity_check() {  # db-copy -> dies unless the copy reports "ok"
    local db="$1" res=""
    if have sqlite3; then
        res="$(sqlite3 "$db" 'PRAGMA integrity_check;')" || die "integrity_check: sqlite3 failed on $db"
    elif have python3; then
        res="$(python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("PRAGMA integrity_check").fetchone()[0])' "$db")" \
            || die "integrity_check: python3 failed on $db"
    else
        die "neither sqlite3 nor python3 available — cannot integrity-check $db"
    fi
    [ "$res" = "ok" ] || die "PRAGMA integrity_check failed on $db: $res"
}

safe_copy_db() {  # src live-db  dst-copy-path
    local src="$1" out="$2"
    if ! file_is_sqlite "$src"; then
        # Not a SQLite file despite the extension: plain copy, no integrity gate.
        log "note: $src does not carry the SQLite header — plain copy"
        cp -p -- "$src" "$out"
        return 0
    fi
    if have sqlite3; then
        sqlite3 "$src" ".backup '$out'" || die "sqlite3 .backup failed: $src"
    elif have python3; then
        python3 - "$src" "$out" <<'PY' || die "python3 sqlite3 backup failed: $src"
import sqlite3, sys
s = sqlite3.connect(sys.argv[1])
d = sqlite3.connect(sys.argv[2])
s.backup(d)
s.close()
d.close()
PY
    else
        die "neither sqlite3 nor python3 available — cannot safely copy $src"
    fi
    chmod 0600 -- "$out"
    sqlite_integrity_check "$out"
}

db_candidate() {  # filename -> 0 when the name looks like a SQLite database
    case "$1" in
        *.db|*.sqlite|*.sqlite3) return 0 ;;
        *) return 1 ;;
    esac
}

# Walk a host tree into the payload: dirs, files, symlinks; DBs via safe_copy_db.
collect_tree() {  # src dst label
    local src="$1" dst="$2" label="$3" p
    if [ ! -e "$src" ]; then
        log "warn: source absent, recorded as missing: $src ($label)"
        return 0
    fi
    mkdir -p -- "$dst"
    while IFS= read -r -d '' d; do
        mkdir -p -- "$dst/$d"
    done < <(cd "$src" && find . -name __pycache__ -prune -o -type d -print0)
    while IFS= read -r -d '' p; do
        if [ -L "$src/$p" ]; then
            cp -P -- "$src/$p" "$dst/$p"
        elif db_candidate "$p"; then
            safe_copy_db "$src/$p" "$dst/$p"
        else
            cp -p -- "$src/$p" "$dst/$p"
        fi
    done < <(cd "$src" && find . -name __pycache__ -prune -o \( -type f -o -type l \) -print0)
    log "collected $label: $(find "$dst" -type f | wc -l) files"
}

# --------------------------------------------------------------- passphrase
check_pass_file() {  # strict=1 for --apply (root:root 0600 enforced)
    local strict="${1:-0}" mode owner
    [ -f "$PASS_FILE" ] || die "passphrase file missing: $PASS_FILE (see --help for placement)"
    [ -s "$PASS_FILE" ] || die "passphrase file is empty: $PASS_FILE"
    if [ "$(id -u)" -eq 0 ]; then
        mode="$(stat -c '%a' "$PASS_FILE")"
        owner="$(stat -c '%U:%G' "$PASS_FILE")"
        if [ "$strict" = "1" ]; then
            [ "$mode" = "600" ] || die "passphrase file mode is $mode, want 600 (root:root) — fix with: chmod 600 $PASS_FILE"
            [ "$owner" = "root:root" ] || die "passphrase file owner is $owner, want root:root"
        else
            [ "$mode" = "600" ] || log "warn: passphrase file mode is $mode (expected 600)"
        fi
    fi
    [ -r "$PASS_FILE" ] || die "passphrase file not readable by uid $(id -u): $PASS_FILE"
}

gpg_encrypt() {  # in out
    gpg --batch --yes --pinentry-mode loopback \
        --passphrase-file "$PASS_FILE" \
        --symmetric --cipher-algo AES256 \
        -o "$2" "$1"
}

gpg_decrypt_list() {  # archive member-list-file
    gpg --batch --yes --pinentry-mode loopback \
        --passphrase-file "$PASS_FILE" \
        -d "$1" | tar -tzf - > "$2"
}

# ------------------------------------------------------- archive inspection
archive_sha_ok() {  # archive
    local archive="$1" dir base
    dir="$(dirname "$archive")"; base="$(basename "$archive")"
    [ -f "$dir/$base.sha256" ] || die "checksum file missing: $dir/$base.sha256"
    (cd "$dir" && sha256sum -c "$base.sha256") || die "sha256 mismatch for $archive"
}

archive_members_ok() {  # archive -> writes member list, checks required members
    local archive="$1" list="$WORK/members.list" m
    log "decrypting for member list (this needs the passphrase)…"
    gpg_decrypt_list "$archive" "$list"
    local count
    count="$(wc -l < "$list")"
    [ "$count" -gt 1 ] || die "archive member list is empty — refusing to trust $archive"
    for m in "${REQUIRED_MEMBERS[@]}"; do
        if ! grep -q "^${m}\([/$]\|$\)" "$list"; then
            die "required member missing from $archive: $m"
        fi
    done
    log "members: $count entries, all required members present"
    printf 'archive: %s\nmembers: %s\n' "$archive" "$count"
}

verify_archive() {  # archive
    local archive="$1" mode
    [ -f "$archive" ] || die "archive not found: $archive"
    if [ -L "$archive" ]; then
        die "archive path is a symlink — refusing: $archive"
    fi
    mode="$(stat -c '%a' "$archive")"
    [ "$mode" = "600" ] || die "archive mode is $mode, want 600 — fix with: chmod 600 $archive"
    archive_sha_ok "$archive"
    archive_members_ok "$archive"
}

restore_check() {  # archive
    local archive="$1" RT db bundle
    verify_archive "$archive"
    RT="$(mktemp -d "${TMPDIR:-/tmp}/systembuild-restore.XXXXXX")"
    RESTORE_TMP="$RT"
    chmod 0700 "$RT"
    log "extracting to private temp dir for restore drill (no live service touched)…"
    gpg --batch --yes --pinentry-mode loopback \
        --passphrase-file "$PASS_FILE" \
        -d "$archive" | tar -xzf - -C "$RT"
    [ -f "$RT/manifest.txt" ] || die "manifest.txt missing after extraction"
    # PRAGMA integrity_check on every DB copy inside the archive
    local checked=0
    while IFS= read -r -d '' db; do
        if file_is_sqlite "$db"; then
            sqlite_integrity_check "$db"
            checked=$((checked + 1))
        fi
    done < <(find "$RT" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0)
    log "restore drill: $checked SQLite copies passed PRAGMA integrity_check"
    bundle="$RT/repo/systembuild-repo.bundle"
    [ -f "$bundle" ] || die "repo bundle missing after extraction: $bundle"
    git init -q --bare "$RT/verify-repo"
    git -C "$RT/verify-repo" bundle verify "$bundle" >/dev/null
    log "restore drill: git bundle verified OK"
    log "restore drill PASSED for $archive (temp dir removed on exit)"
}

# ------------------------------------------------------------------ collection
VM_EXCLUDES=(
    --exclude='config/cache'
    --exclude='config/*/cache'
    --exclude='config/*/Cache'
    --exclude='config/*/transcodes'
    --exclude='config/*/logs'
    --exclude='config/*/log'
    --exclude='config/*/Logs'
    --exclude='*.log'
    --exclude='*.db'
    --exclude='*.db-shm'
    --exclude='*.db-wal'
    --exclude='*.sqlite'
    --exclude='*.sqlite3'
    --exclude='__pycache__'
    --exclude='*.pyc'
)

collect_vm_config() {  # $PAY
    local pay="$1" rc=0
    log "pulling /data/config from media-vm ($VM) — DBs excluded here, safe-copied next…"
    rc=0
    vm_ssh "sudo tar -C /data -czf - $(rq "${VM_EXCLUDES[@]}") config" \
        > "$WORK/vm-config.tgz" 2> "$WORK/vm-tar.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
        if grep -qi "file changed" "$WORK/vm-tar.err"; then
            log "warn: some VM config files changed while being read (tar rc=$rc); continuing"
        else
            die "tar of /data/config failed (rc=$rc): $(head -c 400 "$WORK/vm-tar.err")"
        fi
    fi
    tar -xzf "$WORK/vm-config.tgz" -C "$pay"
    log "collected vm-config: $(find "$pay/config" -type f | wc -l) files (DBs pending)"
}

collect_vm_dbs() {  # $PAY — per-DB safe copies staged INSIDE the VM
    local pay="$1" rel stage integ
    cat > "$WORK/listdbs.py" <<'PY'
import os
EXCL = {"cache", "transcodes", "logs", "log", "Logs", "Cache", "__pycache__"}
for root, dirs, files in os.walk("/data/config"):
    dirs[:] = [d for d in dirs if d not in EXCL]
    for f in files:
        if f.endswith((".db", ".sqlite", ".sqlite3")) and not f.endswith(("-wal", "-shm")):
            p = os.path.join(root, f)
            try:
                with open(p, "rb") as fh:
                    magic = fh.read(16)
            except OSError:
                continue
            if magic.startswith(b"SQLite format 3"):
                print(os.path.relpath(p, "/data"))
PY
    vm_ssh "sudo python3 -" < "$WORK/listdbs.py" > "$WORK/vm_dbs.list" \
        || die "could not list SQLite databases on media-vm"
    log "found $(wc -l < "$WORK/vm_dbs.list") SQLite candidate(s) on media-vm"
    cat > "$WORK/stagedb.py" <<'PY'
import os, sqlite3, sys, tempfile
os.umask(0o077)
rel = sys.argv[1]
src = os.path.join("/data", rel)
tmp = None
try:
    fd, tmp = tempfile.mkstemp(prefix="sbdb-", dir="/tmp")
    os.close(fd)
    d = sqlite3.connect(tmp)
    s = sqlite3.connect(src)
    s.backup(d)
    s.close()
    d.close()
    res = sqlite3.connect(tmp).execute("PRAGMA integrity_check").fetchone()[0]
    os.chmod(tmp, 0o600)
    print(res)
    print(tmp)
except BaseException:
    if tmp:
        try:
            os.unlink(tmp)
        except OSError:
            pass
    raise
PY
    local n=0
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        out="$(vm_ssh "sudo python3 - $(rq "$rel")" < "$WORK/stagedb.py")" \
            || die "safe DB copy failed on media-vm: $rel"
        integ="$(printf '%s\n' "$out" | head -n1)"
        stage="$(printf '%s\n' "$out" | tail -n1)"
        if [ "$integ" != "ok" ]; then
            vm_ssh "sudo rm -f -- $(rq "$stage")" </dev/null >/dev/null 2>&1 || true
            die "VM-side PRAGMA integrity_check failed for $rel: $integ"
        fi
        mkdir -p -- "$pay/$(dirname "$rel")"
        if ! vm_ssh "sudo cat -- $(rq "$stage")" </dev/null > "$pay/$rel"; then
            vm_ssh "sudo rm -f -- $(rq "$stage")" </dev/null >/dev/null 2>&1 || true
            die "could not stream safe DB copy back from media-vm: $rel"
        fi
        vm_ssh "sudo rm -f -- $(rq "$stage")" </dev/null >/dev/null 2>&1 || true
        [ -s "$pay/$rel" ] || die "empty DB copy received for $rel"
        sqlite_integrity_check "$pay/$rel"   # local double-check
        n=$((n + 1))
        log "safe-copied VM DB: $rel (integrity ok on VM and locally)"
    done < "$WORK/vm_dbs.list"
    log "collected vm-config DBs: $n safe copies"
}

# The rename/research unit state and the research unit's env file live INSIDE
# media-vm, not on the host: the host collector used to look for them here and
# record them as "source absent". They are pulled in ONE ssh round trip and
# archived under vm-state/ — deliberately prefixed, so a VM path can never
# collide with the host's var/lib/... tree.
#
# Fail-open on an absent member: GNU tar with --ignore-failed-read exits 0 and
# only warns on stderr ("Cannot stat: No such file or directory"), so a unit
# that has not written its state yet is NOT a backup failure. A non-zero rc
# (the VM is unreachable, the archive is unreadable) IS fatal.
collect_vm_state() {  # $PAY
    local pay="$1" rc=0 n=0
    log "pulling rename/research unit state + media-research.env from media-vm ($VM)…"
    rc=0
    vm_ssh "sudo tar -C / --ignore-failed-read -czf - \
        etc/media-research.env var/lib/media-rename var/lib/media-research" \
        > "$WORK/vm-state.tgz" 2> "$WORK/vm-state.err" </dev/null || rc=$?
    if [ "$rc" -ne 0 ]; then
        die "tar of VM state failed (rc=$rc): $(tail -c 400 "$WORK/vm-state.err")"
    fi
    if [ -s "$WORK/vm-state.err" ]; then
        # GNU tar warns ("Cannot stat: No such file or directory") for an
        # absent member but still exits 0: a unit that has not written its
        # state yet is not a backup failure. These lines carry paths only.
        log "warn: vm-state: $(tail -c 300 "$WORK/vm-state.err" | tr '\n' ' ')"
    fi
    [ -s "$WORK/vm-state.tgz" ] || die "VM state archive is empty — nothing was collected from media-vm"
    mkdir -p -- "$pay/vm-state"
    tar -xzf "$WORK/vm-state.tgz" -C "$pay/vm-state" \
        || die "could not extract the VM state archive"
    n="$(find "$pay/vm-state" -type f | wc -l)"
    log "collected vm-state: $n files (rename/research unit state + media-research.env)"
}

collect_host() {  # $PAY
    local pay="$1"
    collect_tree "$HOST_ROOT/etc/media-vm"               "$pay/etc/media-vm"               "host /etc/media-vm"
    collect_tree "$HOST_ROOT/etc/litellm"                "$pay/etc/litellm"                "host /etc/litellm"
    collect_tree "$HOST_ROOT/etc/hermes"                 "$pay/etc/hermes"                 "host /etc/hermes"
    collect_tree "$HOST_ROOT/opt/media-assistant"        "$pay/opt/media-assistant"        "host /opt/media-assistant"
    collect_tree "$HOST_ROOT/var/lib/media-assistant"    "$pay/var/lib/media-assistant"    "host /var/lib/media-assistant (requests.db via safe .backup)"
    collect_tree "$HOST_ROOT/var/backups/phase5"         "$pay/var/backups/phase5"         "host /var/backups/phase5"
}

collect_repo_bundle() {  # $PAY
    local pay="$1"
    [ -d "$REPO_DIR/.git" ] || die "repo not found (no .git): $REPO_DIR"
    mkdir -p "$pay/repo"
    # safe.directory: --apply runs as root while $REPO_DIR is owned by the site
    # user; git otherwise refuses with "detected dubious ownership". This is a
    # read-only trust flag scoped to these two commands — it does not weaken
    # any other check. stderr is kept so a failure names its real cause.
    if ! git -c safe.directory="$REPO_DIR" -C "$REPO_DIR" bundle create \
            "$pay/repo/systembuild-repo.bundle" --all \
            >"$WORK/git.out" 2>"$WORK/git.err"; then
        die "git bundle create failed for $REPO_DIR: $(tail -c 400 "$WORK/git.err")"
    fi
    if ! git -c safe.directory="$REPO_DIR" -C "$REPO_DIR" bundle verify \
            "$pay/repo/systembuild-repo.bundle" \
            >"$WORK/git.out" 2>"$WORK/git.err"; then
        die "git bundle verify failed immediately after create: $(tail -c 400 "$WORK/git.err")"
    fi
    log "collected repo bundle: $REPO_DIR (committed state only; uncommitted edits are NOT captured)"
}

write_manifest() {  # $PAY — paths + sha256 + counts; never any secret value
    local pay="$1" f line
    (cd "$pay" && find . -type f ! -name manifest.txt -print0) | sort -z > "$WORK/files.list"
    {
        printf 'systembuild backup manifest\n'
        printf 'created_utc: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'policy: config + secrets only; media under /data/media NOT included\n'
        printf 'db_safety: every *.db/*.sqlite* copied via sqlite .backup + integrity_check\n'
        printf 'path\tbytes\tsha256\n'
        while IFS= read -r -d '' f; do
            line="${f#./}"
            printf '%s\t%s\t%s\n' "$line" \
                "$(stat -c '%s' -- "$pay/$line")" \
                "$(sha256sum -- "$pay/$line" | cut -d' ' -f1)"
        done < "$WORK/files.list"
        printf '# file counts by top-level component\n'
        cut -f1 "$WORK/files.list" | tr -d '\0' | awk -F/ '{c[$1]++} END {for (k in c) print c[k], k}' | sort -k2
        printf '# total files: %s\n' "$(tr -dc '\0' < "$WORK/files.list" | wc -c)"
    } > "$pay/manifest.txt"
    log "manifest written ($(wc -l < "$pay/manifest.txt") lines)"
}

# ------------------------------------------------------------------ offsite
mac_send() {  # archive
    local archive="$1" dir base
    dir="$(dirname "$archive")"; base="$(basename "$archive")"
    log "Mac precheck: ssh BatchMode to $BACKUP_MAC (timeout ${BACKUP_MAC_TIMEOUT}s)…"
    if ! ssh -o BatchMode=yes -o ConnectTimeout="$BACKUP_MAC_TIMEOUT" \
            "$BACKUP_MAC" "mkdir -p $(rq "$BACKUP_MAC_DIR")" 2> "$WORK/mac.err"; then
        err "Mac unreachable or Remote Login/key not set up: $(head -c 300 "$WORK/mac.err")"
        die "Mac copy failed — treating as backup failure (the systemd unit will retry hourly)"
    fi
    log "sending $base (+ .sha256) to $BACKUP_MAC:$BACKUP_MAC_DIR/"
    if ! scp -o BatchMode=yes -o ConnectTimeout="$BACKUP_MAC_TIMEOUT" \
            "$archive" "$archive.sha256" "$BACKUP_MAC:$BACKUP_MAC_DIR/" \
            2> "$WORK/mac.err"; then
        err "scp failed: $(head -c 300 "$WORK/mac.err")"
        die "Mac copy failed — treating as backup failure (the systemd unit will retry hourly)"
    fi
    # Remote checksum confirmation when the Mac has shasum (macOS ships it).
    if ssh -o BatchMode=yes -o ConnectTimeout="$BACKUP_MAC_TIMEOUT" "$BACKUP_MAC" \
           "command -v shasum >/dev/null 2>&1"; then
        if ! ssh -o BatchMode=yes -o ConnectTimeout="$BACKUP_MAC_TIMEOUT" "$BACKUP_MAC" \
                "cd $(rq "$BACKUP_MAC_DIR") && shasum -a 256 -c $(rq "$base.sha256")" \
                > /dev/null 2>&1; then
            die "Mac copy checksum mismatch — treating as backup failure"
        fi
        log "Mac copy verified (shasum -a 256 -c OK)"
    else
        log "warn: shasum not found on the Mac — skipped remote checksum check"
    fi
}

# ----------------------------------------------------------------- retention
prune_retention() {
    local old n=0
    while IFS= read -r -d '' old; do
        rm -f -- "$old" "$old.sha256"
        log "retention: removed $old (> $RETENTION_DAYS days)"
        n=$((n + 1))
    done < <(find "$BACKUP_DEST" -maxdepth 1 -type f \
                 -name '*-systembuild.tar.gz.gpg' -mtime +"$RETENTION_DAYS" -print0)
    if [ "$n" -eq 0 ]; then
        log "retention: nothing older than $RETENTION_DAYS days to remove"
    fi
    return 0
}

# ---------------------------------------------------------------------- plan
do_plan() {
    local src size exists mode
    log "mode: plan — nothing is written, read from secrets, or sent"
    echo
    echo "== destination =="
    echo "BACKUP_DEST          : $BACKUP_DEST"
    if [ -d "$BACKUP_DEST" ]; then
        echo "  exists             : yes ($(stat -c '%a %U:%G' "$BACKUP_DEST" 2>/dev/null || echo 'unreadable without root'))"
    else
        echo "  exists             : no (created 0700 by --apply)"
    fi
    echo "archive name         : $(date -u '+%Y-%m-%d')-systembuild.tar.gz.gpg (+ .sha256), mode 0600"
    echo "retention            : delete archives older than $RETENTION_DAYS days, only after the new one verifies"
    echo
    echo "== passphrase =="
    echo "file                 : $PASS_FILE (value never echoed)"
    if [ -f "$PASS_FILE" ]; then
        echo "  present            : yes (mode $(stat -c '%a' "$PASS_FILE" 2>/dev/null || echo '?'))"
    else
        echo "  present            : NO — --apply will fail until it is placed"
    fi
    echo
    echo "== tools =="
    for t in ssh scp gpg tar sha256sum flock git sqlite3 python3; do
        if have "$t"; then echo "  $t: ok"; else echo "  $t: MISSING"; fi
    done
    if ! have sqlite3 && ! have python3; then
        echo "  WARN: neither sqlite3 nor python3 — safe DB copies impossible"
    fi
    echo
    echo "== sources (sizes are best-effort; unreadable without root) =="
    echo "  -- host --"
    for src in /etc/media-vm /etc/litellm /etc/hermes /opt/media-assistant \
               /var/lib/media-assistant /var/backups/phase5; do
        if [ -e "$src" ]; then
            size="$(du -sh -- "$src" 2>/dev/null | cut -f1)" || size="unreadable without root"
            printf '  %-32s %s\n' "$src" "$size"
        else
            printf '  %-32s MISSING\n' "$src"
        fi
    done
    if [ -n "$REPO_DIR" ]; then
        if [ -e "$REPO_DIR" ]; then
            size="$(du -sh -- "$REPO_DIR" 2>/dev/null | cut -f1)" || size="unreadable without root"
            printf '  %-32s %s\n' "$REPO_DIR" "$size"
        else
            printf '  %-32s MISSING\n' "$REPO_DIR"
        fi
    else
        echo "  REPO_DIR                         (unset — install /etc/systembuild/site.env)"
    fi
    echo "  -- media-vm (pulled over SSH) --"
    echo "  VM /data/config (media-vm): excluded cache/transcodes/logs; DBs via safe .backup"
    echo "  VM /etc/media-research.env (media-vm): research unit config -> vm-state/"
    echo "  VM /var/lib/media-rename (media-vm): rename unit state -> vm-state/"
    echo "  VM /var/lib/media-research (media-vm): research unit state -> vm-state/"
    echo
    echo "== offsite =="
    echo "BACKUP_MAC           : ${BACKUP_MAC:-(unset — install /etc/systembuild/site.env)}"
    echo "BACKUP_MAC_DIR       : ${BACKUP_MAC_DIR:-(unset — install /etc/systembuild/site.env)}"
    echo "precheck             : ssh -o BatchMode=yes -o ConnectTimeout=${BACKUP_MAC_TIMEOUT}s; failure = backup failure"
    echo
    echo "== schedule/retry =="
    echo "systemd              : systembuild-backup.timer (weekly, Persistent=true)"
    echo "                       systembuild-backup.service (Type=oneshot, Restart=on-failure,"
    echo "                       RestartSec=3600, StartLimitIntervalSec=0; flock prevents overlap)"
    log "plan done — no changes made"
}

# ---------------------------------------------------------------------- apply
do_apply() {
    local pay rc=0 name tarball payload_bytes avail
    require_root

    # M2 batch B — fail closed when the VM/Mac/repo identifiers are absent
    # (no /etc/systembuild/site.env and no explicit override): a half-known
    # destination must never become a partial backup run.
    site_gap=""
    [ -n "$VM_IP" ]          || site_gap="$site_gap [VM_IP]"
    [ -n "$VM_SSH_USER" ]    || site_gap="$site_gap [VM_SSH_USER]"
    [ -n "$BACKUP_MAC" ]     || site_gap="$site_gap [BACKUP_MAC]"
    [ -n "$BACKUP_MAC_DIR" ] || site_gap="$site_gap [BACKUP_MAC_DIR]"
    [ -n "$REPO_DIR" ]       || site_gap="$site_gap [REPO_DIR]"
    if [ -n "$site_gap" ]; then
        die "missing site identifier(s):$site_gap — install /etc/systembuild/site.env (sudo bash phase8_site_env.sh) or export the values"
    fi

    for t in ssh scp gpg tar sha256sum flock git; do
        have "$t" || die "missing required tool: $t"
    done
    if ! have sqlite3 && ! have python3; then
        die "neither sqlite3 nor python3 available — cannot make safe DB copies"
    fi

    # Serialize: a manual run and the timer must never overlap.
    mkdir -p "$(dirname "$LOCK_FILE")"
    exec 9>"$LOCK_FILE"
    flock -n 9 || die "another backup run holds $LOCK_FILE — refusing to overlap"

    init_work
    check_pass_file 1
    log "gpg $(gpg --version 2>/dev/null | head -n1 | awk '{print $NF}') with AES256 symmetric from $PASS_FILE"

    # Destination: 0700 dir.
    mkdir -p "$BACKUP_DEST"
    own_root "$BACKUP_DEST"
    chmod 0700 "$BACKUP_DEST"

    # VM reachability first (fail fast, before any local work).
    vm_ssh true || die "media-vm unreachable over SSH ($VM) — not backing up half a scope"

    # Assemble payload in a private workdir.
    pay="$WORK/root"
    mkdir -p "$pay/config" "$pay/etc" "$pay/opt" "$pay/var/lib" "$pay/var/backups" "$pay/repo"

    collect_vm_config "$pay"
    collect_vm_dbs "$pay"
    collect_vm_state "$pay"
    collect_host "$pay"
    collect_repo_bundle "$pay"
    write_manifest "$pay"

    # Space guard: refuse to start when the destination cannot hold the payload.
    payload_bytes="$(du -sb "$pay" | cut -f1)"
    avail="$(df -B1 --output=avail "$BACKUP_DEST" | tail -n1 | tr -d ' ')"
    if [ "$avail" -le "$payload_bytes" ]; then
        die "insufficient space in $BACKUP_DEST: avail ${avail}B < payload ${payload_bytes}B"
    fi

    name="$(date -u '+%Y-%m-%d')-systembuild.tar.gz"
    if [ -e "$BACKUP_DEST/$name.gpg" ]; then
        name="$(date -u '+%Y-%m-%dT%H%M')-systembuild.tar.gz"
    fi
    tarball="$WORK/$name"
    log "creating archive (tar.gz, then GPG AES256)…"
    tar -C "$pay" -czf "$tarball" manifest.txt config etc opt var repo vm-state
    gpg_encrypt "$tarball" "$BACKUP_DEST/$name.gpg"
    own_root "$BACKUP_DEST/$name.gpg"
    chmod 0600 "$BACKUP_DEST/$name.gpg"
    (cd "$BACKUP_DEST" && sha256sum "$name.gpg" > "$name.gpg.sha256")
    chmod 0600 "$BACKUP_DEST/$name.gpg.sha256"

    # Retention only AFTER the new archive verifies.
    log "verifying the new archive before touching retention or the Mac…"
    verify_archive "$BACKUP_DEST/$name.gpg"
    prune_retention
    mac_send "$BACKUP_DEST/$name.gpg"

    log "SUCCESS: $BACKUP_DEST/$name.gpg ($(du -h "$BACKUP_DEST/$name.gpg" | cut -f1), sha256 $(cut -d' ' -f1 "$BACKUP_DEST/$name.gpg.sha256"))"
    log "offsite copy on $BACKUP_MAC:$BACKUP_MAC_DIR/"
}

# ---------------------------------------------------------------------- main
print_help() {
    cat <<'HELP'
phase8_backup.sh — SystemBuild weekly encrypted backup (config + secrets, NOT media)

Usage:
  phase8_backup.sh [--plan]                     what would happen; no writes, no secrets read
  phase8_backup.sh --apply | --run              full run (root): collect → manifest → tar.gz →
                                                GPG AES256 → sha256 → verify → retention → Mac copy
  phase8_backup.sh --verify <archive>           sha256 + mode 0600 + decrypt + required members
  phase8_backup.sh --restore-check <archive>    verify + extract to a private temp dir and validate
                                                (PRAGMA integrity_check on every DB, git bundle
                                                verify) — never touches live services
  phase8_backup.sh --help

Environment (all optional; /etc/systembuild/site.env overrides when present):
  BACKUP_DEST               default /var/backups/systembuild (dir 0700, archive 0600)
  BACKUP_PASSPHRASE_FILE    default /etc/systembuild/backup.passphrase (root:root 0600)
  VM_IP                     default: site.env VM_IP key (media-vm)
  SSH_KEY                   default /etc/media-vm/deploy_ed25519
  SSH_KNOWN_HOSTS           default /etc/media-vm/known_hosts
  BACKUP_MAC                default: site.env SITE_USER@MAC_HOST
  BACKUP_MAC_DIR            default: site.env MAC_DIR
  REPO_DIR                  default: site.env SITE_HOME/Documents/SystemBuild
  RETENTION_DAYS            default 28 (4 weeks)
  BACKUP_MAC_TIMEOUT        default 10 (seconds)

Passphrase placement (owner-supplied value; this script never generates or
echoes it, and never writes it into the repo):
  sudo install -m 0600 -o root -g root /path/to/owner-passphrase-file \
       /etc/systembuild/backup.passphrase
Keep a second copy of the value in LastPass. If the file is lost, every
archive is unreadable — the LastPass copy is the only recovery path.

Install / schedule:
  sudo bash phase8_step1_install.sh         # canonical copies + units + enable timer
  systemctl list-timers systembuild-backup.timer
  journalctl -u systembuild-backup.service -f

Retry semantics: the service is Type=oneshot with Restart=on-failure,
RestartSec=3600, StartLimitIntervalSec=0 — every failure (including an
unreachable Mac) is retried hourly until it succeeds. flock prevents overlap.

What is collected: /data/config from media-vm (DBs via sqlite .backup),
/etc/media-vm, /etc/litellm, /etc/hermes, /opt/media-assistant,
/var/lib/media-assistant, /var/backups/phase5, a git bundle of the repo, and
the rename/research unit state plus the research env file from media-vm
(archived under vm-state/). /data/media is NOT backed up.
HELP
}

MODE="plan"
ARCHIVE=""
if [ $# -eq 0 ]; then
    MODE="plan"
else
    while [ $# -gt 0 ]; do
        case "$1" in
            --plan)           MODE="plan" ;;
            --apply|--run)    MODE="apply" ;;
            --verify)         shift; ARCHIVE="${1:-}"; MODE="verify" ;;
            --restore-check)  shift; ARCHIVE="${1:-}"; MODE="restore-check" ;;
            --help|-h)        print_help; exit 0 ;;
            *)                die "unknown option: ${1:-} (try --help)" ;;
        esac
        shift
    done
fi

case "$MODE" in
    plan)          do_plan ;;
    apply)         do_apply ;;
    verify)
        [ -n "$ARCHIVE" ] || die "--verify requires an archive path"
        for t in gpg tar sha256sum; do have "$t" || die "missing required tool: $t"; done
        init_work
        check_pass_file 0
        verify_archive "$ARCHIVE"
        log "verify PASSED for $ARCHIVE"
        ;;
    restore-check)
        [ -n "$ARCHIVE" ] || die "--restore-check requires an archive path"
        for t in gpg tar sha256sum git; do have "$t" || die "missing required tool: $t"; done
        if ! have sqlite3 && ! have python3; then
            die "neither sqlite3 nor python3 available — cannot integrity-check DB copies"
        fi
        init_work
        check_pass_file 0
        restore_check "$ARCHIVE"
        ;;
    *) die "internal error: unknown mode $MODE" ;;
esac
