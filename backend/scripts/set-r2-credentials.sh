#!/usr/bin/env bash
# Switch the backend to a (new) Cloudflare R2 account. Run on the server from backend/:
#   bash scripts/set-r2-credentials.sh <cloudflare-account-id> [bucket]
# Prompts for the R2 Access Key ID and Secret (secret is not echoed), backs up .env,
# updates the R2_* lines, restarts anvatrix-backend, then runs an upload round-trip test.
set -euo pipefail

ACCOUNT_ID="${1:-}"
BUCKET="${2:-anvatrix-files}"
if [[ ! "$ACCOUNT_ID" =~ ^[0-9a-f]{32}$ ]]; then
  echo "Usage: bash scripts/set-r2-credentials.sh <32-char cloudflare account id> [bucket]" >&2
  exit 1
fi
[ -f .env ] || { echo ".env not found — run this from the backend folder" >&2; exit 1; }

read -r -p "R2 Access Key ID: " KEY_ID
read -r -s -p "R2 Secret Access Key (hidden): " SECRET
echo
KEY_ID="$(printf '%s' "$KEY_ID" | tr -d '[:space:]')"
SECRET="$(printf '%s' "$SECRET" | tr -d '[:space:]')"
if [ "${#KEY_ID}" -ne 32 ] || [ "${#SECRET}" -ne 64 ]; then
  echo "Unexpected lengths (key ${#KEY_ID}, secret ${#SECRET}); expected 32 and 64. Nothing changed." >&2
  exit 1
fi

BACKUP=".env.bak-r2-$(date +%Y%m%d-%H%M%S)"
cp -p .env "$BACKUP"
echo "Backup saved: $BACKUP"

set_var() {
  local name="$1" value="$2" tmp
  tmp="$(mktemp)"
  grep -v "^${name}=" .env > "$tmp" || true
  printf '%s=%s\n' "$name" "$value" >> "$tmp"
  cat "$tmp" > .env
  rm -f "$tmp"
}

set_var R2_ACCOUNT_ID "$ACCOUNT_ID"
set_var R2_ENDPOINT "https://${ACCOUNT_ID}.r2.cloudflarestorage.com"
set_var R2_BUCKET "$BUCKET"
set_var R2_ACCESS_KEY_ID "$KEY_ID"
set_var R2_SECRET_ACCESS_KEY "$SECRET"
unset SECRET
echo ".env updated (R2_ACCOUNT_ID, R2_ENDPOINT, R2_BUCKET, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY)."

echo "--- upload test ---"
node scripts/r2-presign-test.js put 2>/dev/null | grep -v PRESIGNED_PUT_URL || true
node scripts/r2-presign-test.js head 2>/dev/null || true
node scripts/r2-presign-test.js delete 2>/dev/null || true

echo "--- restarting anvatrix-backend ---"
pm2 restart anvatrix-backend --update-env >/dev/null
sleep 5
pm2 ls | grep anvatrix-backend || true
echo "Done. To undo: cp $BACKUP .env && pm2 restart anvatrix-backend"
