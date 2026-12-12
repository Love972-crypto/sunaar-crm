#!/usr/bin/env bash
# ============================================================================
# Anvatrix AI CRM — weekly off-provider mirror: Cloudflare R2 → Backblaze B2
#                    (Tier 3 cold/off-site · §7.22.12)
# ============================================================================
# AUTHORED Day 68 — NOT run by the agent.
# PREREQUISITE (Vipin): create a Backblaze B2 account + a private bucket + an application
# key, configure the rclone remotes `r2:` and `b2:`, THEN schedule this weekly. This is a
# DIFFERENT vendor from Cloudflare → true off-site protection for the "R2/Cloudflare account
# is lost" worst case.
#
# What it does: `rclone sync` the PRIVATE R2 bucket → the B2 mirror bucket. `sync` makes the
# destination MATCH the source (it can delete from B2 objects no longer in R2). It is scoped
# to whole buckets you name via env; it never touches the R2 SOURCE (read-only from R2's side).
# Fail-loud (set -euo pipefail). Echoes a summary on success.
#
# ── Required env (read from the ENVIRONMENT — never hard-code) ───────────────────────
#   R2_BUCKET            the PRIVATE R2 bucket to mirror FROM (e.g. anvatrix-files)
#   B2_BUCKET            the Backblaze B2 bucket to mirror TO (e.g. anvatrix-files-mirror)
#   Optional:
#     RCLONE_BIN         path to rclone (default: rclone on PATH)
#     MIRROR_EXTRA_FLAGS extra rclone flags (e.g. "--transfers 8 --fast-list")
#     DRY_RUN=1          add --dry-run (print what WOULD change; transfer nothing)
#   The remotes themselves (credentials/endpoints) live in rclone's own config — see the
#   setup block below. (This script does NOT take R2/B2 secrets as env; it relies on the
#   `r2:` and `b2:` remotes you configure once, so keys aren't re-typed every run.)
#
# ── ONE-TIME rclone remote setup (Vipin, run once on the host) ───────────────────────
#   1) Cloudflare R2 remote (source). In the Cloudflare dashboard create an R2 API token
#      (Object Read is enough for the source). Then `rclone config` →
#        n) New remote → name: r2 → Storage: s3 → Provider: Cloudflare
#        access_key_id     = <R2 access key id>
#        secret_access_key = <R2 secret>
#        endpoint          = https://<account>.r2.cloudflarestorage.com
#        region            = auto      (leave region blank/auto for R2)
#      Non-interactive equivalent:
#        rclone config create r2 s3 provider=Cloudflare \
#          access_key_id=<id> secret_access_key=<secret> \
#          endpoint=https://<account>.r2.cloudflarestorage.com region=auto
#
#   2) Backblaze B2 remote (destination). In Backblaze: create a bucket + an Application Key
#      scoped to it (keyID + applicationKey). Then `rclone config` →
#        n) New remote → name: b2 → Storage: b2
#        account = <B2 keyID>
#        key     = <B2 applicationKey>
#      Non-interactive equivalent (rclone's native B2 backend, NOT s3):
#        rclone config create b2 b2 account=<keyID> key=<applicationKey>
#
#   3) Verify BOTH remotes resolve before the first real run:
#        rclone lsd r2:    # should list R2 buckets
#        rclone lsd b2:    # should list B2 buckets
#
# ── Schedule (Vipin) ────────────────────────────────────────────────────────────────
#   cron (Sunday 03:00 UTC weekly, per §7.22.12):
#     0 3 * * 0  /path/to/backend/scripts/mirror-r2-b2.sh >> /var/log/anvatrix-mirror.log 2>&1
#
# ── 90-day retention ────────────────────────────────────────────────────────────────
#   Set a Backblaze B2 lifecycle rule on the mirror bucket to keep prior file versions ~90
#   days (§7.22.12 cold-tier retention). B2 keeps versions by default; tune via the bucket's
#   lifecycle settings rather than from this script.
# ============================================================================

set -euo pipefail

RCLONE="${RCLONE_BIN:-rclone}"
EXTRA="${MIRROR_EXTRA_FLAGS:-}"

die() { echo "[mirror-r2-b2] ERROR: $*" >&2; exit 1; }

# ── Preconditions: fail loudly BEFORE transferring anything ─────────────────────────
command -v "$RCLONE" >/dev/null 2>&1 || die "rclone not found (set RCLONE_BIN or install rclone)."

[ -n "${R2_BUCKET:-}" ] || die "missing required env: R2_BUCKET (the private R2 source bucket)."
[ -n "${B2_BUCKET:-}" ] || die "missing required env: B2_BUCKET (the Backblaze B2 destination bucket)."

# The remotes must already be configured (see the ONE-TIME setup block above).
"$RCLONE" listremotes | grep -qx 'r2:' || die "rclone remote 'r2:' is not configured — see the setup block in this script's header."
"$RCLONE" listremotes | grep -qx 'b2:' || die "rclone remote 'b2:' is not configured — see the setup block in this script's header."

DRY=""
if [ "${DRY_RUN:-0}" = "1" ]; then
  DRY="--dry-run"
  echo "[mirror-r2-b2] DRY_RUN=1 — no objects will be transferred or deleted."
fi

SRC="r2:${R2_BUCKET}"
DST="b2:${B2_BUCKET}"

echo "[mirror-r2-b2] $(date -u +%Y-%m-%dT%H:%M:%SZ)  syncing  ${SRC}  →  ${DST}"

# `sync` = make DST match SRC (adds/updates new objects, removes from B2 what's gone from R2).
#   --transfers 4        modest parallelism (raise via MIRROR_EXTRA_FLAGS on a fast host)
#   --checksum           compare by hash, not just size+mtime (R2↔B2 mtimes differ)
#   --b2-hard-delete OFF (default): B2 keeps prior versions → the lifecycle rule governs retention,
#                        so a sync that removes an object still leaves a recoverable version on B2.
# shellcheck disable=SC2086   # EXTRA/DRY are intentionally word-split flag lists.
"$RCLONE" sync "$SRC" "$DST" \
  --transfers 4 \
  --checksum \
  --stats-one-line \
  $DRY $EXTRA

echo "[mirror-r2-b2] SUCCESS — ${SRC} mirrored to ${DST}"
