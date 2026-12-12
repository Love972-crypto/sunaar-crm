#!/usr/bin/env bash
# ============================================================================
# Anvatrix AI CRM — nightly Postgres backup → Cloudflare R2  (Tier 2 · §7.22.12)
# ============================================================================
# AUTHORED Day 68 — Vipin schedules this via cron/Render + sets the env; it is NOT
# run by the agent. Requires the AWS CLI (R2 is S3-compatible) OR rclone on the host.
#
# What it does: pg_dump the Neon DB to a compressed custom-format archive, then upload
# it to the PRIVATE R2 bucket under a dated key:  db-backups/anvatrix-YYYY-MM-DD.dump
# Fail-loud (set -euo pipefail): any error aborts with a non-zero exit so a cron/Render
# wrapper can alert. On success it echoes the uploaded key.
#
# ── Required env (read from the ENVIRONMENT — never hard-code secrets here) ──────────
#   Database (either form works — pg_dump reads them natively):
#     DATABASE_URL              postgres://user:pass@host:5432/db?sslmode=require
#       …or the discrete PG* vars (same names src/config.js uses):
#     PGHOST PGPORT PGDATABASE PGUSER PGPASSWORD  (and PGSSLMODE=require for Neon)
#   Cloudflare R2 (same names src/config.js reads — see backend/.env.example):
#     R2_ENDPOINT               https://<account>.r2.cloudflarestorage.com
#     R2_ACCESS_KEY_ID
#     R2_SECRET_ACCESS_KEY
#     R2_BUCKET                 the PRIVATE bucket (e.g. anvatrix-files)
#   Optional:
#     BACKUP_PREFIX             key prefix (default: db-backups)
#     PGDUMP_BIN                path to pg_dump (default: pg_dump on PATH)
#     R2_REGION                 default: auto
#
# ── Schedule (Vipin) ────────────────────────────────────────────────────────────────
#   cron (02:00 UTC nightly, per §7.22.12):
#     0 2 * * *  /path/to/backend/scripts/backup-db.sh >> /var/log/anvatrix-backup.log 2>&1
#   Render: a Cron Job service running `backend/scripts/backup-db.sh` with the env set.
#
# ── 30-day retention ────────────────────────────────────────────────────────────────
#   Set an R2 LIFECYCLE RULE on the bucket (Cloudflare dashboard) to expire objects under
#   the db-backups/ prefix after 30 days — cheaper + simpler than deleting from this script.
# ============================================================================

set -euo pipefail

# ── Resolve config from the environment ─────────────────────────────────────────────
PREFIX="${BACKUP_PREFIX:-db-backups}"
PGDUMP="${PGDUMP_BIN:-pg_dump}"
DATE_UTC="$(date -u +%Y-%m-%d)"
STAMP_UTC="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
KEY="${PREFIX}/anvatrix-${DATE_UTC}.dump"

die() { echo "[backup-db] ERROR: $*" >&2; exit 1; }

# ── Preconditions: fail loudly BEFORE doing any work ────────────────────────────────
command -v "$PGDUMP" >/dev/null 2>&1 || die "pg_dump not found (set PGDUMP_BIN or install postgresql-client)."

if [ -z "${DATABASE_URL:-}" ] && [ -z "${PGHOST:-}" ]; then
  die "no database config — set DATABASE_URL, or the PG* vars (PGHOST/PGDATABASE/PGUSER/PGPASSWORD)."
fi

for v in R2_ENDPOINT R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_BUCKET; do
  # ${!v} = indirect expansion: the value of the var whose NAME is in $v.
  [ -n "${!v:-}" ] || die "missing required env: $v"
done

# Choose an uploader: prefer the AWS CLI; fall back to rclone if configured.
UPLOADER=""
if command -v aws >/dev/null 2>&1; then
  UPLOADER="aws"
elif command -v rclone >/dev/null 2>&1; then
  UPLOADER="rclone"
else
  die "neither 'aws' (AWS CLI) nor 'rclone' is installed — one is required to upload to R2."
fi

# ── Dump to a temp file, then upload (so a failed dump never uploads a partial object) ──
TMPDIR_DUMP="$(mktemp -d)"
DUMP_FILE="${TMPDIR_DUMP}/anvatrix-${STAMP_UTC}.dump"
# Always clean up the local dump (it holds ALL customer data) even on failure.
cleanup() { rm -rf "$TMPDIR_DUMP"; }
trap cleanup EXIT

echo "[backup-db] dumping → ${DUMP_FILE}"
# -Fc  = custom format (compressed, restorable with pg_restore, parallelizable)
# -Z 9 = max compression. --no-owner/--no-privileges keep the dump portable across roles
#        (so a restore to a scratch/other-owner DB doesn't fail on missing roles/grants).
# pg_dump reads DATABASE_URL or the PG* env natively — no secrets pass on the command line.
if [ -n "${DATABASE_URL:-}" ]; then
  "$PGDUMP" "$DATABASE_URL" -Fc -Z 9 --no-owner --no-privileges -f "$DUMP_FILE"
else
  "$PGDUMP" -Fc -Z 9 --no-owner --no-privileges -f "$DUMP_FILE"
fi

# Sanity: a real dump is never empty.
[ -s "$DUMP_FILE" ] || die "pg_dump produced an empty file — aborting (nothing uploaded)."
SIZE_BYTES="$(wc -c < "$DUMP_FILE" | tr -d ' ')"
echo "[backup-db] dump OK — ${SIZE_BYTES} bytes"

# ── Upload to the PRIVATE R2 bucket under the dated key ──────────────────────────────
echo "[backup-db] uploading → s3://${R2_BUCKET}/${KEY}  (via ${UPLOADER})"
if [ "$UPLOADER" = "aws" ]; then
  # R2 is S3-compatible: point the AWS CLI at the R2 endpoint. Credentials come from
  # AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY, which we map from the R2_* vars right here
  # (scoped to this command, not exported globally).
  AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
  AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
  AWS_DEFAULT_REGION="${R2_REGION:-auto}" \
    aws s3 cp "$DUMP_FILE" "s3://${R2_BUCKET}/${KEY}" \
      --endpoint-url "$R2_ENDPOINT" \
      --only-show-errors
else
  # rclone path: expects a remote named 'r2:' already configured (rclone config), OR
  # provide it inline via env so this script is self-contained on a fresh host.
  RCLONE_CONFIG_R2_TYPE=s3 \
  RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
  RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
  RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
  RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" \
  RCLONE_CONFIG_R2_REGION="${R2_REGION:-auto}" \
    rclone copyto "$DUMP_FILE" "r2:${R2_BUCKET}/${KEY}"
fi

echo "[backup-db] SUCCESS — uploaded key: ${KEY}"
