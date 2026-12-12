#!/usr/bin/env bash
#
# Repeatable BACKEND deploy on the VPS. Run as the app user (NOT root):
#
#   bash deploy/hostinger/deploy.sh
#
# Pulls the latest code, installs prod-only deps, reloads PM2 gracefully.
#
# 🔴 It does NOT run database migrations — those are gated + owner-hand
#    (LAUNCH-RUNBOOK.md §3). Run them yourself only when a release changes the schema.
# 🔴 It does NOT build/upload the Flutter web app — that is built on your laptop and
#    pushed with deploy-web.sh (HOSTINGER-VPS-RUNBOOK.md Step 6).

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
ECOSYSTEM="$HERE/ecosystem.config.js"

echo "==> repo: $REPO_ROOT"
cd "$REPO_ROOT"

echo "==> git pull (fast-forward only)"
git pull --ff-only

echo "==> backend deps (production only)"
cd "$REPO_ROOT/backend"
npm ci --omit=dev

echo "==> reload PM2 (graceful; starts it if not yet running)"
pm2 reload "$ECOSYSTEM" --update-env || pm2 start "$ECOSYSTEM"
pm2 save

echo
echo "✅ Backend deployed. Quick check:"
echo "   curl -s http://127.0.0.1:3000/health   # liveness (no DB)"
echo "   pm2 logs anvatrix-backend --lines 50"
