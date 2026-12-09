#!/usr/bin/env bash
#
# Phase 8 guardrail test — OFFLINE, NON-PRIVILEGED, STANDALONE.
#
#   bash phase8_guardrail_test.sh
#   PHASE8_ALLOW_PRE_REWRITE=1 bash phase8_guardrail_test.sh
#
# No VM, no container, no network, no root, no secret value is read or printed.
#
# PHASE8_ALLOW_PRE_REWRITE=1 — set ONLY until the M4 redaction + history rewrite
#   has landed. It downgrades G7 (LAN/VPN identifiers in the tracked tree) from
#   FAIL to WARN and prints a loud banner. Every other gate stays a hard FAIL.
#   Unset (the default, and the mode CI must use after M4) G7 is a hard FAIL.
#
# Gates:
#   G0   phase8 scripts exist and bash -n clean
#   G1   LICENSE + NOTICE exist; LICENSE is Apache-2.0; README states Apache-2.0
#   G2   no "zero embedded subtitle" claim in the docs; normalizer policy is fix 78
#        (Spanish subtitle tracks kept, other languages dropped)
#   G3   no "Not yet started (Phase 8)" left in the docs
#   G4   .gitignore covers *.db*, *.sqlite*, *.tar.gz, *.crt, *.p12, *.bak
#   G5   phase8_backup.sh: umask 077, GPG AES256 symmetric, flock, retention,
#        mktemp, scp; systemd wiring (Restart=on-failure, RestartSec=3600,
#        StartLimitIntervalSec=0, Persistent=true) and the installer ships it
#   G6   phase5_compose.yaml: every image digest-pinned (@sha256:), 9 pins; the
#        phase5 guardrail asserts the digests
#   G7   no LAN/VPN identifier in the tracked tree (see PHASE8_ALLOW_PRE_REWRITE)
#   G8   manual Step 11 covers install/passphrase/--plan/--verify/--restore-check/
#        retention/Mac prerequisites; TODO.md marks P8-C1 done
#   G9   P8-C2 offline suite tests/test_phase8_backup.py passes
#   G10  phase8_diag.sh is read-only (no git fetch/push, systemctl change, rm, sed -i)
#
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# REPO_DIR — the working tree that holds phase5_apply.sh, phase5_compose.yaml,
# phase8_backup.sh and the docs. The canonical root-owned copy of this guardrail
# lives under /usr/local/sbin/phase8, so its own directory is not the repo.
#   1. PHASE8_REPO_DIR wins, if it holds phase5_apply.sh
#   2. else the script's own directory, if it holds phase5_apply.sh
#   3. else the invoking owner's ~/Documents/SystemBuild
if [ -n "${PHASE8_REPO_DIR:-}" ] && [ -f "$PHASE8_REPO_DIR/phase5_apply.sh" ]; then
    REPO_DIR="$PHASE8_REPO_DIR"
elif [ -f "$SCRIPT_DIR/phase5_apply.sh" ]; then
    REPO_DIR="$SCRIPT_DIR"
else
    OWNER="${SUDO_USER:-${USER:-}}"
    OWNER_HOME="$(getent passwd "$OWNER" 2>/dev/null | cut -d: -f6)"
    REPO_DIR="${OWNER_HOME:-$HOME}/Documents/SystemBuild"
fi
cd "$REPO_DIR" || { echo "FATAL: cannot cd to REPO_DIR=$REPO_DIR" >&2; exit 1; }

# ---- site config (M2 batch B) ------------------------------------------------
# This guardrail is OFFLINE and NON-PRIVILEGED: when /etc/systembuild/site.env
# is absent it falls back to the tracked placeholder-only site.env.example next
# to this script. G7 then runs in STRUCTURAL mode (no hardcoded identifier
# assignment, every site-aware script references the ${VAR} form); with the
# real site config G7 value-scans the tree for the actual identifiers, built
# from the sourced values — this file never carries the identifiers itself.
SITE_ENV="${SITE_ENV:-/etc/systembuild/site.env}"
SITE_ENV_IS_EXAMPLE=0
if [ ! -r "$SITE_ENV" ] && [ -r "$SCRIPT_DIR/site.env.example" ]; then
    SITE_ENV="$SCRIPT_DIR/site.env.example"
    SITE_ENV_IS_EXAMPLE=1
fi
if [ ! -r "$SITE_ENV" ]; then
    echo "FATAL: site config not found ($SITE_ENV); run phase8_site_env.sh as root" >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$SITE_ENV"

FAILS=0
WARNS=0
pass() { echo "  [PASS] $*"; }
fail() { echo "  [FAIL] $*"; FAILS=$((FAILS + 1)); }
warn() { echo "  [WARN] $*"; WARNS=$((WARNS + 1)); }
note() { echo "  [note] $*"; }

PHASE8_SCRIPTS=(phase8_backup.sh phase8_step1_install.sh phase8_diag.sh phase8_guardrail_test.sh)
UNITS=(systembuild-backup.service systembuild-backup.timer)
DOCS_GLOB='*.md'

echo "=== Phase 8 guardrail test (static + offline) ==="

# The set of files the public tree will carry: tracked + untracked-not-ignored.
# Outside a git checkout (installed copy) the scans fall back to a fixed list.
if git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    mapfile -d '' SCAN_FILES < <(git -C "$REPO_DIR" ls-files -co --exclude-standard -z)
else
    mapfile -d '' SCAN_FILES < <(find . -path ./.git -prune -o -type f -print0 | sed -z 's|^\./||')
fi
# this guardrail necessarily names the identifiers it hunts for, so it is not scanned
SCAN_OK=()
for f in "${SCAN_FILES[@]}"; do
    [ -n "$f" ] && [ "$f" != "phase8_guardrail_test.sh" ] && [ -f "$f" ] && SCAN_OK+=("$f")
done
[ "${#SCAN_OK[@]}" -gt 0 ] || SCAN_OK=(/dev/null)

# G0 phase8 artifacts exist and parse
for f in "${PHASE8_SCRIPTS[@]}"; do
    if [ ! -f "$f" ]; then
        fail "G0 $f missing"
    elif bash -n "$f" 2>/dev/null; then
        pass "G0 $f exists, bash -n OK"
    else
        fail "G0 $f bash -n FAILED"
    fi
done
for u in "${UNITS[@]}"; do
    [ -f "$u" ] || fail "G0 $u missing"
done

# G1 licence
g1_bad=""
[ -f LICENSE ] || g1_bad="$g1_bad [LICENSE-missing]"
[ -f NOTICE ] || g1_bad="$g1_bad [NOTICE-missing]"
if [ -f LICENSE ]; then
    grep -Fq 'Apache License' LICENSE && grep -Fq 'Version 2.0, January 2004' LICENSE \
        || g1_bad="$g1_bad [LICENSE-not-Apache-2.0]"
fi
grep -Eq 'Apache-2\.0|Apache License,? (Version )?2\.0' README.md 2>/dev/null \
    || g1_bad="$g1_bad [README-no-Apache-2.0]"
if [ -z "$g1_bad" ]; then
    pass "G1 LICENSE (Apache-2.0) and NOTICE exist; README states Apache-2.0"
else
    fail "G1 licence:$g1_bad"
fi

# G2 zero-embedded claim gone; normalizer policy = fix 78
g2_bad=""
ZERO_HITS="$(grep -lniE 'zero embedded subtitle' "${SCAN_OK[@]}" 2>/dev/null | grep -E '\.md$' || true)"
[ -n "$ZERO_HITS" ] && g2_bad="$g2_bad [zero-embedded-claim: $(echo "$ZERO_HITS" | tr '\n' ' ')]"
grep -Fq 'fix 78' AGENTS.md && grep -Fq 'every other subtitle language is dropped' AGENTS.md \
    || g2_bad="$g2_bad [AGENTS-no-fix78-policy]"
grep -Fq 'FIX 78' PROJECT_MEMORY.md && grep -Fq 'keep the Spanish tracks' PROJECT_MEMORY.md \
    || g2_bad="$g2_bad [PROJECT_MEMORY-no-fix78]"
grep -Fq 'KEEP the Spanish subtitles, drop every other language' phase5_apply.sh \
    || g2_bad="$g2_bad [phase5_apply-not-fix78]"
if [ -z "$g2_bad" ]; then
    pass "G2 no 'zero embedded subtitle' claim; normalizer policy matches fix 78 (Spanish kept, others dropped)"
else
    fail "G2 subtitle policy:$g2_bad"
fi

# G3 stale phase status gone
STALE="$(grep -lF 'Not yet started (Phase 8)' "${SCAN_OK[@]}" 2>/dev/null || true)"
if [ -z "$STALE" ]; then
    pass "G3 no 'Not yet started (Phase 8)' left in the tree"
else
    fail "G3 stale status still present in: $(echo "$STALE" | tr '\n' ' ')"
fi

# G4 .gitignore coverage
g4_bad=""
for pat in '*.db*' '*.sqlite*' '*.tar.gz' '*.crt' '*.p12' '*.bak'; do
    grep -Fxq -- "$pat" .gitignore || g4_bad="$g4_bad [$pat]"
done
if [ -z "$g4_bad" ]; then
    pass "G4 .gitignore covers *.db*, *.sqlite*, *.tar.gz, *.crt, *.p12, *.bak"
else
    fail "G4 .gitignore missing:$g4_bad"
fi

# G5 backup script + unit wiring
g5_bad=""
grep -Fq 'umask 077' phase8_backup.sh || g5_bad="$g5_bad [umask-077]"
grep -Fq -- '--symmetric --cipher-algo AES256' phase8_backup.sh || g5_bad="$g5_bad [gpg-AES256-symmetric]"
grep -Fq 'flock' phase8_backup.sh || g5_bad="$g5_bad [flock]"
grep -Fq 'RETENTION_DAYS' phase8_backup.sh || g5_bad="$g5_bad [retention]"
grep -Fq 'mktemp' phase8_backup.sh || g5_bad="$g5_bad [mktemp]"
grep -Eq '(^|[[:space:]])scp -o BatchMode=yes' phase8_backup.sh || g5_bad="$g5_bad [scp]"
grep -Fxq 'Restart=on-failure' systembuild-backup.service || g5_bad="$g5_bad [Restart=on-failure]"
grep -Fxq 'RestartSec=3600' systembuild-backup.service || g5_bad="$g5_bad [RestartSec=3600]"
grep -Fxq 'StartLimitIntervalSec=0' systembuild-backup.service || g5_bad="$g5_bad [StartLimitIntervalSec=0]"
grep -Fxq 'Persistent=true' systembuild-backup.timer || g5_bad="$g5_bad [Persistent=true]"
grep -Fq 'systembuild-backup' phase8_step1_install.sh || g5_bad="$g5_bad [installer-wiring]"
if [ -z "$g5_bad" ]; then
    pass "G5 phase8_backup.sh: umask 077, GPG AES256, flock, retention, mktemp, scp; retry + timer wiring"
else
    fail "G5 backup wiring:$g5_bad"
fi

# G6 digest pins
IMG_LINES="$(grep -cE '^[[:space:]]+image:' phase5_compose.yaml || true)"
PIN_LINES="$(grep -cE '^[[:space:]]+image:[[:space:]]+[^[:space:]]+@sha256:[0-9a-f]{64}' phase5_compose.yaml || true)"
G6_GUARD="$(grep -cF '@sha256:' phase5_guardrail_test.sh || true)"
if [ "${IMG_LINES:-0}" -eq 9 ] && [ "${PIN_LINES:-0}" -eq 9 ] && [ "${G6_GUARD:-0}" -ge 9 ]; then
    pass "G6 phase5_compose.yaml: 9/9 images pinned by @sha256:; phase5 guardrail asserts the digests"
else
    fail "G6 digest pins: image lines=${IMG_LINES:-0} pinned=${PIN_LINES:-0} (want 9/9); guardrail digest refs=${G6_GUARD:-0} (want >=9)"
fi

# G7 no LAN/VPN identifier in the tracked tree.
# M2 batch B: the hunted identifiers are no longer embedded in this file —
# with a real site.env they are built from the sourced values and the scan is
# a value scan (as before); offline (site.env.example placeholders) the scan is
# STRUCTURAL: no *.sh may hard-assign an identifier, and every site-aware
# script must reference the ${VAR} form (never a loose variable-name grep).
SITE_AWARE=(phase1_apply.sh phase2_apply.sh phase3_apply.sh phase3_env_fix.sh \
            phase4_apply.sh phase5_fix50_apply.sh phase5_fix50_verify.sh \
            phase5_step1_install.sh phase6_apply.sh phase6_step1_install.sh \
            phase7_apply.sh phase7_diag.sh phase7_step1_install.sh \
            phase8_backup.sh phase8_diag.sh phase8_step1_install.sh)
if [ "$SITE_ENV_IS_EXAMPLE" -eq 1 ]; then
    g7_bad=""
    # (a) no script hard-assigns a literal site value (dotted quad, /home/<u>,
    #     /Users/<u>) to an identifier — variable-derived defaults are fine
    g7_assign="$(grep -nE '^(LAN_IP|LAN_SUBNET|VM_IP|HOST_NAME|SITE_USER|SITE_HOME|MAC_HOST|MAC_DIR|VPN_EXIT_IP_1|VPN_EXIT_IP_2|VPN_TUNNEL_IP)=[\"'\'']?(([0-9]{1,3}\.){3}[0-9]{1,3}|/home/[A-Za-z]|/Users/[A-Za-z])' ./*.sh 2>/dev/null || true)"
    [ -n "$g7_assign" ] && g7_bad="$g7_bad [hard-assignment: $g7_assign]"
    # (b) every site-aware script references at least one identifier variable
    for f in "${SITE_AWARE[@]}"; do
        if [ ! -f "$f" ]; then
            g7_bad="$g7_bad [$f missing]"
        elif ! grep -qE '\$\{(LAN_IP|LAN_SUBNET|VM_IP|HOST_NAME|SITE_USER|SITE_HOME|MAC_HOST|MAC_DIR|VPN_[A-Z_0-9]+)' "$f"; then
            g7_bad="$g7_bad [$f: no \${VAR} reference]"
        fi
    done
    if [ -z "$g7_bad" ]; then
        pass "G7 structural: no identifier assignment; ${#SITE_AWARE[@]} site-aware scripts reference \${VAR} (offline placeholder mode)"
    else
        fail "G7 structural site-identifier check:$g7_bad"
    fi
else
    LAN_RE="$(printf '%s|%s|%s|%s|%s|%s|%s|%s@' \
        "$LAN_IP" "$VM_IP" "$VPN_EXIT_IP_1" "$VPN_EXIT_IP_2" "$VPN_TUNNEL_IP" \
        "$HOST_NAME" "$SITE_HOME" "$SITE_USER" | sed 's/[.]/\\./g')"
    G7_HITS="$(grep -IlE "$LAN_RE" "${SCAN_OK[@]}" 2>/dev/null || true)"
    if [ -z "$G7_HITS" ]; then
        pass "G7 no LAN/VPN identifier in the tracked tree (post-M4 state)"
    elif [ "${PHASE8_ALLOW_PRE_REWRITE:-0}" = "1" ]; then
        echo
        echo "  ############################################################"
        echo "  # PHASE8_ALLOW_PRE_REWRITE=1 — G7 DOWNGRADED TO WARN         #"
        echo "  # Expected until the M4 redaction + history rewrite lands.   #"
        echo "  # Do NOT publish or tag while this banner is shown.           #"
        echo "  ############################################################"
        echo
        while IFS= read -r f; do
            n="$(grep -IcE "$LAN_RE" "$f" 2>/dev/null || echo 0)"
            warn "G7 $f ($n line(s) carry a LAN/VPN identifier)"
        done <<< "$G7_HITS"
    else
        while IFS= read -r f; do
            n="$(grep -IcE "$LAN_RE" "$f" 2>/dev/null || echo 0)"
            fail "G7 $f ($n line(s) carry a LAN/VPN identifier)"
        done <<< "$G7_HITS"
        note "G7 is expected to fail until M4 (redaction + history rewrite); set PHASE8_ALLOW_PRE_REWRITE=1 to downgrade"
    fi
fi

# G8 backup docs and P8-C1 status
g8_bad=""
for needle in 'phase8_step1_install.sh' '/etc/systembuild/backup.passphrase' 'LastPass' \
              'phase8_backup.sh --plan' 'phase8_backup.sh --verify' \
              'phase8_backup.sh --restore-check' '28 days' 'Remote Login'; do
    grep -Fq -- "$needle" phase5_manual_steps.md || g8_bad="$g8_bad [manual: $needle]"
done
grep -Fq '[x] **P8-C1' TODO.md || g8_bad="$g8_bad [TODO: P8-C1 not marked done]"
if [ -z "$g8_bad" ]; then
    pass "G8 manual Step 11 covers install, passphrase, --plan/--verify/--restore-check, retention, Mac prerequisites; P8-C1 done"
else
    fail "G8 backup docs:$g8_bad"
fi

# G9 P8-C2 offline suite
if [ -f tests/test_phase8_backup.py ]; then
    if timeout 300 python3 tests/test_phase8_backup.py >/dev/null 2>&1; then
        pass "G9 tests/test_phase8_backup.py passes (fake tree, no network)"
    else
        fail "G9 tests/test_phase8_backup.py FAILED (run it directly for the traceback)"
    fi
else
    fail "G9 tests/test_phase8_backup.py missing"
fi

# G10 diag is read-only
g10_bad=""
for pat in 'git[[:space:]]+(fetch|pull|push|commit|add|reset|checkout)' \
           'systemctl[[:space:]]+(start|stop|restart|enable|disable|daemon-reload)' \
           '(^|[[:space:];&|])rm[[:space:]]' 'sed[[:space:]]+-i'; do
    if grep -qE -- "$pat" phase8_diag.sh 2>/dev/null; then
        g10_bad="$g10_bad [$pat]"
    fi
done
grep -Fq 'READ-ONLY' phase8_diag.sh || g10_bad="$g10_bad [no-READ-ONLY-marker]"
if [ -z "$g10_bad" ]; then
    pass "G10 phase8_diag.sh is read-only (no fetch/push/commit, unit changes, rm or sed -i)"
else
    fail "G10 phase8_diag.sh write-capable:$g10_bad"
fi

echo
if [ "$WARNS" -gt 0 ]; then
    echo "=== Phase 8 guardrail: VERIFY_FAILS=$FAILS (warnings=$WARNS, PHASE8_ALLOW_PRE_REWRITE=${PHASE8_ALLOW_PRE_REWRITE:-0}) ==="
else
    echo "=== Phase 8 guardrail: VERIFY_FAILS=$FAILS ==="
fi
[ "$FAILS" -eq 0 ] || exit 1
exit 0
