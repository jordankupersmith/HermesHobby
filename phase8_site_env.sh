#!/usr/bin/env bash
#
# phase8_site_env.sh — install /etc/systembuild/site.env (M2 batch A).
#
# The LAN/VPN identifiers were removed from the tracked tree (public-history
# rewrite prep). The operational scripts source them from
# /etc/systembuild/site.env (root:root 0600, dir 0700, gitignored). This helper
# is the ONLY supported way to create that file.
#
# Usage (as root):
#   phase8_site_env.sh --from-env           # take values from the current env
#   phase8_site_env.sh --interactive        # prompt for each key
#   phase8_site_env.sh KEY=value ...        # explicit key=value pairs
#   phase8_site_env.sh --plan               # print target path + keys ONLY
#   --force                                 # overwrite an existing site.env
#
# Safety: never echoes values, never writes secrets, refuses placeholder
# values (HOST_LAN_IP, USERNAME, ...) so a half-filled file cannot be
# installed silently, and refuses to overwrite an existing file without
# --force. Exits non-zero on any problem.

set -uo pipefail

umask 077
SITE_DIR=/etc/systembuild
SITE_ENV="${SITE_ENV:-$SITE_DIR/site.env}"

# the keys this helper manages, in file order
KEYS=(LAN_IP LAN_SUBNET VM_IP HOST_NAME SITE_USER SITE_HOME
      MAC_USER MAC_HOST MAC_DIR VPN_EXIT_IP_1 VPN_EXIT_IP_2 VPN_TUNNEL_IP)

usage() {
    sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
}

err()  { echo "ERROR: $*" >&2; }
die()  { err "$*"; exit 1; }

# is_value_real KEY VALUE -> 0 when the value is usable, 1 when it is a
# placeholder (the exact tokens site.env.example ships, empty, or anything
# containing USERNAME). Values are NEVER printed on failure — only the key.
is_value_real() {
    local key="$1" val="$2"
    case "$val" in
        '') return 1 ;;
        *USERNAME*) return 1 ;;
        HOST_LAN_IP|HOST_LAN_SUBNET|VM_IP|HOST_NAME|SITE_USER|SITE_HOME) return 1 ;;
        MAC_USER|MAC_HOST|MAC_HOST_IP|MAC_DIR|VPN_EXIT_IP_1|VPN_EXIT_IP_2|VPN_TUNNEL_IP) return 1 ;;
        /Users/USERNAME/*|/home/USERNAME*) return 1 ;;
    esac
    # a key whose value is literally the key name is the example template echo
    [ "$val" = "$key" ] && return 1
    return 0
}

# values from --from-env, --interactive, or key=value args land here
declare -A VAL=()

FORCE=0
PLAN_ONLY=0
MODE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --plan)      PLAN_ONLY=1 ;;
        --force)     FORCE=1 ;;
        --from-env)  MODE="from-env" ;;
        --interactive|-i) MODE="interactive" ;;
        --help|-h)   usage; exit 0 ;;
        *=*)
            MODE="args"
            k="${1%%=*}"
            v="${1#*=}"
            case " ${KEYS[*]} " in
                *" $k "*) : ;;
                *) die "unknown key '$k' (managed keys: ${KEYS[*]})" ;;
            esac
            VAL["$k"]="$v"
            ;;
        *) usage >&2; die "unknown argument: $1" ;;
    esac
    shift
done

if [ "$PLAN_ONLY" -eq 1 ]; then
    echo "target : $SITE_ENV (0600 root:root, dir $SITE_DIR 0700)"
    echo "keys   :"
    for k in "${KEYS[@]}"; do
        if [ -n "${VAL[$k]+x}" ]; then
            # a key given on the command line: report presence only, never the value
            echo "  $k=value-specified-on-command-line"
        else
            echo "  $k"
        fi
    done
    exit 0
fi

[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash $0"
[ -n "$MODE" ] || { usage >&2; die "no mode given (--from-env | --interactive | KEY=value ...)"; }

# ---- collect values ---------------------------------------------------------
if [ "$MODE" = "from-env" ]; then
    for k in "${KEYS[@]}"; do
        VAL["$k"]="${!k:-}"
    done
elif [ "$MODE" = "interactive" ]; then
    for k in "${KEYS[@]}"; do
        # prompt shows the key only; the typed value is read silently
        printf '%s: ' "$k" >&2
        IFS= read -r resp || die "input closed while reading $k"
        VAL["$k"]="$resp"
    done
fi

# ---- validate BEFORE touching the filesystem --------------------------------
MISSING=0
for k in "${KEYS[@]}"; do
    v="${VAL[$k]:-}"
    if ! is_value_real "$k" "$v"; then
        err "key $k is missing or still a placeholder — refusing to install a half-filled site.env"
        MISSING=1
    fi
done
[ "$MISSING" -eq 0 ] || die "no file written; fill every key and re-run"

if [ -e "$SITE_ENV" ] && [ "$FORCE" -ne 1 ]; then
    die "$SITE_ENV already exists (use --force to overwrite)"
fi

# ---- write atomically: 0700 dir, 0600 root:root file ------------------------
install -d -m 0700 -o root -g root "$SITE_DIR"
TMP="$SITE_DIR/.site.env.new.$$"
{
    echo "# /etc/systembuild/site.env — real site identifiers (root:root 0600)"
    echo "# Created by phase8_site_env.sh on $(date -u '+%Y-%m-%dT%H:%M:%SZ')."
    echo "# NEVER commit this file (gitignored via *.env). Values are never echoed."
    for k in "${KEYS[@]}"; do
        printf '%s=%s\n' "$k" "${VAL[$k]}"
    done
} >"$TMP" || { rm -f "$TMP"; die "cannot write $TMP"; }
chown root:root "$TMP"
chmod 0600 "$TMP"
# verify the placeholder guard held before promoting (fail closed)
if ! grep -qE '^(LAN_IP|LAN_SUBNET|VM_IP)=[^#]' "$TMP" \
   || grep -qE '=(HOST_LAN_IP|HOST_LAN_SUBNET|USERNAME|VM_IP|HOST_NAME|MAC_HOST_IP|VPN_[A-Z_0-9]*)$' "$TMP"; then
    shred -u "$TMP" 2>/dev/null || rm -f "$TMP"
    die "placeholder check failed at write time — nothing installed"
fi
mv -f "$TMP" "$SITE_ENV" || { rm -f "$TMP"; die "cannot promote $TMP -> $SITE_ENV"; }
chown root:root "$SITE_ENV"
chmod 0600 "$SITE_ENV"
echo "[ok] wrote $SITE_ENV (0600 root:root) with ${#KEYS[@]} keys (values not echoed)"
