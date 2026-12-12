// ============================================================================
// Cloudflare R2 (S3-compatible) object storage — used by the import wizard so the
// client uploads the file DIRECTLY to R2 via a presigned PUT (bytes never touch
// our app server). The backend then reads the object to detect encoding + parse.
// ============================================================================
const {
  S3Client,
  PutObjectCommand,
  GetObjectCommand,
  HeadObjectCommand,
  DeleteObjectCommand,
  CreateMultipartUploadCommand,
  UploadPartCommand,
  CompleteMultipartUploadCommand,
  AbortMultipartUploadCommand,
  ListPartsCommand,
} = require('@aws-sdk/client-s3');
const { getSignedUrl } = require('@aws-sdk/s3-request-presigner');

const { config } = require('../config');

const r2 = config.r2;

// ── Multipart tuning (Day 96 — large call-recording upload) ─────────────────
// R2/S3 reject every part EXCEPT the last if it is below 5 MiB (EntityTooSmall).
// We use 10 MiB so the slice math always clears that floor with headroom — DO NOT
// lower below 5 MiB. The threshold is the same value: a recording AT or under it
// takes the proven single-PUT path; only ABOVE it do we open a multipart session.
const MULTIPART_PART_SIZE = 10 * 1024 * 1024;
const MULTIPART_THRESHOLD_BYTES = 10 * 1024 * 1024;
const MULTIPART_MIN_PART_SIZE = 5 * 1024 * 1024;

/** True when the R2_* env is present (so routes can 503 gracefully if not). */
function isConfigured() {
  return Boolean(r2.endpoint && r2.accessKeyId && r2.secretAccessKey && r2.bucket);
}

let _client;
function client() {
  if (!isConfigured()) {
    throw new Error('R2 is not configured — set R2_ENDPOINT / R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY / R2_BUCKET in .env');
  }
  _client ??= new S3Client({
    region: r2.region || 'auto', // R2 ignores region but the SDK requires one
    endpoint: r2.endpoint,
    forcePathStyle: true, // R2 works with path-style addressing
    credentials: {
      accessKeyId: r2.accessKeyId,
      secretAccessKey: r2.secretAccessKey,
    },
    // aws-sdk v3 (>=3.729) adds a CRC32 integrity checksum to PUTs by DEFAULT.
    // For a PRESIGNED PUT to an S3-compatible store (R2) that breaks the upload:
    // the URL bakes in an empty-body checksum the real bytes won't match, and the
    // browser also trips CORS on the extra x-amz-checksum header. Only checksum
    // when the operation explicitly requires it → clean presigned PUTs.
    requestChecksumCalculation: 'WHEN_REQUIRED',
    responseChecksumValidation: 'WHEN_REQUIRED',
  });
  return _client;
}

/**
 * A presigned PUT URL so the client uploads straight to R2 (PRIVATE bucket — imports).
 * [expiresIn] seconds (default 15 min). The client must PUT with the SAME Content-Type.
 */
async function presignPut({ key, contentType, expiresIn = 900 }) {
  const cmd = new PutObjectCommand({
    Bucket: r2.bucket,
    Key: key,
    ContentType: contentType || 'application/octet-stream',
  });
  return getSignedUrl(client(), cmd, { expiresIn });
}

/**
 * A presigned PUT to the SEPARATE PUBLIC images bucket (logos/avatars). Kept apart from
 * the private import bucket so customer-import files are never publicly readable.
 */
async function presignPublicPut({ key, contentType, expiresIn = 600 }) {
  const cmd = new PutObjectCommand({
    Bucket: r2.publicBucket,
    Key: key,
    ContentType: contentType || 'application/octet-stream',
  });
  return getSignedUrl(client(), cmd, { expiresIn });
}

/** Read an object's full bytes (for encoding detection + parsing). Returns a Buffer. */
async function getObjectBytes(key) {
  const res = await client().send(
    new GetObjectCommand({ Bucket: r2.bucket, Key: key }),
  );
  const bytes = await res.Body.transformToByteArray();
  return Buffer.from(bytes);
}

/**
 * Return the private object's body without buffering it. Callers that process
 * bounded imports can compose this async-iterable body with stream.pipeline so
 * transport errors and backpressure are handled by the stream boundary.
 */
async function getObjectStream(key) {
  const res = await client().send(
    new GetObjectCommand({ Bucket: r2.bucket, Key: key }),
  );
  if (!res.Body) throw new Error('R2 object body is unavailable');
  return res.Body;
}

/** Object metadata (size, content-type) without downloading the body. */
async function headObject(key) {
  const res = await client().send(
    new HeadObjectCommand({ Bucket: r2.bucket, Key: key }),
  );
  return { size: res.ContentLength ?? null, contentType: res.ContentType ?? null };
}

/** Delete an object. S3/R2 DELETE is idempotent — a missing key still succeeds. */
async function deleteObject(key) {
  await client().send(new DeleteObjectCommand({ Bucket: r2.bucket, Key: key }));
}

// ── Multipart upload (Day 96) ───────────────────────────────────────────────
// For recordings above MULTIPART_THRESHOLD_BYTES the client splits the file into
// MULTIPART_PART_SIZE parts and PUTs each independently, so a battery-killed upload
// on a flaky mobile network is retried fresh rather than buffering the whole file
// in RAM. The UploadId returned by createMultipartUpload is the only handle to later
// complete or abort the session — it is persisted server-side (call_recordings
// .multipart_upload_id) and MUST NEVER be returned to the client.

/** Open a multipart session for [key]. Returns the R2 UploadId (server-internal). */
async function createMultipartUpload({ key, contentType }) {
  const res = await client().send(
    new CreateMultipartUploadCommand({
      Bucket: r2.bucket,
      Key: key,
      ContentType: contentType || 'application/octet-stream',
    }),
  );
  return res.UploadId;
}

/**
 * A presigned PUT URL for ONE part. Minted one part at a time (each URL's TTL
 * starts when the client requests it) so the last part of a long, slow upload
 * never expires before the client reaches it. The client must read the response
 * `ETag` header from its PUT and report it back to completeMultipartUpload.
 */
async function presignUploadPart({ key, uploadId, partNumber, expiresIn = 900 }) {
  const cmd = new UploadPartCommand({
    Bucket: r2.bucket,
    Key: key,
    UploadId: uploadId,
    PartNumber: partNumber,
  });
  return getSignedUrl(client(), cmd, { expiresIn });
}

/**
 * Assemble the uploaded parts into the final object. [parts] is [{ PartNumber, ETag }]
 * and MUST be sorted ascending by PartNumber (the caller sorts). Throws on a missing/
 * short part (EntityTooSmall / InvalidPart) or an unknown/already-completed session
 * (NoSuchUpload) — the route maps those to a client-actionable 4xx, never a 500.
 */
async function completeMultipartUpload({ key, uploadId, parts }) {
  await client().send(
    new CompleteMultipartUploadCommand({
      Bucket: r2.bucket,
      Key: key,
      UploadId: uploadId,
      MultipartUpload: { Parts: parts },
    }),
  );
  return key;
}

/**
 * Abort an in-flight multipart session, freeing the already-uploaded parts (which
 * R2 bills until aborted or reaped by the bucket lifecycle rule). The sweeper calls
 * this best-effort on reaped rows; a missing session (NoSuchUpload) is a no-op.
 */
async function abortMultipartUpload({ key, uploadId }) {
  await client().send(
    new AbortMultipartUploadCommand({ Bucket: r2.bucket, Key: key, UploadId: uploadId }),
  );
}

/** List the already committed parts of an in-flight multipart session. */
async function listMultipartParts({ key, uploadId }) {
  const parts = [];
  let marker;
  do {
    // eslint-disable-next-line no-await-in-loop
    const result = await client().send(new ListPartsCommand({
      Bucket: r2.bucket,
      Key: key,
      UploadId: uploadId,
      PartNumberMarker: marker,
      MaxParts: 1000,
    }));
    for (const part of result.Parts || []) {
      parts.push({
        part_number: Number(part.PartNumber),
        etag: part.ETag || null,
        size_bytes: part.Size == null ? null : Number(part.Size),
      });
    }
    marker = result.IsTruncated ? result.NextPartNumberMarker : undefined;
  } while (marker != null);
  return parts;
}

/** Upload [body] (Buffer/string) to the PRIVATE bucket straight from the SERVER —
 *  for bytes WE generate (e.g. an invoice PDF), as opposed to a client presigned PUT. */
async function putObjectBytes(key, body, contentType) {
  await client().send(
    new PutObjectCommand({
      Bucket: r2.bucket,
      Key: key,
      Body: body,
      ContentType: contentType || 'application/octet-stream',
    }),
  );
  return key;
}

/**
 * A presigned GET URL so a tenant can download a PRIVATE object (e.g. their invoice PDF,
 * or a call recording). Pass `responseContentDisposition: 'attachment; filename="..."'`
 * to force the browser/OEM download manager to SAVE the file instead of streaming it
 * inline (some Android OEM browsers play audio MIME types in-tab otherwise). The
 * disposition/content-type are baked into the SIGNED URL via S3 response-overrides, so
 * they can't be tampered with after signing. Caller MUST pass expiresIn explicitly for
 * short-lived links — the 3600s default is for long-lived tenant document downloads.
 */
async function presignGet({ key, expiresIn = 3600, responseContentDisposition, responseContentType }) {
  return getSignedUrl(
    client(),
    new GetObjectCommand({
      Bucket: r2.bucket,
      Key: key,
      ...(responseContentDisposition ? { ResponseContentDisposition: responseContentDisposition } : {}),
      ...(responseContentType ? { ResponseContentType: responseContentType } : {}),
    }),
    { expiresIn },
  );
}

/** True when the SEPARATE public images bucket + its base URL are BOTH configured. */
function publicConfigured() {
  return Boolean(r2.publicBucket && r2.publicBaseUrl);
}

/** The public https URL for an object [key] (via R2_PUBLIC_BASE_URL), or null if unset. */
function publicUrl(key) {
  if (!r2.publicBaseUrl) return null;
  return `${r2.publicBaseUrl.replace(/\/+$/, '')}/${String(key).replace(/^\/+/, '')}`;
}

/** Guard: a stored image URL MUST live under our public bucket — so a client can never
 *  point the tenant logo / user avatar at an arbitrary external (or javascript:) URL. */
function isOwnPublicUrl(url) {
  if (!r2.publicBaseUrl || typeof url !== 'string') return false;
  return url.startsWith(`${r2.publicBaseUrl.replace(/\/+$/, '')}/`);
}

/** STRICTER guard: a saved image URL must live under the CALLER's OWN tenant + purpose +
 *  scope path — binding it to exactly the object the caller was presigned. Keys are
 *  tenant/<tenantId>/<purpose>/<scope>/<uuid>.<ext>, so this stops a caller storing a URL
 *  that points at ANOTHER tenant's (or user's) image in the shared public bucket. */
function isOwnTenantPublicUrl(url, { tenantId, purpose, scope }) {
  if (!r2.publicBaseUrl || typeof url !== 'string') return false;
  const base = r2.publicBaseUrl.replace(/\/+$/, '');
  return url.startsWith(`${base}/tenant/${tenantId}/${purpose}/${scope}/`);
}

module.exports = {
  isConfigured, presignPut, presignPublicPut, getObjectBytes, getObjectStream,
  headObject, deleteObject,
  putObjectBytes, presignGet,
  createMultipartUpload, presignUploadPart, completeMultipartUpload, abortMultipartUpload,
  listMultipartParts,
  MULTIPART_PART_SIZE, MULTIPART_THRESHOLD_BYTES, MULTIPART_MIN_PART_SIZE,
  publicConfigured, publicUrl, isOwnPublicUrl, isOwnTenantPublicUrl,
};
