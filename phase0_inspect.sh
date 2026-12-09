#!/usr/bin/env bash
set -u

# Site values (M2 batch B2) come from /etc/systembuild/site.env (root:root
# 0600, gitignored; create with: sudo bash phase8_site_env.sh). This read-only
# phase-0 preflight must also work BEFORE that file exists, so missing values
# degrade to "not found" output instead of failing closed.
SITE_ENV="${SITE_ENV:-/etc/systembuild/site.env}"
[ -r "$SITE_ENV" ] && . "$SITE_ENV"

echo "=== 1. OS & KERNEL ==="
hostnamectl

echo -e "\n=== 2. CPU, VIRTUALIZATION & RAM ==="
lscpu | grep -E "Model name|Socket|Thread|NUMA|CPU\(s\)|Virtualization"
free -h
ls -la /dev/kvm 2>/dev/null || echo "/dev/kvm not present"
ls -la /dev/dri 2>/dev/null || echo "/dev/dri (GPU) not present"

echo -e "\n=== 3. STORAGE & LVM LAYOUT ==="
lsblk -f
sudo vgs
sudo lvs

echo -e "\n=== 4. NETWORK INTERFACES, PORTS & FIREWALL ==="
ip -br addr
ss -tulnp
sudo ufw status verbose

echo -e "\n=== 5. USERS & WORKSPACE ==="
if [ -n "${SITE_USER:-}" ]; then
    grep -E "^(${SITE_USER}|litellm|openclaw|mediabot):" /etc/passwd || true
else
    echo "  (SITE_USER not set — /etc/systembuild/site.env not installed yet)"
fi
ls -la "${SITE_HOME:-/nonexistent}/Documents/SystemBuild" 2>/dev/null || echo "Directory not found"
