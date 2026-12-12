'use strict';

// Shared "make this recording web-playable" step — used BOTH live (at upload /confirm) and by the
// one-time backfill of recordings uploaded before transcoding existed (db/backfill-recording-mp3.js).
// Converts ONLY the AMR/3GPP family (browsers can't decode it) to MP3; everything else is a no-op.

const r2 = require('./r2');
const transcode = require('./transcode');

// ~12 MB — an AMR/3GPP call far longer than any real call; bounds download+ffmpeg time so a stray
// huge file can't stall the request it runs in.
const MAX_BYTES = 12 * 1024 * 1024;

/**
 * Transcode one ACTIVE recording's AMR/3GPP object to MP3 and repoint its row at the new object.
 * Idempotent and safe to re-run: a row that is already a web-playable format is skipped.
 *
 * @param {import('pg').Pool|import('pg').PoolClient} db a DB handle (the RLS request pool live, or
 *   the adminPool for the cross-tenant backfill — the UPDATE always pins tenant_id explicitly).
 * @returns {Promise<boolean>} true if it converted, false if skipped (decodable / oversized /
 *   ffmpeg unavailable). Throws only on an unexpected R2/ffmpeg/db error (the caller logs it).
 */
async function transcodeRecordingRow(
  db,
  { tenantId, recordingId, storageKey, contentType, sizeBytes },
) {
  if (!transcode.isBrowserUndecodable(contentType) || !transcode.available()) return false;
  if (sizeBytes && sizeBytes > MAX_BYTES) return false;

  const mp3 = await transcode.toMp3(await r2.getObjectBytes(storageKey));
  const mp3Key = `${storageKey.replace(/\.[^./]+$/, '')}.mp3`;
  await r2.putObjectBytes(mp3Key, mp3, 'audio/mpeg');
  await db.query(
    `UPDATE anvatrix.call_recordings
        SET storage_key = $3,
            content_type = 'audio/mpeg',
            size_bytes = $4,
            file_name = regexp_replace(file_name, '\\.[^.]+$', '.mp3'),
            updated_at = now()
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, recordingId, mp3Key, mp3.length],
  );
  // Reclaim the original object (best-effort) once the row points at the MP3.
  if (mp3Key !== storageKey) await r2.deleteObject(storageKey).catch(() => {});
  return true;
}

module.exports = { transcodeRecordingRow, MAX_BYTES };
