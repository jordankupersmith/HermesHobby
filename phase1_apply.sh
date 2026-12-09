#!/usr/bin/env bash
# Phase 1: Host Hardening & Storage Provisioning (${HOST_NAME} from site.env,
#           Ubuntu 26.04 LTS)
# Run with:  sudo bash ${SITE_HOME}/Documents/SystemBuild/phase1_apply.sh
# Idempotent. Safe ordering: SSH allow rule is added BEFORE `ufw enable`.
set -euo pipefail

# ---- site config (M2 batch B: identifiers are NOT tracked in this file) ----
# LAN/subnet/VM/host/user values come from /etc/systembuild/site.env
# (root:root 0600, gitignored). Create it with: sudo bash phase8_site_env.sh
# This script is OPERATIONAL: it never falls back to the placeholder-only
# site.env.example — it fails closed when the real site config is absent.
SITE_ENV="${SITE_ENV:-/etc/systembuild/site.env}"
if [ ! -r "$SITE_ENV" ]; then
    echo "FATAL: site config not found ($SITE_ENV); run phase8_site_env.sh as root" >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$SITE_ENV"
# fail closed on a half-filled / placeholder site config (these are exactly the
# tokens site.env.example ships; a real file must never carry them).
for _V in LAN_IP LAN_SUBNET VM_IP HOST_NAME SITE_USER SITE_HOME; do
    eval "_VV=\${$_V:-}"
    case "$_VV" in
        ''|HOST_LAN_IP|HOST_LAN_SUBNET|VM_IP|HOST_NAME|SITE_USER|SITE_HOME|MAC_USER|MAC_HOST|MAC_HOST_IP|MAC_DIR|VPN_EXIT_IP_1|VPN_EXIT_IP_2|VPN_TUNNEL_IP|*USERNAME*)
            echo "FATAL: $_V is missing or still a placeholder in $SITE_ENV — run phase8_site_env.sh as root" >&2
            exit 1
            ;;
    esac
done
unset _V _VV

LOG="${SITE_HOME}/Documents/SystemBuild/phase1.out"
exec > >(tee "$LOG") 2>&1

say() { printf '\n>>> %s\n' "$*"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: must be run as root (use: sudo bash $0)" >&2
  exit 1
fi

# NOTE (P8-A7): this script used to copy
#   ${SITE_HOME}/.opencode/plan/PROJECT_MEMORY.md -> <repo>/PROJECT_MEMORY.md
# as step 1. That was REMOVED: the snapshot in ~/.opencode/plan is stale and
# would silently clobber the live 190 KB PROJECT_MEMORY.md log in this repo.
# PROJECT_MEMORY.md is now maintained in the repo only; never overwrite it
# from a snapshot.

###############################################################################
say "1. Enforcing SSH & home directory permissions"
###############################################################################
chmod 750 "${SITE_HOME}"
chmod 700 "${SITE_HOME}/.ssh"
chmod 600 "${SITE_HOME}/.ssh/authorized_keys"
chown "${SITE_USER}:${SITE_USER}" "${SITE_HOME}" "${SITE_HOME}/.ssh" "${SITE_HOME}/.ssh/authorized_keys"

###############################################################################
say "2. Writing /etc/ssh/sshd_config.d/01-hardening.conf (01- => first-match-wins)"
###############################################################################
install -d -m 755 /etc/ssh/sshd_config.d
# SSHEOF heredoc is UNQUOTED on purpose: the LAN address comes from site.env
# (M2 batch B) and the unit body carries no other shell-expandable text.
cat >/etc/ssh/sshd_config.d/01-hardening.conf <<SSHEOF
ListenAddress ${LAN_IP}
ListenAddress 127.0.0.1
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
X11Forwarding no
SSHEOF
chmod 644 /etc/ssh/sshd_config.d/01-hardening.conf
chown root:root /etc/ssh/sshd_config.d/01-hardening.conf

# 00-hardening.conf (pre-existing) only contains "PasswordAuthentication no" -> no conflict.
echo "--- /etc/ssh/sshd_config.d/ contents ---"
ls -l /etc/ssh/sshd_config.d/

###############################################################################
say "3. systemd drop-ins: ssh.socket / ssh.service wait for network-online.target"
# NOTE: ssh.socket is ENABLED on this host (ssh.service is disabled), i.e. sshd is
# socket-activated and therefore inherits its listeners from ssh.socket. Setting
# ListenStream= below is what actually pins sshd to ${LAN_IP} + 127.0.0.1.
###############################################################################
install -d -m 755 /etc/systemd/system/ssh.socket.d
cat >/etc/systemd/system/ssh.socket.d/listen.conf <<SOCKEOF
[Unit]
Wants=network-online.target
After=network-online.target

[Socket]
ListenStream=
ListenStream=${LAN_IP}:22
ListenStream=127.0.0.1:22
SOCKEOF

install -d -m 755 /etc/systemd/system/ssh.service.d
cat >/etc/systemd/system/ssh.service.d/wait-network.conf <<'SRVEOF'
[Unit]
Wants=network-online.target
After=network-online.target
SRVEOF

###############################################################################
say "4. Validating sshd config BEFORE restarting (abort on error)"
###############################################################################
if ! sshd -t; then
  echo "FATAL: 'sshd -t' failed - NOT restarting ssh. Fix the config and re-run." >&2
  exit 1
fi
echo "sshd -t: OK"

systemctl daemon-reload
systemctl restart ssh.socket
systemctl reload-or-restart ssh

# Give sshd a moment, then confirm it is really serving.
sleep 3
if ! systemctl is-active --quiet ssh.service; then
  echo "WARNING: ssh.service is not active. Last 30 journal lines:" >&2
  journalctl -u ssh.service -n 30 --no-pager >&2 || true
fi

###############################################################################
say "5. Configuring UFW (SSH rule added BEFORE enable - no lockout)"
###############################################################################
ufw default deny incoming
ufw default allow outgoing
ufw allow in on eno1 from "${LAN_SUBNET}" to any port 22 proto tcp comment 'SSH from Wired LAN'
ufw --force enable

###############################################################################
say "6. Creating 90G 'media' Logical Volume (NOT formatted, NOT mounted)"
###############################################################################
if lvs ubuntu-vg/media >/dev/null 2>&1; then
  echo "LV ubuntu-vg/media already exists - skipping lvcreate."
else
  lvcreate -L 90G -n media ubuntu-vg
fi

###############################################################################
say "7. VERIFICATION"
###############################################################################
echo "=== 7a. Permissions ==="
ls -ld "${SITE_HOME}" "${SITE_HOME}/.ssh" "${SITE_HOME}/.ssh/authorized_keys"

echo
echo "=== 7b. Effective sshd config ==="
sshd -T | grep -E "^(listenaddress|permitrootlogin|passwordauthentication|pubkeyauthentication|kbdinteractiveauthentication|x11forwarding)"

echo
echo "=== 7c. Listening sockets (:22) ==="
ss -tulnp | grep ":22 " || echo "(no :22 listener found!)"

echo
echo "=== 7d. ssh.socket / ssh.service status ==="
systemctl is-active ssh.socket ssh.service || true

echo
echo "=== 7e. UFW status ==="
ufw status numbered

echo
echo "=== 7f. LVM (media LV must be UNFORMATTED / UNMOUNTED) ==="
vgs
lvs
lsblk -f /dev/ubuntu-vg/media

echo
echo "=== Phase 1 apply complete ==="
