#!/usr/bin/env bash
#
# Phase 8 — Step 1: install the canonical root-owned copies (backup layer).
#
# Run AS ROOT on the site host (HOST_NAME from site.env; this host has no
# sudo — use a root console or `su -`).
# Idempotent: re-running converges to the same state and is safe at any time.
#
# What it does
#   1. refuses to run unless euid == 0
#   2. refuses symlinked / missing / non-regular source files
#   3. syntax-checks the bash artifact BEFORE it becomes root-executable
#   4. creates /usr/local/sbin/phase8 (0755 root:root), installs phase8_backup.sh,
#      phase8_diag.sh, phase8_guardrail_test.sh and phase8_site_env.sh
#   5. installs systembuild-backup.service/.timer into /etc/systemd/system (0644)
#   6. creates /etc/systembuild (0700 root:root)
#      - NEVER overwrites an existing passphrase file
#      - creates /etc/systembuild/backup.passphrase ONLY when the owner supplies
#        one via PASSPHRASE_SOURCE=<path> (copied 0600 root:root; the value is
#        never read, generated or echoed by this script — owner keeps a
#        LastPass copy)
#   7. systemctl daemon-reload + enable the timer (does NOT start a backup run)
#   8. verifies owner, mode, non-symlink status and byte-for-byte content
#
# Sandbox/testing: DEST_DIR=/tmp/test installs there and skips every
# host-touching step (/etc/systembuild, passphrase, systemctl).
#
# Usage:
#   bash phase8_step1_install.sh
#   PASSPHRASE_SOURCE=/root/my-passphrase bash phase8_step1_install.sh
#   DEST_DIR=/tmp/test bash phase8_step1_install.sh     # dry-run into a sandbox
#
set -euo pipefail

# ---- site config (M2 batch B: identifiers are NOT tracked in this file) ----
# Operational: fails closed when /etc/systembuild/site.env is absent.
SITE_ENV="${SITE_ENV:-/etc/systembuild/site.env}"
if [ ! -r "$SITE_ENV" ]; then
    echo "FATAL: site config not found ($SITE_ENV); run phase8_site_env.sh as root" >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$SITE_ENV"
for _V in SITE_HOME; do
    eval "_VV=\${$_V:-}"
    case "$_VV" in
        ''|SITE_HOME|*USERNAME*)
            echo "FATAL: $_V is missing or still a placeholder in $SITE_ENV — run phase8_site_env.sh as root" >&2
            exit 1
            ;;
    esac
done
unset _V _VV

SRC_DIR="${SRC_DIR:-${SITE_HOME}/Documents/SystemBuild}"
DEST_DIR="${DEST_DIR:-/usr/local/sbin/phase8}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"
PASS_DIR="/etc/systembuild"
PASS_FILE="$PASS_DIR/backup.passphrase"
PASSPHRASE_SOURCE="${PASSPHRASE_SOURCE:-}"
SANDBOX=0
[ "$DEST_DIR" = "/usr/local/sbin/phase8" ] || SANDBOX=1

# file:mode — mode is enforced on the destination
FILES=(
  "phase8_backup.sh:0755"
  "phase8_diag.sh:0755"
  "phase8_guardrail_test.sh:0755"
  "phase8_site_env.sh:0755"
)
UNITS=(
  "systembuild-backup.service:0644"
  "systembuild-backup.timer:0644"
)

red()  { printf '\033[31m%s\033[0m\n' "$*" >&2; }
grn()  { printf '\033[32m%s\033[0m\n' "$*"; }
die()  { red "FAIL: $*"; exit 1; }
info() { printf '  %s\n' "$*"; }

# ---------------------------------------------------------------- 1. root check
[ "$(id -u)" -eq 0 ] || die "must run as root (no sudo on this host: use a root console or 'su -')"

echo "=============================================================="
echo " Phase 8 — Step 1: install canonical root-owned backup copies"
echo "=============================================================="
info "source : $SRC_DIR"
info "dest   : $DEST_DIR"
[ "$SANDBOX" = "1" ] && info "mode   : SANDBOX (host steps skipped: /etc/systembuild, passphrase, systemctl)"
echo

# ------------------------------------------------------- 2. source preflight
[ -d "$SRC_DIR" ] || die "source directory not found: $SRC_DIR"
[ -L "$SRC_DIR" ] && die "source directory is a symlink — refusing: $SRC_DIR"
[ -L "$DEST_DIR" ] && die "destination directory is a symlink — refusing: $DEST_DIR"
[ -L "$UNIT_DIR" ] && die "unit directory is a symlink — refusing: $UNIT_DIR"

for entry in "${FILES[@]}"; do
    f="${entry%%:*}"
    p="$SRC_DIR/$f"
    [ -L "$p" ] && die "source is a symlink — refusing: $p"
    [ -e "$p" ] || die "missing source file: $p"
    [ -f "$p" ] || die "source is not a regular file: $p"
    info "[ok] source present: $f"
done
for entry in "${UNITS[@]}"; do
    f="${entry%%:*}"
    p="$SRC_DIR/$f"
    [ -L "$p" ] && die "source is a symlink — refusing: $p"
    [ -f "$p" ] || die "missing source unit: $p"
    info "[ok] source unit present: $f"
done
echo

# destination preflight — abort BEFORE touching anything if a path is unsafe
for entry in "${FILES[@]}" "${UNITS[@]}"; do
    f="${entry%%:*}"
    dst="$DEST_DIR/$f"
    [ -L "$dst" ] && die "destination is a symlink — refusing to replace: $dst"
    if [ -e "$dst" ] && [ ! -f "$dst" ]; then
        die "destination exists but is not a regular file: $dst"
    fi
done
for entry in "${UNITS[@]}"; do
    f="${entry%%:*}"
    dst="$UNIT_DIR/$f"
    [ -L "$dst" ] && die "destination is a symlink — refusing to replace: $dst"
    if [ -e "$dst" ] && [ ! -f "$dst" ]; then
        die "destination exists but is not a regular file: $dst"
    fi
done
info "[ok] destination paths safe (no symlinks)"
echo

# ------------------------------------------- 3. syntax gate (pre-install)
# bash -n EVERY .sh in FILES before any of them becomes root-executable.
for entry in "${FILES[@]}"; do
    f="${entry%%:*}"
    case "$f" in
        *.sh)
            if ! bash -n "$SRC_DIR/$f"; then
                die "bash syntax error in $f — NOT installing anything"
            fi
            info "[ok] bash -n: $f"
            ;;
    esac
done
if ! grep -q 'umask 077' "$SRC_DIR/phase8_backup.sh" \
   || ! grep -q -- '--symmetric --cipher-algo AES256' "$SRC_DIR/phase8_backup.sh" \
   || ! grep -q 'flock -n 9' "$SRC_DIR/phase8_backup.sh"; then
    die "phase8_backup.sh is missing umask/GPG/flock hardening — NOT installing"
fi
echo

# ------------------------------------------------- 4. destination directories
install -d -m 0755 -o root -g root "$DEST_DIR"
chown root:root "$DEST_DIR"; chmod 0755 "$DEST_DIR"
info "[ok] directory: $DEST_DIR ($(stat -c '%U:%G %a' "$DEST_DIR"))"
install -d -m 0755 -o root -g root "$UNIT_DIR"
info "[ok] directory: $UNIT_DIR"
echo

# --------------------------------------------------- 5. atomic placement
umask 077
for entry in "${FILES[@]}"; do
    f="${entry%%:*}"; m="${entry##*:}"
    dst="$DEST_DIR/$f"
    tmp="$DEST_DIR/.$f.tmp.$$"
    install -m 0600 -o root -g root "$SRC_DIR/$f" "$tmp"
    chown root:root "$tmp"; chmod "$m" "$tmp"
    mv -f "$tmp" "$dst"
    info "[installed] $f -> $dst ($(stat -c '%U:%G %a' "$dst"))"
done
for entry in "${UNITS[@]}"; do
    f="${entry%%:*}"; m="${entry##*:}"
    dst="$UNIT_DIR/$f"
    tmp="$UNIT_DIR/.$f.tmp.$$"
    install -m 0600 -o root -g root "$SRC_DIR/$f" "$tmp"
    chown root:root "$tmp"; chmod "$m" "$tmp"
    mv -f "$tmp" "$dst"
    info "[installed] $f -> $dst ($(stat -c '%U:%G %a' "$dst"))"
done
echo

# ------------------------------------- 6. /etc/systembuild + passphrase
if [ "$SANDBOX" = "1" ]; then
    info "[sandbox] skipping $PASS_DIR / passphrase handling"
else
    install -d -m 0700 -o root -g root "$PASS_DIR"
    chown root:root "$PASS_DIR"; chmod 0700 "$PASS_DIR"
    info "[ok] directory: $PASS_DIR ($(stat -c '%U:%G %a' "$PASS_DIR"))"

    # Backup destination: created here so the systemd unit's ReadWritePaths
    # whitelist resolves on the first timer run (ProtectSystem=strict).
    BDEST="${BACKUP_DEST:-/var/backups/systembuild}"
    install -d -m 0700 -o root -g root "$BDEST"
    chown root:root "$BDEST"; chmod 0700 "$BDEST"
    info "[ok] backup destination: $BDEST ($(stat -c '%U:%G %a' "$BDEST"))"

    if [ -e "$PASS_FILE" ]; then
        info "[ok] passphrase file already present — NEVER overwritten"
        [ -f "$PASS_FILE" ] || die "$PASS_FILE exists but is not a regular file"
        pm="$(stat -c '%a' "$PASS_FILE")"
        po="$(stat -c '%U:%G' "$PASS_FILE")"
        [ "$pm:$po" = "600:root:root" ] \
            || die "$PASS_FILE is $pm $po — must be 600 root:root (fix by hand: chmod 600 $PASS_FILE)"
        [ -s "$PASS_FILE" ] || die "$PASS_FILE is empty — refill it (owner-supplied value; keep the LastPass copy in sync)"
    elif [ -n "$PASSPHRASE_SOURCE" ]; then
        [ -f "$PASSPHRASE_SOURCE" ] || die "PASSPHRASE_SOURCE is not a regular file: $PASSPHRASE_SOURCE"
        # Copy with install (never cat/echo the value); perms 0600 root:root.
        install -m 0600 -o root -g root "$PASSPHRASE_SOURCE" "$PASS_FILE"
        chown root:root "$PASS_FILE"; chmod 0600 "$PASS_FILE"
        info "[ok] passphrase installed from owner-supplied file (value never displayed)"
        info "     keep the LastPass copy of the same value (owner decision 2026-12-04)"
        rm -f -- "$PASSPHRASE_SOURCE" 2>/dev/null || true
        info "     source file removed to avoid a second world-invisible copy lingering"
    else
        red "  [TODO] $PASS_FILE does not exist yet — --apply will fail until it is placed."
        info "Supply it with:  sudo PASSPHRASE_SOURCE=/path/to/file bash $0"
        info "or by hand:      sudo install -m 0600 -o root -g root /path/to/file $PASS_FILE"
        info "Then store the SAME value in LastPass (owner decision 2026-12-04)."
    fi
fi
echo

# ---------------------------------------------------- 7. systemd wiring
if [ "$SANDBOX" = "1" ]; then
    info "[sandbox] skipping systemctl daemon-reload / enable"
else
    systemctl daemon-reload
    info "[ok] daemon-reload"
    systemctl enable systembuild-backup.timer
    info "[ok] enabled systembuild-backup.timer (NOT started — no backup run triggered)"
    info "     the timer starts at the next boot, or manually: systemctl start systembuild-backup.timer"
fi
echo

# ------------------------------------------------------- 8. verification
echo "--- verify ----------------------------------------------------"
BAD=0
for entry in "${FILES[@]}"; do
    f="${entry%%:*}"; m="${entry##*:}"
    dst="$DEST_DIR/$f"
    want="root:root ${m#0}"
    have="$(stat -c '%U:%G %a' "$dst" 2>/dev/null || echo missing)"

    if [ -L "$dst" ]; then
        red "  [FAIL] $f is a symlink"; BAD=1; continue
    fi
    if [ "$have" != "$want" ]; then
        red "  [FAIL] $f owner/mode = '$have' (want '$want')"; BAD=1; continue
    fi
    if ! cmp -s "$SRC_DIR/$f" "$dst"; then
        red "  [FAIL] $f content differs from source"; BAD=1; continue
    fi
    grn "  [PASS] $f  $have  content matches"
done
for entry in "${UNITS[@]}"; do
    f="${entry%%:*}"; m="${entry##*:}"
    dst="$UNIT_DIR/$f"
    want="root:root ${m#0}"
    have="$(stat -c '%U:%G %a' "$dst" 2>/dev/null || echo missing)"

    if [ -L "$dst" ]; then
        red "  [FAIL] $f is a symlink"; BAD=1; continue
    fi
    if [ "$have" != "$want" ]; then
        red "  [FAIL] $f owner/mode = '$have' (want '$want')"; BAD=1; continue
    fi
    if ! cmp -s "$SRC_DIR/$f" "$dst"; then
        red "  [FAIL] $f content differs from source"; BAD=1; continue
    fi
    grn "  [PASS] $f  $have  content matches"
done

DH="$(stat -c '%U:%G %a' "$DEST_DIR" 2>/dev/null || echo missing)"
if [ "$DH" = "root:root 755" ]; then
    grn "  [PASS] $DEST_DIR  $DH"
else
    red "  [FAIL] $DEST_DIR owner/mode = '$DH' (want 'root:root 755')"; BAD=1
fi
if [ "$SANDBOX" = "0" ]; then
    PH="$(stat -c '%U:%G %a' "$PASS_DIR" 2>/dev/null || echo missing)"
    if [ "$PH" = "root:root 700" ]; then
        grn "  [PASS] $PASS_DIR  $PH"
    else
        red "  [FAIL] $PASS_DIR owner/mode = '$PH' (want 'root:root 700')"; BAD=1
    fi
    if systemctl list-unit-files systembuild-backup.timer 2>/dev/null | grep -q "enabled"; then
        grn "  [PASS] systembuild-backup.timer enabled"
    else
        red "  [FAIL] systembuild-backup.timer not enabled"; BAD=1
    fi
fi
echo

if [ "$BAD" -ne 0 ]; then
    die "one or more files failed verification — do NOT rely on the backup yet"
fi

grn "=============================================================="
grn " Step 1 complete — canonical backup copies installed."
grn "=============================================================="
echo " Next:  sudo bash $DEST_DIR/phase8_backup.sh --plan      (read-only preview)"
echo " Then:  place the passphrase if not present (see output above), then:"
echo "        sudo bash $DEST_DIR/phase8_backup.sh --apply     (first real archive)"
echo " Then:  sudo bash $DEST_DIR/phase8_backup.sh --verify <archive>"
echo "        sudo bash $DEST_DIR/phase8_backup.sh --restore-check <archive>"
echo " Docs:  OPERATIONS.md §9 and phase5_manual_steps.md (Phase 8 section)."
exit 0
