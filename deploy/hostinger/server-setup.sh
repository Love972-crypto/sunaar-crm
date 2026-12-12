#!/usr/bin/env bash
#
# One-time Hostinger VPS bootstrap for Anvatrix AI CRM.
# Installs: Node 20, PM2, nginx, certbot, ufw firewall, psql client. Creates the app
# folder. Run ONCE on a fresh Ubuntu 22.04 / 24.04 VPS.
#
#   sudo bash deploy/hostinger/server-setup.sh
#
# It does NOT clone the repo, write .env, or run migrations — those carry secrets and
# are owner-hand (see HOSTINGER-VPS-RUNBOOK.md, Steps 2–3).

set -euo pipefail

APP_DIR="/var/www/anvatrix"
# The real (non-root) user who will OWN the app folder and run PM2. When invoked via
# sudo, $SUDO_USER is your login; fall back to root only if run as root directly.
RUN_USER="${SUDO_USER:-root}"

if [ "$(id -u)" -ne 0 ]; then
  echo "✗ Run with sudo:  sudo bash deploy/hostinger/server-setup.sh"
  exit 1
fi

echo "==> [1/6] apt update + base packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl ca-certificates gnupg git rsync ufw nginx postgresql-client

echo "==> [2/6] Node.js 20 (NodeSource) — backend needs node >= 20.6"
# Idempotent: re-running just ensures the latest 20.x. setup_20.x always yields >= 20.6.
curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
apt-get install -y nodejs
echo "    node $(node -v) / npm $(npm -v)"

echo "==> [3/6] PM2 (global process manager)"
npm install -g pm2

echo "==> [4/6] certbot (Let's Encrypt + nginx plugin)"
apt-get install -y certbot python3-certbot-nginx

echo "==> [5/6] app folder: $APP_DIR  (owner: $RUN_USER)"
mkdir -p "$APP_DIR" "$APP_DIR/logs" "$APP_DIR/web"
chown -R "$RUN_USER":"$RUN_USER" "$APP_DIR"

echo "==> [6/6] firewall (ufw): allow SSH + HTTP/HTTPS, deny the rest"
ufw allow OpenSSH        >/dev/null 2>&1 || ufw allow 22/tcp
ufw allow 'Nginx Full'   >/dev/null 2>&1 || { ufw allow 80/tcp; ufw allow 443/tcp; }
ufw --force enable

echo
echo "✅ Server ready."
echo "   node:   $(node -v)"
echo "   pm2:    $(pm2 -v)"
echo "   nginx:  $(nginx -v 2>&1)"
echo
echo "Next (see HOSTINGER-VPS-RUNBOOK.md):"
echo "  Step 2 — clone the repo into $APP_DIR and create backend/.env"
echo "  Step 3 — run the LAUNCH-RUNBOOK.md §3 migrations + seeds"
echo "  Step 4 — pm2 start; Step 5 — nginx + certbot"
