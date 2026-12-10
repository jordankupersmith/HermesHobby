#!/usr/bin/env bash
#
# Phase 8 live audit — READ-ONLY. Runs without root; root adds the archive and
# install checks. Never contacts the VM. Reads the Mac only with `ssh … true`.
#
#   bash phase8_diag.sh                                 # repo + tmp checks; D5/D7 SKIP unless root
#   sudo bash /usr/local/sbin/phase8/phase8_diag.sh     # full audit
#
# SAFETY:
#   * Prints NO secret values. The GPG passphrase is handed to gpg by file path
#     only (--passphrase-file); it is never read into a variable or argv.
#   * Writes nothing to the repo, the backup destination or the units. The one
#     temporary directory (GNUPGHOME for the member listing) is private, created
#     with mktemp and removed on exit.
#   * /tmp/opencode is scanned by file NAME only. Diag JSON is never opened.
#
# CHECKS:
#   D1  repo working tree clean                         WARN (mid-change is allowed)
#   D2  nothing unpushed: origin/main..HEAD is empty    FAIL
#   D3  origin URL names HermesHobby                    FAIL (hermes_agent → rename)
#   D4  LICENSE is tracked by git                       FAIL
#   D5  newest backup archive: age < RPO+1 day, 0600,   root only (SKIP otherwise)
#       .sha256 present, required members present
#   D6  no p*.json / *secret* diag files in /tmp/opencode   FAIL (names only)
#   D7  canonical phase8 copies installed and identical  root only (SKIP otherwise)
#   D8  Mac offsite reachable (BatchMode ssh)           SKIP when unreachable
#
# Exit: 0 when VERIFY_FAILS=0, else 1. WARN and SKIP never fail the run.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

BACKUP_DEST="${BACKUP_DEST:-/var/backups/systembuild}"
PASS_FILE="${BACKUP_PASSPHRASE_FILE:-/etc/systembuild/backup.passphrase}"
# ---- site config (M2 batch B) ------------------------------------------------
# Sourced BEFORE the repo is resolved: under `sudo su` + `sudo bash`, both
# ${SUDO_USER:-${USER}} and $HOME point at root, so the repo used to resolve
# to /root/Documents/SystemBuild and D1 failed. The owner's home comes from
# SITE_HOME in site.env. This diag is READ-ONLY and often runs WITHOUT root:
# when /etc/systembuild/site.env is unreadable it falls back to the tracked
# placeholder-only site.env.example next to this script; D8 (Mac offsite
# probe) then simply SKIPs on the unreachable placeholder host.
SITE_ENV="${SITE_ENV:-/etc/systembuild/site.env}"
if [ ! -r "$SITE_ENV" ] && [ -r "$SCRIPT_DIR/site.env.example" ]; then
    SITE_ENV="$SCRIPT_DIR/site.env.example"
fi
if [ ! -r "$SITE_ENV" ]; then
    echo "FATAL: site config not found ($SITE_ENV); run phase8_site_env.sh as root" >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$SITE_ENV"
# BACKUP_MAC defaults from site.env (identifiers redacted — M2 batch B);
# an explicit environment override still wins.
BACKUP_MAC="${BACKUP_MAC:-${SITE_USER:+${SITE_USER}@}${MAC_HOST:-}}"
RPO_DAYS="${RPO_DAYS:-7}"
OUTDIR="${OUTDIR:-/tmp/opencode}"
CANON_DIR="${CANON_DIR:-/usr/local/sbin/phase8}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"

# ---- repo resolution ---------------------------------------------------------
# 1) PHASE8_REPO_DIR override, 2) a local checkout (script run from the repo
# itself), 3) SITE_HOME from site.env — but only when it is NOT the tracked
# placeholder /home/USERNAME (offline example fallback) — then the invoking
# user's passwd home, then $HOME.
if [ -n "${PHASE8_REPO_DIR:-}" ] && [ -f "$PHASE8_REPO_DIR/phase5_apply.sh" ]; then
    REPO_DIR="$PHASE8_REPO_DIR"
elif [ -f "$SCRIPT_DIR/phase5_apply.sh" ]; then
    REPO_DIR="$SCRIPT_DIR"
else
    OWNER="${SUDO_USER:-${USER:-}}"
    OWNER_HOME="$(getent passwd "$OWNER" 2>/dev/null | cut -d: -f6)"
    SITE_HOME_REAL="${SITE_HOME:-}"
    if [ "$SITE_HOME_REAL" = "/home/USERNAME" ]; then
        SITE_HOME_REAL=""   # placeholder from site.env.example — not a real home
    fi
    REPO_DIR="${SITE_HOME_REAL:-${OWNER_HOME:-$HOME}}/Documents/SystemBuild"
fi

FAILS=0
WARNS=0
SKIPS=0
pass() { echo "  [PASS] $*"; }
fail() { echo "  [FAIL] $*"; FAILS=$((FAILS + 1)); }
warn() { echo "  [WARN] $*"; WARNS=$((WARNS + 1)); }
skip() { echo "  [SKIP] $*"; SKIPS=$((SKIPS + 1)); }
note() { echo "  [note] $*"; }

TMPD=""
cleanup() {
    if [ -n "$TMPD" ] && [ -d "$TMPD" ]; then
        find "$TMPD" -mindepth 1 -delete 2>/dev/null
        rmdir "$TMPD" 2>/dev/null
    fi
}
trap cleanup EXIT

echo "=== Phase 8 live audit (read-only) ==="
echo "  user=$(id -un) uid=$(id -u) repo=$REPO_DIR"

# ---------------------------------------------------------------- D1–D4 repo
GIT=(git -c "safe.directory=$REPO_DIR" -C "$REPO_DIR")
if ! "${GIT[@]}" rev-parse --git-dir >/dev/null 2>&1; then
    fail "D1 $REPO_DIR is not readable as a git repository (check ownership / safe.directory); override with: PHASE8_REPO_DIR=/home/<user>/Documents/SystemBuild"
    fail "D2 cannot evaluate push state without the repository"
    fail "D4 cannot evaluate LICENSE tracking without the repository"
else
    DIRTY="$("${GIT[@]}" status --porcelain 2>/dev/null | wc -l)"
    if [ "$DIRTY" -eq 0 ]; then
        pass "D1 working tree clean"
    else
        warn "D1 $DIRTY changed/untracked path(s) — expected mid-change; commit before release"
    fi

    if "${GIT[@]}" rev-parse --verify -q origin/main >/dev/null 2>&1; then
        AHEAD="$("${GIT[@]}" rev-list --count origin/main..HEAD 2>/dev/null || echo "?")"
        if [ "$AHEAD" = "0" ]; then
            pass "D2 nothing unpushed (origin/main..HEAD is empty)"
        else
            fail "D2 $AHEAD commit(s) on HEAD not on origin/main — push before release"
        fi
    else
        fail "D2 origin/main ref missing locally — push state cannot be proven"
    fi

    URL="$("${GIT[@]}" remote get-url origin 2>/dev/null || true)"
    case "$URL" in
        "") fail "D3 no 'origin' remote configured" ;;
        *HermesHobby*) pass "D3 origin names HermesHobby" ;;
        *hermes_agent*)
            fail "D3 origin still names hermes_agent — rename the GitHub repo to HermesHobby, then: git remote set-url origin git@github.com:jordankupersmith/HermesHobby.git" ;;
        *) fail "D3 origin points at an unexpected repository" ;;
    esac

    if "${GIT[@]}" ls-files --error-unmatch -- LICENSE >/dev/null 2>&1; then
        pass "D4 LICENSE is tracked"
    else
        fail "D4 LICENSE is not tracked by git (stage it in the Phase 8 commit)"
    fi
fi

# ---------------------------------------------------------------- D5 archive
if [ "$(id -u)" -ne 0 ]; then
    skip "D5 backup archive — not root (BACKUP_DEST is 0700 root); rerun with sudo"
elif [ ! -d "$BACKUP_DEST" ]; then
    skip "D5 backup archive — $BACKUP_DEST absent (phase8_step1_install.sh not run yet)"
else
    NEWEST="$(find "$BACKUP_DEST" -maxdepth 1 -type f -name '*-systembuild.tar.gz.gpg' \
                -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 1 | cut -d' ' -f2-)"
    if [ -z "$NEWEST" ]; then
        fail "D5 no *-systembuild.tar.gz.gpg archive in $BACKUP_DEST — run phase8_backup.sh --apply"
    else
        NAME="$(basename "$NEWEST")"
        NOW="$(date +%s)"
        MTIME="$(stat -c %Y "$NEWEST")"
        AGE=$(( NOW - MTIME ))
        LIMIT=$(( (RPO_DAYS + 1) * 86400 ))
        if [ "$AGE" -lt "$LIMIT" ]; then
            pass "D5 newest archive $NAME is $(( AGE / 3600 ))h old (< RPO ${RPO_DAYS}d + 1d)"
        else
            fail "D5 newest archive $NAME is $(( AGE / 3600 ))h old (limit $(( LIMIT / 3600 ))h) — backup is stale"
        fi
        MODE="$(stat -c %a "$NEWEST")"
        [ "$MODE" = "600" ] && pass "D5 archive mode 0600" || fail "D5 archive mode is $MODE (want 600)"
        if [ -f "$NEWEST.sha256" ]; then
            pass "D5 $NAME.sha256 present"
        else
            fail "D5 $NAME.sha256 missing"
        fi

        if [ ! -r "$PASS_FILE" ]; then
            fail "D5 passphrase file $PASS_FILE unreadable or absent — archive cannot be listed"
        else
            TMPD="$(mktemp -d "${TMPDIR:-/tmp}/phase8-diag.XXXXXX")" || TMPD=""
            if [ -z "$TMPD" ]; then
                fail "D5 cannot create a private temp dir for the member listing"
            else
                chmod 700 "$TMPD"
                LIST="$TMPD/members.list"
                if gpg --homedir "$TMPD" --batch --yes --pinentry-mode loopback \
                       --passphrase-file "$PASS_FILE" -d "$NEWEST" 2>/dev/null \
                       | tar -tzf - > "$LIST" 2>/dev/null; then
                    MISSING=""
                    for m in manifest.txt repo/systembuild-repo.bundle etc/media-vm \
                             opt/media-assistant config/jellyfin; do
                        grep -q "^${m}\([/]\|$\)" "$LIST" || MISSING="$MISSING $m"
                    done
                    if [ -z "$MISSING" ]; then
                        pass "D5 required members present ($(wc -l < "$LIST") entries)"
                    else
                        fail "D5 required member(s) missing from archive:$MISSING"
                    fi
                else
                    fail "D5 archive does not decrypt/list cleanly (truncated or wrong passphrase)"
                fi
            fi
        fi
    fi
fi

# ---------------------------------------------------------------- D6 tmp
if [ -d "$OUTDIR" ]; then
    SECRET_NAMES="$(find "$OUTDIR" -maxdepth 2 \( -name 'p*.json' -o -iname '*secret*' \) \
                      -printf '%f\n' 2>/dev/null | sort)"
    if [ -z "$SECRET_NAMES" ]; then
        pass "D6 no p*.json / *secret* diag files in $OUTDIR"
    else
        fail "D6 secret-bearing diag file(s) in $OUTDIR (delete, never publish): $(echo "$SECRET_NAMES" | tr '\n' ' ')"
    fi
else
    pass "D6 $OUTDIR absent — nothing to leak"
fi

# ---------------------------------------------------------------- D7 install
if [ "$(id -u)" -ne 0 ]; then
    skip "D7 canonical copies — not root; rerun with sudo to compare /usr/local/sbin/phase8"
else
    D7_BAD=""
    if [ ! -x "$CANON_DIR/phase8_backup.sh" ]; then
        D7_BAD="$D7_BAD [phase8_backup.sh-not-installed]"
    elif [ -f "$REPO_DIR/phase8_backup.sh" ] && ! cmp -s "$CANON_DIR/phase8_backup.sh" "$REPO_DIR/phase8_backup.sh"; then
        D7_BAD="$D7_BAD [installed-copy-drifted]"
    fi
    for u in systembuild-backup.service systembuild-backup.timer; do
        [ -f "$UNIT_DIR/$u" ] || D7_BAD="$D7_BAD [$u-missing]"
    done
    if [ -z "$D7_BAD" ]; then
        pass "D7 canonical phase8_backup.sh installed and identical to the repo copy; units present"
    else
        fail "D7 install drift:$D7_BAD — rerun: sudo bash phase8_step1_install.sh"
    fi
    if command -v systemctl >/dev/null 2>&1 && [ -f "$UNIT_DIR/systembuild-backup.timer" ]; then
        TSTATE="$(systemctl is-enabled systembuild-backup.timer 2>/dev/null || true)"
        if [ "$TSTATE" = "enabled" ]; then
            pass "D7 systembuild-backup.timer enabled"
        else
            fail "D7 systembuild-backup.timer is '${TSTATE:-unknown}' (want enabled)"
        fi
    else
        skip "D7 timer state — systemctl or unit absent"
    fi
fi

# ---------------------------------------------------------------- D8 Mac
if [ -z "$BACKUP_MAC" ]; then
    skip "D8 Mac offsite target unset — install /etc/systembuild/site.env (root) to enable this check"
elif timeout 15 ssh -o BatchMode=yes -o ConnectTimeout=8 "$BACKUP_MAC" true >/dev/null 2>&1; then
    pass "D8 Mac offsite reachable (BatchMode ssh)"
else
    skip "D8 Mac offsite unreachable from this identity (Remote Login / key? archive age in D5 is the authority)"
fi

echo
echo "=== VERIFY_FAILS=$FAILS (warnings=$WARNS, skipped=$SKIPS) ==="
[ "$FAILS" -eq 0 ] || exit 1
exit 0
