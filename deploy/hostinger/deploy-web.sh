#!/usr/bin/env bash
#
# Build + deploy the Flutter WEB app. Run on YOUR LAPTOP (where Flutter is installed),
# NOT on the VPS — the VPS does not need the heavy Flutter SDK.
#
#   VPS=user@host bash deploy/hostinger/deploy-web.sh
#   # e.g.  VPS=root@***REDACTED***   or   VPS=anvatrix@crmapi.anvatrix.org
#   # optional error reporting:  SENTRY_DSN=https://...  VPS=user@host  bash deploy/hostinger/deploy-web.sh
#
# Requires on the laptop: flutter, rsync, ssh access to the VPS.

set -euo pipefail

VPS="${VPS:-}"
REMOTE_DIR="/var/www/anvatrix/web"

if [ -z "$VPS" ]; then
  echo "✗ Set the SSH target:  VPS=user@host bash deploy/hostinger/deploy-web.sh"
  exit 1
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$HERE/../../app" && pwd)"
cd "$APP_DIR"

echo "==> writing app/.env (FCM key only — API host is auto-resolved by core/env.dart)"
# API_BASE_URL is intentionally OMITTED: the app keys off its OWN hostname at
# runtime (crm.anvatrix.org → https://crmapi.anvatrix.org; localhost → local dev),
# so this SAME build is correct live AND the laptop is never left pinned at prod.
# FCM_VAPID_KEY is a PUBLIC key (safe to ship); same value already in the repo.
cat > .env <<'EOF'
FCM_VAPID_KEY=BG8MXRi2pklRzi70jdLmxZupddykp1EA_VnZvBb6JIHYMcLhqXCAyzn06k-1NbcmdHWpDGaLjY-trgCYCGXh1Qk
EOF

echo "==> flutter build web --release --no-web-resources-cdn"
DART_DEFINE=()
if [ -n "${SENTRY_DSN:-}" ]; then DART_DEFINE+=("--dart-define=SENTRY_DSN=$SENTRY_DSN"); fi
# --no-web-resources-cdn: SERVE CANVASKIT FROM OUR OWN ORIGIN, not gstatic.
#
# Flutter's default bootstrap fetches the renderer from
# https://www.gstatic.com/flutter-canvaskit/<engine-revision>/... and the app cannot paint its
# FIRST FRAME until that resolves. On 13-Sep-2026 that exact URL answered 404 while the local
# copy Flutter had already written into build/web/canvaskit/ sat there unused, and the app hung
# on its splash — a blank product caused by a third-party asset host. The same happens on any
# network that cannot reach gstatic, which is not hypothetical for this product's users.
#
# The bytes are in the build either way; this flag only decides who serves them.
flutter build web --release --no-web-resources-cdn "${DART_DEFINE[@]}"

# Sanity: the prod API host must be compiled into the build (the hostname-based
# auto-resolver in main.dart.js carries 'https://crmapi.anvatrix.org'). If it's
# absent the build is wrong (stale code / bad SDK) — abort before shipping.
if ! grep -rq "crmapi.anvatrix.org" build/web/ 2>/dev/null; then
  echo "✗ build/web has no reference to crmapi.anvatrix.org — auto-resolver missing? aborting upload."
  exit 1
fi

# Sanity: the build must actually be self-hosting the renderer. If the flag above is ever
# dropped, the bundle still LOOKS complete — build/web/canvaskit/ is written regardless — and
# the failure only shows up as a blank page on a machine that cannot reach gstatic. So check
# the bootstrap's own switch, not just the presence of the files.
if ! grep -q '"useLocalCanvasKit":true' build/web/flutter_bootstrap.js 2>/dev/null; then
  echo "✗ build/web/flutter_bootstrap.js does not set useLocalCanvasKit — the renderer would be"
  echo "  fetched from gstatic at runtime. Was --no-web-resources-cdn dropped? aborting upload."
  exit 1
fi
if [ ! -f build/web/canvaskit/canvaskit.js ]; then
  echo "✗ build/web/canvaskit/canvaskit.js missing — nothing to serve locally. aborting upload."
  exit 1
fi

echo "==> upload build/web → $VPS:$REMOTE_DIR  (--delete clears stale assets)"
rsync -avz --delete build/web/ "$VPS:$REMOTE_DIR/"

echo
echo "✅ Web deployed. Open https://crm.anvatrix.org and hard-refresh (Ctrl/Cmd+Shift+R)."
