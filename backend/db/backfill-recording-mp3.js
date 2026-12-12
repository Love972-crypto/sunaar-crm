'use strict';
// ============================================================================
// One-time backfill: convert EXISTING call recordings that are still in a browser-undecodable
// format (AMR / 3GPP — uploaded before transcoding existed) to MP3, so the web player works on them
// too. New recordings are transcoded at upload (/confirm); this covers the back catalogue.
//
// Idempotent + safe to re-run: only AMR/3GPP rows are touched; an already-MP3 row is skipped, and a
// re-run finds nothing left to do. Cross-tenant (adminPool) — every UPDATE pins tenant_id.
//
// 🚩 OWNER runs ON THE SERVER, AFTER deploy (so ffmpeg-static + R2 env are present):
//     npm install            # pulls ffmpeg-static (the bundled binary)
//     node db/backfill-recording-mp3.js
// ============================================================================
const { adminPool } = require('../src/db');
const r2 = require('../src/services/r2');
const transcode = require('../src/services/transcode');
const recordingTranscode = require('../src/services/recordingTranscode');

const UNDECODABLE = [
  'audio/amr',
  'audio/amr-wb',
  'audio/3gpp',
  'audio/3gpp2',
  'video/3gpp',
  'video/3gpp2',
];

async function main() {
  if (!transcode.available()) {
    console.error('[backfill] ffmpeg-static is not installed — run `npm install` first, then re-run.');
    process.exit(1);
  }
  if (!r2.isConfigured()) {
    console.error('[backfill] R2 is not configured (R2_* env missing) — nothing to convert.');
    process.exit(1);
  }

  const { rows } = await adminPool.query(
    `SELECT tenant_id, id, storage_key, content_type, size_bytes
       FROM anvatrix.call_recordings
      WHERE status = 'active' AND lower(content_type) = ANY($1::text[])
      ORDER BY created_at`,
    [UNDECODABLE],
  );
  console.log(`[backfill] ${rows.length} AMR/3GPP recordings to convert`);

  let converted = 0;
  let skipped = 0;
  let failed = 0;
  for (const r of rows) {
    try {
      // eslint-disable-next-line no-await-in-loop
      const ok = await recordingTranscode.transcodeRecordingRow(adminPool, {
        tenantId: r.tenant_id,
        recordingId: r.id,
        storageKey: r.storage_key,
        contentType: r.content_type,
        sizeBytes: r.size_bytes,
      });
      if (ok) converted += 1;
      else skipped += 1;
    } catch (e) {
      failed += 1;
      console.warn(`[backfill]   ${r.id} failed: ${e.message}`);
    }
    process.stdout.write(`\r[backfill] converted ${converted} · skipped ${skipped} · failed ${failed}`);
  }

  console.log(`\n[backfill] done — converted ${converted}, skipped ${skipped}, failed ${failed} (idempotent; safe to re-run).`);
  await adminPool.end();
}

main().catch((e) => {
  console.error('\n[backfill] failed:', e.message);
  process.exit(1);
});
