// ============================================================================
// Attendance — GPS punch-in / punch-out  (§7.14 · Sprint 11, Day 52)
// ============================================================================
// Fills the Day-51 stubs with real logic. Backend-only (the Flutter hero page is Day 53).
//
// IGNORE Finalblueprint.md §7.14 pseudocode (L1806-1827): it double-subtracts grace, reads
// the DEAD shifts.late_fine_per_min, omits 'late_fined', upserts (forbidden), and uses Luxon
// (not installed). The ONLY status/fine producer is services/shiftFines.js classifyLate().
//
// Invariants: userId from req.auth (never body); all timezone date/time math in SQL via
// `AT TIME ZONE branch.timezone` with txn-stable now() (no date lib); NUMERIC coords read
// ::double precision (node-pg returns NUMERIC as a string → haversine NaN otherwise); hard
// rejects return BEFORE any write (tenantContext COMMITs on status<500); per-(tenant,user)
// advisory lock + INSERT ON CONFLICT DO NOTHING (punch-in) / guarded UPDATE (punch-out).
// Decisions (Vipin): mock GPS = HARD reject (422); no-GPS branch = HARD block (409);
// impossible-speed = SOFT flag; weekly_off reclassification is Day 56-57 (Day 52 records the
// raw classifyLate status even on a weekly-off day); overtime = apptask T4 (shift_end + 30m).
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const {
  haversineMeters, geofenceCheck, impossibleSpeed, OT_GRACE_MIN, autoCloseAtSql,
} = require('../services/attendance');
const { classifyLate, LADDER_DEFAULTS } = require('../services/shiftFines');
const eventBus = require('../services/eventBus');
const {
  CORRECTION_EVENTS, branchAdminRecipients, companyAdminRecipients, correctionMeta, notifyCorrection,
} = require('../services/notify');
const logger = require('../logger');

const router = express.Router();

// A human punches ~2×/day; 12/min is far above honest use but stops a runaway client /
// token-replay loop from exhausting the Neon pool at the 9am punch spike. Mounted AFTER auth
// so req.auth is populated for the per-user key below.
const attendanceLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 12, standardHeaders: true, legacyHeaders: false,
  // per-USER key (not IP) — a shared office NAT must not pool the whole branch into one punch bucket
  keyGenerator: (req) => req.auth?.userId ?? req.ip,
  message: { error: 'too_many_requests' },
});

// The READ endpoints (history/roster) get their OWN, higher limiter — never the punch limiter,
// or a manager's 30s-polling dashboard would 429 a real PUNCH at the 9am spike (shared office IP).
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 60, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// Columns surfaced to the employee's own history — DELIBERATELY excludes lat/lng/ip/device_id
// (DPDP + the "location only at punch time" promise); only the pre-computed distance + within
// flags are human-meaningful and non-PII. attendance_date as text → no UTC-instant off-by-one.
const ME_COLS = `id::text AS id, to_char(attendance_date,'YYYY-MM-DD') AS attendance_date, status,
  late_minutes, late_fine_amount, worked_minutes, break_minutes_actual, overtime_minutes,
  punch_in_at, punch_out_at,
  punch_in_distance_m, punch_in_within_geofence, punch_out_distance_m, punch_out_within_geofence`;
// V2 Slice A (§3.6) — additive flag columns, appended ONLY once the owner has run
// migrate-attendance-autoclose.sql (deploy-window guard: a pre-migration DB must not 42703 /me).
const V2_FLAG_COLS = ', is_auto_closed, auto_close_reason';

const gpsSchema = z.object({
  lat: z.number().min(-90).max(90),
  lng: z.number().min(-180).max(180),
  accuracy_m: z.number().nonnegative().max(10000).optional(),
  is_mock_location: z.boolean(), // REQUIRED (no default) — a missing field 400s, never fail-open
  device_id: z.string().trim().max(200).optional(),
}).strict();

// Caller's branch + shift in ONE LEFT-JOIN read (null branch/shift → distinct errors, not a
// dropped row). lat/lng ::double precision so haversine gets real numbers.
async function fetchCtx(db, userId) {
  // HRMS Phase 4 (Day 1) — LEFT JOIN the OPTIONAL per-employee attendance permissions. The table may
  // not exist yet (migration is hand-run by the owner) → guard with to_regclass and only join when
  // present, so the punch flow keeps working before the migration. ABSENT row = baseline: mobile on,
  // geofencing on, auto-punch-out off (the COALESCE defaults below reproduce today's behaviour).
  const hasPerms = (await db.query(
    "SELECT to_regclass('anvatrix.employee_attendance_settings') AS t"
  )).rows[0]?.t != null;

  const permJoin = hasPerms
    ? `LEFT JOIN anvatrix.employee_attendance_settings eas ON eas.user_id = u.id`
    : '';
  // L8 (roles/V2 cleanup): eas.auto_punch_out is DEPRECATED — no punch-flow branch ever read it
  // (the honest missing_punch_out close is global, never per-user). The DB column + PATCH
  // accept-and-ignore stay for old clients; the dead SELECT is gone. NOTE: the
  // attendance_breaks.source='auto_punch_out' value is a DIFFERENT concept (accidental
  // punch-out-tap recovery) and is deliberately untouched.
  const permCols = hasPerms
    ? `COALESCE(eas.mobile_attendance, TRUE)  AS mobile_attendance,
       COALESCE(eas.geofencing,        TRUE)  AS geofencing,`
    : `TRUE  AS mobile_attendance,
       TRUE  AS geofencing,`;

  const { rows } = await db.query(
    `SELECT u.branch_id, u.shift_id,
       b.latitude::double precision  AS lat,
       b.longitude::double precision AS lng,
       b.geofence_radius_m, COALESCE(b.timezone,'Asia/Kolkata') AS tz, b.name AS branch_name,
       ${permCols}
       s.id AS shift_row_id, s.start_time, s.end_time, s.late_grace_min,
       s.half_day_after_late_min, s.absent_after_late_min, s.late_fine_slabs, s.break_minutes
     FROM anvatrix.users u
     LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
     LEFT JOIN anvatrix.shifts   s ON s.id = u.shift_id
     ${permJoin}
     WHERE u.id = $1`,
    [userId]
  );
  return rows[0] || null;
}

// classifyLate needs a fully-populated shift (its for..of on slabs throws on undefined; bare
// `>= null` comparisons silently mis-classify). Coalesce to the documented defaults.
function safeShiftOf(ctx) {
  return {
    late_grace_min: ctx.late_grace_min ?? LADDER_DEFAULTS.late_grace_min,
    half_day_after_late_min: ctx.half_day_after_late_min ?? LADDER_DEFAULTS.half_day_after_late_min,
    absent_after_late_min: ctx.absent_after_late_min ?? LADDER_DEFAULTS.absent_after_late_min,
    late_fine_slabs: Array.isArray(ctx.late_fine_slabs) ? ctx.late_fine_slabs : [],
  };
}

const takeLock = (db, tenantId, userId) =>
  db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`att:${tenantId}:${userId}`]);

const msOf = (ts) => (ts ? new Date(ts).getTime() : null);

// ── Break helpers (HRMS break tracking) ─────────────────────────────────────────────
// The day stays ONE attendance_records header row; a break is a CHILD row + a denormalized live
// flag on the header. BOTH helpers assume the per-(tenant,user) advisory lock is already held by the
// caller (so the open-break invariant — at most one un-ended break — is serialized; the
// ux_att_breaks_one_open partial unique index is the DB-level backstop).

// Append a break to an OPEN attendance row + flip the header's live state to "on break".
// source: 'explicit' (the Break button) or 'auto_punch_out' (a punch-OUT before shift end that we
// reinterpret as a break — the accidental-punch-out recovery; the day is NOT ended).
async function startBreakTx(db, { tenantId, recordId, userId, source, lat, lng }) {
  await db.query(
    `INSERT INTO anvatrix.attendance_breaks
       (tenant_id, attendance_record_id, user_id, started_at, source, start_lat, start_lng)
     VALUES ($1,$2,$3, now(), $4, $5, $6)`,
    [tenantId, recordId, userId, source, lat, lng]
  );
  await db.query(
    `UPDATE anvatrix.attendance_records
        SET current_break_started_at = now(), updated_at = now()
      WHERE id = $1`,
    [recordId]
  );
}

// Close the ONE open break on a row (a resume punch-in, or an end-day from a break): stamp
// ended_at + duration + end GPS and FOLD the completed minutes into the header's break_minutes_actual
// (the authoritative break total worked-minutes subtracts). Returns the closed break's minutes (0 if
// there was no open break — a defensive no-op so callers can call it unconditionally).
async function closeOpenBreakTx(db, { recordId, lat, lng }) {
  const closed = (await db.query(
    `UPDATE anvatrix.attendance_breaks
        SET ended_at = now(), end_lat = $2, end_lng = $3,
            duration_minutes = GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - started_at))/60)::int),
            updated_at = now()
      WHERE attendance_record_id = $1 AND ended_at IS NULL
      RETURNING duration_minutes`,
    [recordId, lat, lng]
  )).rows[0];
  if (!closed) return 0;
  await db.query(
    `UPDATE anvatrix.attendance_records
        SET break_minutes_actual = break_minutes_actual + $2,
            current_break_started_at = NULL, updated_at = now()
      WHERE id = $1`,
    [recordId, closed.duration_minutes]
  );
  return closed.duration_minutes;
}

// ── Auto-close (auto-punch-out) rule — the SINGLE definition (services/attendance.js autoCloseAtSql)
// of when a forgotten-punch-out "expires", shared by latestOpenRow, GET /today, AND the stale sweeper
// so they can NEVER disagree. DAY shift → the branch-local date-change midnight (Vipin's "raat 12 baje");
// OVERNIGHT shift (end_time <= start_time) → the shift's real next-day end + a grace (so it's never
// closed mid-shift and never blocks the next night's punch-in). Aliased here to keep the call sites short.
const AUTO_CLOSE_AT = autoCloseAtSql;

// The latest LIVE open attendance row (punch-in set, not ended, and NOT past its auto-close midnight —
// see AUTO_CLOSE_AT). Joins the row's OWN stored shift + branch for the tz + overnight test. Past the
// auto-close instant the punch flow treats the row as "no open row" (the sweeper will absent it; the
// user punches in fresh / files a correction). Carries pin coords for end-day's impossible-speed check.
async function latestOpenRow(db, tenantId, userId) {
  return (await db.query(
    `SELECT ar.id, ar.attendance_date, ar.punch_in_at, ar.current_break_started_at,
            ar.punch_in_lat::double precision AS pin_lat, ar.punch_in_lng::double precision AS pin_lng
       FROM anvatrix.attendance_records ar
       JOIN anvatrix.branches b ON b.id = ar.branch_id
       LEFT JOIN anvatrix.shifts s ON s.id = ar.shift_id
      WHERE ar.tenant_id=$1 AND ar.user_id=$2 AND ar.punch_in_at IS NOT NULL AND ar.punch_out_at IS NULL
        AND now() < ${AUTO_CLOSE_AT('ar.attendance_date', 's.end_time', 's.start_time', 'b.timezone')}
      ORDER BY ar.punch_in_at DESC LIMIT 1`,
    [tenantId, userId]
  )).rows[0];
}

// When there is NO open row, disambiguate: a row already exists today (day ended / stale) →
// 'already_punched_out'; nothing today → 'not_punched_in_today'. Mirrors the original punch-out copy.
async function noOpenRowError(db, tenantId, userId, tz) {
  const today = (await db.query(
    `SELECT 1 FROM anvatrix.attendance_records
      WHERE tenant_id=$1 AND user_id=$2 AND attendance_date=(now() AT TIME ZONE $3)::date LIMIT 1`,
    [tenantId, userId, tz]
  )).rowCount;
  return today ? 'already_punched_out' : 'not_punched_in_today';
}

// ── POST /v1/attendance/punch-in ────────────────────────────────────────────────
router.post('/punch-in', authRequired, attendanceLimiter, tenantContext, idempotency,
  async (req, res, next) => {
    try {
      // The super_admin is the OWNER — they run the portal, they don't punch (2026-06-11).
      // Hard block even via direct API (the punch UI is already hidden for the role).
      if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_punch' });
      const parsed = gpsSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const body = parsed.data;
      if (body.is_mock_location === true) return res.status(422).json({ error: 'mock_location_detected' });

      const { tenantId, userId } = req.auth;
      const ctx = await fetchCtx(req.db, userId);
      if (!ctx) return res.status(404).json({ error: 'user_not_found' });
      // HRMS Phase 4 (Day 1) — per-employee permission gate. mobile_attendance=false blocks the mobile
      // punch (the only surface today) with a 403; an ABSENT settings row = baseline TRUE → no change.
      if (ctx.mobile_attendance === false) return res.status(403).json({ error: 'mobile_attendance_disabled' });
      if (ctx.branch_id == null) return res.status(400).json({ error: 'no_branch_assigned' });
      if (ctx.lat == null || ctx.lng == null) return res.status(409).json({ error: 'branch_not_geolocated' });
      if (ctx.shift_row_id == null) return res.status(400).json({ error: 'no_shift_assigned' });

      const distanceM = haversineMeters(body.lat, body.lng, ctx.lat, ctx.lng);
      if (!Number.isFinite(distanceM)) return res.status(409).json({ error: 'branch_not_geolocated' });
      const geo = geofenceCheck({ distanceM, accuracyM: body.accuracy_m, radiusM: ctx.geofence_radius_m });
      // HRMS Phase 4 (Day 1) — geofencing=false skips the geofence gate FOR THIS EMPLOYEE (the
      // distance is still computed + stored for the record). ABSENT row = baseline TRUE → gate enforced.
      if (ctx.geofencing !== false && !geo.within) {
        return res.status(422).json({
          error: 'outside_geofence', distance_m: distanceM,
          radius_m: ctx.geofence_radius_m, accuracy_m: body.accuracy_m ?? null,
        });
      }

      await takeLock(req.db, tenantId, userId);

      // ── Resume-from-break vs fresh punch-in vs blocked re-punch-in (HRMS break tracking) ──
      // The SAME big "PUNCH IN" button serves not_punched_in (fresh) AND on_break (resume), so this
      // endpoint is context-aware. latestOpenRow returns only a LIVE open row (not past its auto-close
      // midnight — see AUTO_CLOSE_AT); an EXPIRED forgotten-punch-out reads as "no open row" so a fresh
      // punch-in for the NEW day proceeds (the stale sweeper absents the old row).
      const openRow = await latestOpenRow(req.db, tenantId, userId);
      if (openRow) {
        if (openRow.current_break_started_at == null) {
          // Working, not on a break → a duplicate punch-in. Unchanged 409 contract.
          return res.status(409).json({ error: 'already_punched_in' });
        }
        // On a break → this punch-in RESUMES work: close the open break, fold the gap into break,
        // and report the just-ended break so the client can say "back to work — break was Xm".
        const lastBreakMin = await closeOpenBreakTx(req.db, { recordId: openRow.id, lat: body.lat, lng: body.lng });
        const hdr = (await req.db.query(
          'SELECT break_minutes_actual FROM anvatrix.attendance_records WHERE id=$1', [openRow.id]
        )).rows[0];
        await eventBus.emit(req, {
          eventType: 'attendance.break_ended', entityType: 'attendance', entityId: openRow.id,
          payload: { user_id: userId, branch_id: ctx.branch_id, break_minutes: lastBreakMin },
        });
        return res.status(200).json({
          id: String(openRow.id), state: 'punched_in', resumed: true,
          last_break_minutes: lastBreakMin, break_minutes_actual: hdr?.break_minutes_actual ?? 0,
          punch_in_at: openRow.punch_in_at, within_geofence: true, branch_name: ctx.branch_name,
        });
      }
      // No open row. If today's row is already CLOSED (punch_out_at set), the day was ended →
      // "after shift, punch-out = no re-punch-in" (Vipin's locked rule). Block a fresh punch-in.
      const closedToday = (await req.db.query(
        `SELECT 1 FROM anvatrix.attendance_records
          WHERE tenant_id=$1 AND user_id=$2 AND attendance_date=(now() AT TIME ZONE $3)::date
            AND punch_out_at IS NOT NULL LIMIT 1`,
        [tenantId, userId, ctx.tz]
      )).rowCount;
      if (closedToday) return res.status(409).json({ error: 'day_already_ended' });

      // attendance_date + RAW lateMin (overnight-aware shift-start anchor) in SQL; now() is
      // txn-stable so the date here, in the dup-check, and in the INSERT are identical.
      const t = (await req.db.query(
        `WITH p AS (
           SELECT now() AS at, (now() AT TIME ZONE $1)::date AS att_date,
                  (now() AT TIME ZONE $1)::time AS loc_t
         )
         SELECT att_date,
           GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (at -
             ((CASE WHEN $3::time < $2::time AND loc_t < $3::time
                    THEN (att_date - 1) + $2::time
                    ELSE att_date + $2::time END) AT TIME ZONE $1)
           ))/60))::int AS late_min,
           (EXTRACT(EPOCH FROM at)*1000)::bigint AS now_ms
         FROM p`,
        [ctx.tz, ctx.start_time, ctx.end_time]
      )).rows[0];

      const classified = classifyLate(t.late_min, safeShiftOf(ctx));

      // Soft impossible-speed flag vs the user's most recent COMPLETED punch (coords cast).
      const prior = (await req.db.query(
        `SELECT punch_out_at,
                punch_out_lat::double precision AS lat, punch_out_lng::double precision AS lng
           FROM anvatrix.attendance_records
          WHERE tenant_id=$1 AND user_id=$2 AND punch_out_at IS NOT NULL
          ORDER BY punch_out_at DESC LIMIT 1`,
        [tenantId, userId]
      )).rows[0];
      const spd = impossibleSpeed({
        priorLat: prior?.lat ?? null, priorLng: prior?.lng ?? null, priorAtMs: msOf(prior?.punch_out_at),
        lat: body.lat, lng: body.lng, atMs: Number(t.now_ms),
      });

      // punch_in_gps_accuracy_m is a SMALLINT (capped at 150 — schema.sql:980), but the client
      // sends a RAW float (e.g. 14.118000030517578 from Android GPS). Inserting the float made
      // Postgres reject it ("invalid input syntax for type smallint") → 500 on EVERY real-device
      // punch. Store the rounded+clamped value geofenceCheck already computed (null when absent).
      const accuracyStoredM = body.accuracy_m == null ? null : geo.clampedAccuracyM;
      const ins = await req.db.query(
        `INSERT INTO anvatrix.attendance_records
           (tenant_id, user_id, branch_id, shift_id, attendance_date,
            punch_in_at, punch_in_lat, punch_in_lng, punch_in_distance_m, punch_in_within_geofence,
            punch_in_gps_accuracy_m, punch_in_is_mock, punch_in_device_id, punch_in_ip,
            late_minutes, late_fine_amount, status, is_flagged_impossible_speed, speed_kmh_at_punch)
         VALUES ($1,$2,$3,$4,$5, now(),$6,$7,$8,TRUE, $9,FALSE,$10,$11, $12,$13,$14,$15,$16)
         ON CONFLICT (tenant_id, user_id, attendance_date) DO NOTHING
         RETURNING id, attendance_date, status, late_minutes, late_fine_amount, punch_in_at`,
        [
          tenantId, userId, ctx.branch_id, ctx.shift_row_id, t.att_date,
          body.lat, body.lng, distanceM, accuracyStoredM, body.device_id ?? null, req.ip ?? null,
          t.late_min, classified.fine, classified.status, spd.flagged, spd.speedKmh,
        ]
      );
      // ON CONFLICT DO NOTHING (never DO UPDATE — would overwrite the authoritative first punch).
      if (ins.rowCount === 0) return res.status(409).json({ error: 'already_punched_in' });

      const r = ins.rows[0];
      // Day 121 — attendance.punched_in trigger. After the 409 (already_punched_in) guard,
      // on the committed INSERT row. emit() isolates the ledger write + queues the post-commit NOTIFY.
      await eventBus.emit(req, {
        eventType: 'attendance.punched_in',
        entityType: 'attendance',
        entityId: r.id,
        payload: {
          user_id: userId, branch_id: ctx.branch_id,
          attendance_date: r.attendance_date, status: r.status, late_minutes: r.late_minutes,
        },
      });
      return res.status(201).json({
        id: String(r.id), state: 'punched_in', attendance_date: r.attendance_date, status: r.status,
        late_minutes: r.late_minutes, late_fine_amount: r.late_fine_amount, punch_in_at: r.punch_in_at,
        distance_m: distanceM, within_geofence: true, branch_name: ctx.branch_name,
        is_flagged_impossible_speed: spd.flagged,
      });
    } catch (e) { return next(e); }
  });

// ── POST /v1/attendance/punch-out ───────────────────────────────────────────────
// HRMS break tracking — a punch-OUT NEVER ends the day. While working it puts the employee ON A
// BREAK (source 'auto_punch_out'): the accidental-punch-out recovery — a fat-finger during the shift
// can't end the day or lose attendance; the next punch-IN resumes and folds the gap into break. The
// ONLY day-closer is POST /end-day (the client confirm-guards it once the shift is over — Vipin's
// locked OT rule). So this endpoint just starts a break on the open row (or 409s if not eligible).
router.post('/punch-out', authRequired, attendanceLimiter, tenantContext, idempotency,
  async (req, res, next) => {
    try {
      if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_punch' });
      const parsed = gpsSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const body = parsed.data;
      if (body.is_mock_location === true) return res.status(422).json({ error: 'mock_location_detected' });

      const { tenantId, userId } = req.auth;
      const ctx = await fetchCtx(req.db, userId);
      if (!ctx) return res.status(404).json({ error: 'user_not_found' });
      if (ctx.mobile_attendance === false) return res.status(403).json({ error: 'mobile_attendance_disabled' });
      if (ctx.branch_id == null) return res.status(400).json({ error: 'no_branch_assigned' });
      if (ctx.lat == null || ctx.lng == null) return res.status(409).json({ error: 'branch_not_geolocated' });

      // A break boundary is as geofence-strict as a punch — you start a break from the branch.
      const distanceM = haversineMeters(body.lat, body.lng, ctx.lat, ctx.lng);
      if (!Number.isFinite(distanceM)) return res.status(409).json({ error: 'branch_not_geolocated' });
      const geo = geofenceCheck({ distanceM, accuracyM: body.accuracy_m, radiusM: ctx.geofence_radius_m });
      if (ctx.geofencing !== false && !geo.within) {
        return res.status(422).json({
          error: 'outside_geofence', distance_m: distanceM,
          radius_m: ctx.geofence_radius_m, accuracy_m: body.accuracy_m ?? null,
        });
      }

      await takeLock(req.db, tenantId, userId);
      const open = await latestOpenRow(req.db, tenantId, userId);
      if (!open) return res.status(409).json({ error: await noOpenRowError(req.db, tenantId, userId, ctx.tz) });
      // Already on a break → a 2nd punch-out is a no-op (the client should be showing resume / end-day).
      if (open.current_break_started_at != null) return res.status(409).json({ error: 'already_on_break' });

      // Working → reinterpret this punch-OUT as a BREAK. The day stays OPEN.
      // The advisory lock + the current_break_started_at pre-check already serialize this; the partial
      // unique index ux_att_breaks_one_open is the last-resort guard → map its 23505 to a clean 409.
      try {
        await startBreakTx(req.db, {
          tenantId, recordId: open.id, userId, source: 'auto_punch_out', lat: body.lat, lng: body.lng,
        });
      } catch (e) {
        if (e.code === '23505') return res.status(409).json({ error: 'already_on_break' });
        throw e;
      }
      await eventBus.emit(req, {
        eventType: 'attendance.break_started', entityType: 'attendance', entityId: open.id,
        payload: { user_id: userId, branch_id: ctx.branch_id, source: 'auto_punch_out' },
      });
      const hdr = (await req.db.query(
        'SELECT break_minutes_actual, current_break_started_at FROM anvatrix.attendance_records WHERE id=$1',
        [open.id]
      )).rows[0];
      return res.status(200).json({
        id: String(open.id), state: 'on_break', source: 'auto_punch_out',
        on_break_started_at: hdr.current_break_started_at,
        break_minutes_actual: hdr.break_minutes_actual, within_geofence: true,
      });
    } catch (e) { return next(e); }
  });

// ── POST /v1/attendance/break/start — the explicit "Take a break" button ─────────────
// Same on_break state as a pre-shift punch-out, but source 'explicit' (a deliberate break). Working
// → on_break. Resume is the normal punch-IN (it detects the open break). The day stays open.
router.post('/break/start', authRequired, attendanceLimiter, tenantContext, idempotency,
  async (req, res, next) => {
    try {
      if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_punch' });
      const parsed = gpsSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const body = parsed.data;
      if (body.is_mock_location === true) return res.status(422).json({ error: 'mock_location_detected' });

      const { tenantId, userId } = req.auth;
      const ctx = await fetchCtx(req.db, userId);
      if (!ctx) return res.status(404).json({ error: 'user_not_found' });
      if (ctx.mobile_attendance === false) return res.status(403).json({ error: 'mobile_attendance_disabled' });
      if (ctx.branch_id == null) return res.status(400).json({ error: 'no_branch_assigned' });
      if (ctx.lat == null || ctx.lng == null) return res.status(409).json({ error: 'branch_not_geolocated' });

      const distanceM = haversineMeters(body.lat, body.lng, ctx.lat, ctx.lng);
      if (!Number.isFinite(distanceM)) return res.status(409).json({ error: 'branch_not_geolocated' });
      const geo = geofenceCheck({ distanceM, accuracyM: body.accuracy_m, radiusM: ctx.geofence_radius_m });
      if (ctx.geofencing !== false && !geo.within) {
        return res.status(422).json({
          error: 'outside_geofence', distance_m: distanceM,
          radius_m: ctx.geofence_radius_m, accuracy_m: body.accuracy_m ?? null,
        });
      }

      await takeLock(req.db, tenantId, userId);
      const open = await latestOpenRow(req.db, tenantId, userId);
      if (!open) return res.status(409).json({ error: await noOpenRowError(req.db, tenantId, userId, ctx.tz) });
      if (open.current_break_started_at != null) return res.status(409).json({ error: 'already_on_break' });

      // 23505 (ux_att_breaks_one_open) → clean 409, never a 500 (lock + pre-check already serialize).
      try {
        await startBreakTx(req.db, {
          tenantId, recordId: open.id, userId, source: 'explicit', lat: body.lat, lng: body.lng,
        });
      } catch (e) {
        if (e.code === '23505') return res.status(409).json({ error: 'already_on_break' });
        throw e;
      }
      await eventBus.emit(req, {
        eventType: 'attendance.break_started', entityType: 'attendance', entityId: open.id,
        payload: { user_id: userId, branch_id: ctx.branch_id, source: 'explicit' },
      });
      const hdr = (await req.db.query(
        'SELECT break_minutes_actual, current_break_started_at FROM anvatrix.attendance_records WHERE id=$1',
        [open.id]
      )).rows[0];
      return res.status(200).json({
        id: String(open.id), state: 'on_break', source: 'explicit',
        on_break_started_at: hdr.current_break_started_at,
        break_minutes_actual: hdr.break_minutes_actual, within_geofence: true,
      });
    } catch (e) { return next(e); }
  });

// ── POST /v1/attendance/end-day — the ONLY day-closer ───────────────────────────────
// Closes the open shift from EITHER 'working' or 'on_break' (an open break is closed first). Sets
// punch_out_at and computes worked_minutes = (now − punch_in) − ACTUAL break (Vipin: actual-only —
// no break ⇒ full credit), and overtime = work past (shift_end + grace) MINUS any break minutes that
// fell after shift_end (a break taken during OT is not paid as OT). The client confirm-guards this
// once the shift is over ("End day? You won't be able to punch in again today" — the locked OT rule).
router.post('/end-day', authRequired, attendanceLimiter, tenantContext, idempotency,
  async (req, res, next) => {
    try {
      if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_punch' });
      const parsed = gpsSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const body = parsed.data;
      if (body.is_mock_location === true) return res.status(422).json({ error: 'mock_location_detected' });

      const { tenantId, userId } = req.auth;
      const ctx = await fetchCtx(req.db, userId);
      if (!ctx) return res.status(404).json({ error: 'user_not_found' });
      if (ctx.mobile_attendance === false) return res.status(403).json({ error: 'mobile_attendance_disabled' });
      if (ctx.branch_id == null) return res.status(400).json({ error: 'no_branch_assigned' });
      if (ctx.lat == null || ctx.lng == null) return res.status(409).json({ error: 'branch_not_geolocated' });

      // Ending the day is as geofence-strict as the original punch-out (close only from the branch).
      const distanceM = haversineMeters(body.lat, body.lng, ctx.lat, ctx.lng);
      if (!Number.isFinite(distanceM)) return res.status(409).json({ error: 'branch_not_geolocated' });
      const geo = geofenceCheck({ distanceM, accuracyM: body.accuracy_m, radiusM: ctx.geofence_radius_m });
      if (ctx.geofencing !== false && !geo.within) {
        return res.status(422).json({
          error: 'outside_geofence', distance_m: distanceM,
          radius_m: ctx.geofence_radius_m, accuracy_m: body.accuracy_m ?? null,
        });
      }

      await takeLock(req.db, tenantId, userId);
      const open = await latestOpenRow(req.db, tenantId, userId);
      if (!open) return res.status(409).json({ error: await noOpenRowError(req.db, tenantId, userId, ctx.tz) });

      // If on a break, close it FIRST so its minutes land in break_minutes_actual before we compute worked.
      if (open.current_break_started_at != null) {
        await closeOpenBreakTx(req.db, { recordId: open.id, lat: body.lat, lng: body.lng });
      }
      const breakActual = (await req.db.query(
        'SELECT break_minutes_actual FROM anvatrix.attendance_records WHERE id=$1', [open.id]
      )).rows[0].break_minutes_actual;

      const hasShift = ctx.shift_row_id != null && ctx.start_time != null && ctx.end_time != null;
      // worked = (now − punch_in) − ACTUAL break. overtime = work past (shift_end+grace) MINUS the
      // break minutes that fell after shift_end (psb) — so OT excludes a break taken during overtime.
      // With NO breaks psb=0 and this reduces to the original OT formula (the locked OT test holds).
      const calc = (await req.db.query(
        `WITH se AS (
           SELECT CASE WHEN $5 THEN
             ((CASE WHEN $7::time <= $6::time THEN $4::date + 1 ELSE $4::date END + $7::time) AT TIME ZONE $8)
           ELSE NULL END AS shift_end_ts
         ),
         psb AS (
           SELECT COALESCE(SUM(GREATEST(0,
                    FLOOR(EXTRACT(EPOCH FROM (b.ended_at - GREATEST(b.started_at, se.shift_end_ts)))/60)::int)),0) AS mins
             FROM anvatrix.attendance_breaks b, se
            WHERE b.attendance_record_id = $9 AND b.ended_at IS NOT NULL AND se.shift_end_ts IS NOT NULL
         )
         SELECT
           GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - $1::timestamptz))/60)::int - $2) AS worked_min,
           CASE WHEN $5 THEN GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() -
             GREATEST($1::timestamptz, se.shift_end_ts)))/60)::int - psb.mins - $3) ELSE 0 END AS overtime_min,
           (EXTRACT(EPOCH FROM now())*1000)::bigint AS now_ms
           FROM se, psb`,
        [open.punch_in_at, breakActual, OT_GRACE_MIN, open.attendance_date, hasShift,
         ctx.start_time, ctx.end_time, ctx.tz, open.id]
      )).rows[0];

      const spd = impossibleSpeed({
        priorLat: open.pin_lat ?? null, priorLng: open.pin_lng ?? null, priorAtMs: msOf(open.punch_in_at),
        lat: body.lat, lng: body.lng, atMs: Number(calc.now_ms),
      });
      const accuracyStoredM = body.accuracy_m == null ? null : geo.clampedAccuracyM;
      const upd = await req.db.query(
        `UPDATE anvatrix.attendance_records SET
           punch_out_at = now(), punch_out_lat=$2, punch_out_lng=$3, punch_out_distance_m=$4,
           punch_out_within_geofence=$5, punch_out_gps_accuracy_m=$6, punch_out_is_mock=FALSE,
           punch_out_device_id=$7, punch_out_ip=$8, worked_minutes=$9, overtime_minutes=$10,
           current_break_started_at = NULL,
           is_flagged_impossible_speed = (is_flagged_impossible_speed OR $11),
           speed_kmh_at_punch = COALESCE($12, speed_kmh_at_punch), updated_at = now()
         WHERE id=$1 AND punch_out_at IS NULL
           -- Straddle-window guard: if the stale sweeper swept this row to
           -- missing_punch_out (keeping punch_out_at NULL) between latestOpenRow
           -- and here, EvalPlanQual re-checks status on the new tuple and this
           -- matches 0 rows → 409, never a punch_out_at-set-but-status-MP row.
           -- (status column is pre-migration-safe; is_auto_closed may not exist.)
           AND status NOT IN ('missing_punch_out','absent')
         RETURNING id, punch_out_at, worked_minutes, overtime_minutes, break_minutes_actual, status`,
        [open.id, body.lat, body.lng, distanceM, true, accuracyStoredM,
         body.device_id ?? null, req.ip ?? null, calc.worked_min, calc.overtime_min, spd.flagged, spd.speedKmh]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'already_punched_out' }); // race lost

      const r = upd.rows[0];
      await eventBus.emit(req, {
        eventType: 'attendance.punched_out', entityType: 'attendance', entityId: r.id,
        payload: {
          user_id: userId, branch_id: ctx.branch_id,
          worked_minutes: r.worked_minutes, overtime_minutes: r.overtime_minutes, status: r.status,
        },
      });
      return res.status(200).json({
        id: String(r.id), state: 'punched_out', punch_out_at: r.punch_out_at,
        worked_minutes: r.worked_minutes, overtime_minutes: r.overtime_minutes,
        break_minutes_actual: r.break_minutes_actual, status: r.status,
      });
    } catch (e) { return next(e); }
  });

// ── GET /v1/attendance/today — the hero page's single data source: punch STATE +
// branch geo (for the distance card) + shift times. Read-only: NO idempotency, NO advisory
// lock. State derives from the latest OPEN row (overnight-safe, mirrors punch-out), then
// today's closed row. 200 with state='not_punched_in' when none — NEVER 404.
router.get('/today', authRequired, readLimiter, tenantContext, async (req, res, next) => {
  try {
    const { tenantId, userId } = req.auth;
    const ctx = await fetchCtx(req.db, userId);
    if (!ctx) return res.status(404).json({ error: 'user_not_found' });

    const cols = `ar.attendance_date, ar.punch_in_at, ar.punch_out_at, ar.status, ar.late_minutes,
                  ar.late_fine_amount, ar.current_break_started_at, ar.break_minutes_actual`;
    let state = 'not_punched_in';
    // A still-OPEN row counts as "currently punched in / on break" ONLY until its auto-close midnight
    // (AUTO_CLOSE_AT — the date-change rule, overnight-aware). Past it the employee forgot to punch out:
    // the stale sweeper marks it absent, and here we stop surfacing it so a NEW day falls through to a
    // fresh punch-in. Uses the ROW'S OWN stored shift (JOIN) — NOT the caller's current shift — so
    // /today, latestOpenRow, and the sweeper agree on the window even after a shift reassignment.
    let row = (await req.db.query(
      `SELECT ${cols} FROM anvatrix.attendance_records ar
         JOIN anvatrix.branches b ON b.id = ar.branch_id
         LEFT JOIN anvatrix.shifts s ON s.id = ar.shift_id
        WHERE ar.tenant_id=$1 AND ar.user_id=$2 AND ar.punch_in_at IS NOT NULL AND ar.punch_out_at IS NULL
          AND now() < ${AUTO_CLOSE_AT('ar.attendance_date', 's.end_time', 's.start_time', 'b.timezone')}
        ORDER BY ar.punch_in_at DESC LIMIT 1`,
      [tenantId, userId]
    )).rows[0];
    if (row) {
      // An open row with a live break is 'on_break'; otherwise 'punched_in' (the live work clock).
      state = row.current_break_started_at != null ? 'on_break' : 'punched_in';
    } else {
      row = (await req.db.query(
        `SELECT ${cols} FROM anvatrix.attendance_records ar
          WHERE ar.tenant_id=$1 AND ar.user_id=$2 AND ar.attendance_date = (now() AT TIME ZONE $3)::date
          ORDER BY ar.punch_in_at DESC LIMIT 1`,
        [tenantId, userId, ctx.tz]
      )).rows[0];
      if (row) state = 'punched_out';
    }

    return res.json({
      state,
      branch: ctx.branch_id
        ? { name: ctx.branch_name, latitude: ctx.lat, longitude: ctx.lng, geofence_radius_m: ctx.geofence_radius_m }
        : null,
      shift: ctx.shift_row_id
        ? { start_time: ctx.start_time ? String(ctx.start_time).slice(0, 5) : null,
            end_time: ctx.end_time ? String(ctx.end_time).slice(0, 5) : null }
        : null,
      today: row
        ? { attendance_date: row.attendance_date, punch_in_at: row.punch_in_at, punch_out_at: row.punch_out_at,
            status: row.status, late_minutes: row.late_minutes, late_fine_amount: row.late_fine_amount,
            on_break_started_at: row.current_break_started_at ?? null,
            break_minutes_actual: row.break_minutes_actual ?? 0 }
        : null,
    });
  } catch (e) { return next(e); }
});

// ── GET /v1/attendance/me?month=YYYY-MM — the caller's OWN month history + summary. userId is
// from req.auth (NEVER a query param). Index-served DATE range (make_date, not EXTRACT). NO PII.
const meSchema = z.object({ month: z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/).optional() });

// Builds the month history payload ({records, summary, leave_spans, holidays}) for ONE user.
// Shared verbatim by GET /me (caller) and GET /user/:id (admin/bm view of an employee) so the
// ~45-line lh CTE lives in ONE place. tenantId is ALWAYS the caller's req.auth.tenantId; userId
// is the SUBJECT (self for /me, the target for /user/:id). `month` is a validated 'YYYY-MM'.
// records carry NO lat/lng PII (ME_COLS). Every per-user subquery binds $2=userId, so passing a
// different userId here is the only change between the two callers.
async function buildMonthHistory(db, tenantId, userId, month) {
  const [y, m] = month.split('-').map(Number);
  const span = `attendance_date >= make_date($3,$4,1) AND attendance_date < (make_date($3,$4,1) + INTERVAL '1 month')`;
  const flagCols = (await hasAutocloseCols(db)) ? V2_FLAG_COLS : '';
  const records = (await db.query(
    `SELECT ${ME_COLS}${flagCols} FROM anvatrix.attendance_records
      WHERE tenant_id=$1 AND user_id=$2 AND ${span} ORDER BY attendance_date ASC LIMIT 90`,
    [tenantId, userId, y, m]
  )).rows;
  // Mutually-exclusive buckets (present EXCLUDES late). NO absent/leave counters — no data
  // source yet (no absent-row generator; leave is a later sprint). Money summed + formatted
  // in SQL (COALESCE so an empty month → '0.00', never null).
  const summary = (await db.query(
    `SELECT COUNT(*) FILTER (WHERE status='present')::int AS present_days,
            COUNT(*) FILTER (WHERE status IN ('late','late_fined'))::int AS late_days,
            COUNT(*) FILTER (WHERE status='half_day')::int AS half_days,
            COUNT(DISTINCT attendance_date)::int AS recorded_days,
            TO_CHAR(COALESCE(SUM(late_fine_amount),0),'FM999999990.00') AS total_fine,
            COALESCE(SUM(overtime_minutes),0)::int AS overtime_minutes,
            COALESCE(SUM(break_minutes_actual),0)::int AS break_minutes
       FROM anvatrix.attendance_records
      WHERE tenant_id=$1 AND user_id=$2 AND ${span}`,
    [tenantId, userId, y, m]
  )).rows[0];

  // Read-time leave/holiday derivation (Day 64) — NO synthetic attendance rows; the calendar +
  // summary overlay approved leave + holidays at QUERY time. holiday_days = holiday dates that
  // apply to the user (company-wide OR their branch); leave_days = WORKING days (excl weekly-off
  // + holiday) covered by approved leave, a half-day counting 0.5. absent_days is deferred to
  // Day 65 (its denominator — branch-TZ today-cap + null-shift — is a separate, careful job).
  const lh = (await db.query(
    `WITH ctx AS (
       SELECT u.branch_id, COALESCE(s.weekly_off_days, ARRAY[]::int[]) AS weekly_off,
              u.date_of_joining, u.date_of_leaving,
              (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date AS branch_today
         FROM anvatrix.users u
         LEFT JOIN anvatrix.shifts s ON s.id = u.shift_id
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
        WHERE u.id = $2
     ),
     days AS (
       SELECT d::date AS day FROM generate_series(
                make_date($3,$4,1),
                (make_date($3,$4,1) + INTERVAL '1 month' - INTERVAL '1 day')::date,
                INTERVAL '1 day') d
     ),
     cls AS (
       SELECT
         EXISTS (SELECT 1 FROM anvatrix.holidays h
                  WHERE h.tenant_id=$1 AND h.date=days.day
                    AND (h.branch_id IS NULL OR (ctx.branch_id IS NOT NULL AND h.branch_id=ctx.branch_id))) AS is_holiday,
         (EXTRACT(DOW FROM days.day)::int = ANY(ctx.weekly_off)) AS is_weekly_off,
         -- "Elapsed working day the employee was actually EMPLOYED for" — clip to
         -- [date_of_joining, date_of_leaving] so a mid-month joiner's pre-DOJ days
         -- (and a leaver's post-DOL days) never count as absent. Mirrors the
         -- register matrix clip; the old GREATEST(0,...) only band-aided this.
         (days.day <= ctx.branch_today
           AND days.day >= COALESCE(ctx.date_of_joining, days.day)
           AND days.day <= COALESCE(ctx.date_of_leaving, days.day)) AS elapsed,
         EXISTS (SELECT 1 FROM anvatrix.attendance_records ar
                  WHERE ar.tenant_id=$1 AND ar.user_id=$2 AND ar.attendance_date=days.day
                    AND ar.status NOT IN ('absent','missing_punch_out')) AS has_present_record,
         (SELECT bool_and(lr.is_half_day) FROM anvatrix.leave_requests lr
            WHERE lr.tenant_id=$1 AND lr.user_id=$2 AND lr.status='approved'
              AND days.day BETWEEN lr.from_date AND lr.to_date) AS leave_half,
         -- Day 1.5 (Risk C-LEAVE-1): is the day's approved leave paid? Any covering paid leave_type
         -- ⇒ paid (bool_or, the no-dock-leaning choice); NULL/missing leave_type defaults to paid
         -- (table default is_paid=TRUE). NULL when no leave covers the day.
         (SELECT bool_or(COALESCE(lt.is_paid, TRUE)) FROM anvatrix.leave_requests lr
            LEFT JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id
           WHERE lr.tenant_id=$1 AND lr.user_id=$2 AND lr.status='approved'
              AND days.day BETWEEN lr.from_date AND lr.to_date) AS leave_paid
         FROM days, ctx
     )
     -- The 4 buckets PARTITION the elapsed working days: holiday + weekly_off (excluded) +
     -- leave + present(has_present_record) + absent. absent = an elapsed working day NOT a
     -- holiday/weekly_off, NOT covered by approved leave, with NO *non-absent* record — i.e.
     -- EITHER no punch at all OR an auto-closed forgotten-punch-out row (jobs/staleAttendanceSweeper
     -- writes status='absent', worked=0). Excluding only NON-absent records makes that swept day
     -- count here AND show red on the calendar — tile + calendar agree. GREATEST guards a late join.
     -- leave_days stays the back-compat rollup (= paid_leave_days + unpaid_leave_days), each 0.5 on
     -- a half-day per the LOCKED rule.
     SELECT COUNT(*) FILTER (WHERE is_holiday)::int AS holiday_days,
            COALESCE(SUM(CASE WHEN leave_half IS NOT NULL AND NOT is_holiday AND NOT is_weekly_off
                              THEN CASE WHEN leave_half THEN 0.5 ELSE 1 END ELSE 0 END),0)::float AS leave_days,
            COALESCE(SUM(CASE WHEN leave_half IS NOT NULL AND leave_paid AND NOT is_holiday AND NOT is_weekly_off
                              THEN CASE WHEN leave_half THEN 0.5 ELSE 1 END ELSE 0 END),0)::float AS paid_leave_days,
            COALESCE(SUM(CASE WHEN leave_half IS NOT NULL AND NOT leave_paid AND NOT is_holiday AND NOT is_weekly_off
                              THEN CASE WHEN leave_half THEN 0.5 ELSE 1 END ELSE 0 END),0)::float AS unpaid_leave_days,
            GREATEST(0, COUNT(*) FILTER (WHERE elapsed AND NOT is_holiday AND NOT is_weekly_off
                                           AND leave_half IS NULL AND NOT has_present_record))::int AS absent_days,
            -- V2 Slice A: MP days are a SUBSET of absent_days (unpaid until corrected) — this
            -- additive counter lets the app show "X missing punch-out" distinctly (§3.3).
            (SELECT COUNT(*) FROM anvatrix.attendance_records mp
              WHERE mp.tenant_id=$1 AND mp.user_id=$2
                AND mp.attendance_date BETWEEN make_date($3,$4,1)
                                           AND (make_date($3,$4,1) + INTERVAL '1 month' - INTERVAL '1 day')::date
                AND mp.status='missing_punch_out')::int AS missing_punch_out_days
       FROM cls`,
    [tenantId, userId, y, m]
  )).rows[0];
  summary.holiday_days = lh.holiday_days;
  summary.leave_days = lh.leave_days;
  summary.paid_leave_days = lh.paid_leave_days;
  summary.unpaid_leave_days = lh.unpaid_leave_days;
  summary.absent_days = lh.absent_days;
  summary.missing_punch_out_days = lh.missing_punch_out_days;

  // Approved-leave spans overlapping the month + the month's holidays — the calendar overlays
  // these onto cells (including FUTURE dates, which have no attendance row).
  const leaveSpans = (await db.query(
    `SELECT to_char(lr.from_date,'YYYY-MM-DD') AS from_date, to_char(lr.to_date,'YYYY-MM-DD') AS to_date,
            lt.key AS leave_type_key, lr.is_half_day, lr.half_day_session
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id
      WHERE lr.tenant_id=$1 AND lr.user_id=$2 AND lr.status='approved'
        AND lr.from_date < (make_date($3,$4,1) + INTERVAL '1 month')
        AND lr.to_date >= make_date($3,$4,1)
      ORDER BY lr.from_date`,
    [tenantId, userId, y, m]
  )).rows;
  const monthHolidays = (await db.query(
    `SELECT to_char(h.date,'YYYY-MM-DD') AS date, h.name, h.type
       FROM anvatrix.holidays h
       LEFT JOIN anvatrix.users u ON u.id = $2
      WHERE h.tenant_id=$1
        AND h.date >= make_date($3,$4,1) AND h.date < (make_date($3,$4,1) + INTERVAL '1 month')
        AND (h.branch_id IS NULL OR (u.branch_id IS NOT NULL AND h.branch_id = u.branch_id))
      ORDER BY h.date`,
    [tenantId, userId, y, m]
  )).rows;
  return { records, summary, leave_spans: leaveSpans, holidays: monthHolidays };
}

router.get('/me', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    const parsed = meSchema.safeParse(req.query);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
    const d = new Date();
    const month = parsed.data.month || `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
    const { tenantId, userId } = req.auth;
    const payload = await buildMonthHistory(req.db, tenantId, userId, month);
    return res.json({ month, ...payload });
  } catch (e) { return next(e); }
});

// ── GET /v1/attendance/user/:id?month=YYYY-MM — an ADMIN/branch-manager view of ONE employee's
// month history (Day 2). Identical shape to /me but for the TARGET :id (records carry no lat/lng).
// requireRole gates managers+; a manager is hard-scoped to their OWN branch (404, not 403,
// so an out-of-branch id can't be probed — mirrors users.js GET /:id L165-170). The branch guard
// runs BEFORE the heavy month queries. tenantId stays the caller's; only the subject userId differs.
router.get('/user/:id', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const { id } = req.params;
      if (!z.string().uuid().safeParse(id).success) return res.status(400).json({ error: 'invalid_id' });
      const parsed = meSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });

      const { tenantId } = req.auth;
      // RLS scopes this to the caller's tenant, so a cross-tenant id reads as not_found.
      const target = (await req.db.query(
        'SELECT id, branch_id FROM anvatrix.users WHERE id = $1',
        [id]
      )).rows[0];
      if (!target) return res.status(404).json({ error: 'not_found' });
      // manager may only read an employee in their OWN branch. The null-branch guard is
      // REQUIRED (JS `null !== null` is false): without it a branchless manager could read a
      // branchless user. 404 not 403 so it doesn't leak out-of-branch existence.
      if (
        req.auth.role === 'manager' &&
        (req.auth.branchId == null || target.branch_id !== req.auth.branchId)
      ) {
        return res.status(404).json({ error: 'not_found' });
      }

      const d = new Date();
      const month = parsed.data.month || `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
      const payload = await buildMonthHistory(req.db, tenantId, id, month);
      return res.json({ month, ...payload });
    } catch (e) { return next(e); }
  });

// ── GET /v1/attendance/branch-today?branch_id= — the branch roster (every active employee +
// their today state). manager is FORCE-scoped to their own branch (a crafted ?branch_id
// is ignored; null-branch → 400); admin/super_admin MUST pass branch_id. requireRole gates it.
const rosterSchema = z.object({ branch_id: z.string().uuid().optional() });
router.get('/branch-today', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = rosterSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const { tenantId, role, branchId: authBranchId } = req.auth;
      let branchId;
      if (role === 'manager') {
        if (authBranchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
        branchId = authBranchId; // server-forced; a crafted ?branch_id can't widen it
      } else {
        if (!parsed.data.branch_id) return res.status(400).json({ error: 'branch_id_required' });
        branchId = parsed.data.branch_id;
      }
      const branch = (await req.db.query(
        `SELECT id, name, COALESCE(timezone,'Asia/Kolkata') AS tz,
                to_char((now() AT TIME ZONE COALESCE(timezone,'Asia/Kolkata'))::date,'YYYY-MM-DD') AS today
           FROM anvatrix.branches WHERE id=$1`,
        [branchId]
      )).rows[0];
      if (!branch) return res.status(404).json({ error: 'branch_not_found' });

      // LEFT JOIN with today's date in the ON clause (in WHERE it collapses to INNER → non-punchers vanish).
      const roster = (await req.db.query(
        `SELECT u.id AS user_id, u.name,
            u.emp_code, -- Employee identity — additive: stable employee code
            CASE
              WHEN ar.id IS NOT NULL AND ar.punch_out_at IS NULL AND ar.current_break_started_at IS NOT NULL THEN 'on_break'
              WHEN ar.id IS NOT NULL AND ar.punch_out_at IS NULL THEN 'punched_in'
              WHEN ar.id IS NOT NULL THEN 'punched_out'
              WHEN EXISTS (SELECT 1 FROM anvatrix.leave_requests lr
                            WHERE lr.tenant_id=u.tenant_id AND lr.user_id=u.id AND lr.status='approved'
                              AND (now() AT TIME ZONE $2)::date BETWEEN lr.from_date AND lr.to_date) THEN 'on_leave'
              WHEN EXISTS (SELECT 1 FROM anvatrix.holidays h
                            WHERE h.tenant_id=u.tenant_id AND h.date=(now() AT TIME ZONE $2)::date
                              AND (h.branch_id IS NULL OR (u.branch_id IS NOT NULL AND h.branch_id=u.branch_id))) THEN 'on_holiday'
              WHEN EXTRACT(DOW FROM (now() AT TIME ZONE $2)::date)::int = ANY(COALESCE(s.weekly_off_days, ARRAY[]::int[])) THEN 'weekly_off'
              ELSE 'not_yet' END AS status,
            ar.punch_in_at, ar.punch_out_at, ar.current_break_started_at AS on_break_started_at,
            EXISTS (SELECT 1 FROM anvatrix.attendance_records st
                     JOIN anvatrix.branches sb ON sb.id = st.branch_id
                     LEFT JOIN anvatrix.shifts sst ON sst.id = st.shift_id
                     WHERE st.tenant_id=u.tenant_id AND st.user_id=u.id AND st.punch_out_at IS NULL
                       AND st.status NOT IN ('absent','missing_punch_out')
                       -- Stale = PAST its shared auto-close instant, not merely a prior
                       -- calendar date: an overnight-shift worker still legitimately on
                       -- shift after midnight (row date < today, but now() < auto-close)
                       -- is NOT stale. Same rule as latestOpenRow + the stale sweeper.
                       AND now() >= ${AUTO_CLOSE_AT('st.attendance_date', 'sst.end_time', 'sst.start_time', 'sb.timezone')}) AS has_stale_open
          FROM anvatrix.users u
          LEFT JOIN anvatrix.shifts s ON s.id = u.shift_id
          LEFT JOIN anvatrix.attendance_records ar
            ON ar.tenant_id=u.tenant_id AND ar.user_id=u.id
           AND ar.attendance_date = (now() AT TIME ZONE $2)::date
         WHERE u.tenant_id=$1 AND u.branch_id=$3 AND u.is_active
           AND u.role <> 'super_admin'
         ORDER BY (CASE WHEN ar.id IS NULL THEN 1 WHEN ar.punch_out_at IS NULL THEN 0 ELSE 2 END), u.name ASC`,
        [tenantId, branch.tz, branchId]
      )).rows;

      // not_yet now EXCLUDES on_leave/on_holiday/weekly_off (a manager must not chase someone who
      // is legitimately off). Read-time: a real punch wins; otherwise the day is derived.
      const counts = { in: 0, on_break: 0, not_yet: 0, done: 0, on_leave: 0, on_holiday: 0, weekly_off: 0 };
      for (const r of roster) {
        if (r.status === 'punched_in') counts.in++;
        else if (r.status === 'on_break') counts.on_break++;
        else if (r.status === 'punched_out') counts.done++;
        else if (r.status === 'on_leave') counts.on_leave++;
        else if (r.status === 'on_holiday') counts.on_holiday++;
        else if (r.status === 'weekly_off') counts.weekly_off++;
        else counts.not_yet++;
      }
      return res.json({ branch: { id: branch.id, name: branch.name }, date: branch.today, roster, counts });
    } catch (e) { return next(e); }
  });

// ════════════════════════════════════════════════════════════════════════════════
// Attendance register / muster (Sprint 13, Day 1) — the employee × calendar-day source
// + a row-wise CSV export. Shift history is additive and optional: when the history table is
// absent the register falls back to users.shift_id, preserving pre-migration tenants. Both routes reuse
// readLimiter + authRequired + tenantContext + requireRole and the manager
// force-scope guard (verbatim from /branch-today) through ONE shared scope helper so the
// export can NEVER leak another branch's CSV. branch_id is OPTIONAL for admin/super_admin
// (LOCKED-1: all-branches is the owner's real ask) — when omitted the matrix fans out over
// every in-scope branch server-side and tags each row with its `branch`.
// ════════════════════════════════════════════════════════════════════════════════

// Strict date shape (real month/day ranges) — a loose \d{4}-\d{2}-\d{2} would let 2026-13-40
// reach generate_series and 500. from/to REQUIRED (fixed columns); branch_id/employee_id optional.
const REGISTER_DATE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
// The range regex still admits IMPOSSIBLE dates (2026-02-30, 2026-04-31) which
// 500 at generate_series/::date (and abort a bulk-adjust batch). Round-trip
// through Date to reject them — shared with the bulk-adjust schemas below.
const isRealCalendarDate = (value) => {
  const parsed = new Date(`${value}T00:00:00.000Z`);
  return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
};
const registerSchema = z.object({
  from: z.string().regex(REGISTER_DATE).refine(isRealCalendarDate, 'expected a real YYYY-MM-DD date'),
  to: z.string().regex(REGISTER_DATE).refine(isRealCalendarDate, 'expected a real YYYY-MM-DD date'),
  branch_id: z.string().uuid().optional(),
  employee_id: z.string().uuid().optional(),
});
const REGISTER_MAX_SPAN_DAYS = 62; // single locked cap (LOCKED span ≤ 62)

// Inclusive day span between two 'YYYY-MM-DD' strings (UTC-anchored so DST never shifts the count).
function inclusiveDaySpan(from, to) {
  const a = Date.UTC(+from.slice(0, 4), +from.slice(5, 7) - 1, +from.slice(8, 10));
  const b = Date.UTC(+to.slice(0, 4), +to.slice(5, 7) - 1, +to.slice(8, 10));
  return Math.floor((b - a) / 86400000) + 1;
}

async function shiftHistoryTableReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.user_shift_assignments') AS t");
  return rows[0] && rows[0].t != null;
}

// ── Shared scope resolver (Day-1 step 2) — role/branch + 400/404 codes, called by BOTH
// /register and /register/export. requireRole already gated the role; this resolves WHICH
// branches the caller may read. Returns { status, error } on failure, else { branchIds } —
// a non-empty array of in-scope branch ids. The bm guard is byte-for-byte the /branch-today
// shape (crafted ?branch_id ignored; authBranchId==null → 400; the explicit null check is
// MANDATORY since JS `null !== null` is false).
async function resolveRegisterScope(req, query) {
  const { tenantId, role, branchId: authBranchId } = req.auth;
  if (role === 'manager') {
    if (authBranchId == null) return { status: 400, error: 'no_branch_assigned' };
    return { branchIds: [authBranchId] }; // server-forced; a crafted ?branch_id can't widen it
  }
  // admin / super_admin
  if (query.branch_id) {
    const found = (await req.db.query(
      'SELECT id FROM anvatrix.branches WHERE id=$1 AND tenant_id=$2',
      [query.branch_id, tenantId]
    )).rows[0];
    if (!found) return { status: 404, error: 'branch_not_found' };
    return { branchIds: [query.branch_id] };
  }
  // branch_id omitted → every in-scope branch (LOCKED-1 all-branches fan-out).
  const all = (await req.db.query(
    'SELECT id FROM anvatrix.branches WHERE tenant_id=$1 ORDER BY name ASC',
    [tenantId]
  )).rows.map((r) => r.id);
  return { branchIds: all };
}

// ── buildRegisterMatrix — the SET-BASED muster pass (Day-1 step 3). ONE query, NO per-cell
// EXISTS / correlated subquery: active non-super_admin employees in-scope CROSS JOIN a
// generate_series(from,to) of calendar days, LEFT JOIN attendance_records to read ar.status
// DIRECTLY (so FD vs HD is distinguishable — `has_present_record` boolean can't), with
// holidays / approved-leave folded in via range-joined CTEs and weekly_off from the joined
// shifts.weekly_off_days + EXTRACT(DOW). The (tenant_id, branch_id, attendance_date) index
// serves the ar join. 300 emp × 62 days ≈ 18.6k cells in ONE pass (a naive clone fires
// ~55–74k correlated subqueries → timeout).
//
// CELL PRECEDENCE (applied identically to the cell code AND the summary counter):
//   H (holiday) > WO (weekly_off) > record FD/HD (ar.status) > PL/LWP (approved leave on a
//   working day) > A (elapsed working day, no record) > blank (future / not-yet-elapsed,
//   vs the row's BRANCH-LOCAL today — never UTC). Day 1.5 (Risk C-LEAVE-1) splits leave by the
//   joined leave_type.is_paid: PL = paid leave (CL/EL etc.), LWP = unpaid Leave-Without-Pay.
//   Half-day-leave → one PL/LWP cell (a present record beats leave, so half-leave-half-present
//   shows FD/HD); a half-day leave cell counts 0.5 in paid_leave/unpaid_leave (the only fractional
//   totals — FD/HD/A/WO/H are integer cell counts). summary.leave is kept as the back-compat
//   rollup (= paid_leave + unpaid_leave) so the grid and totals ALWAYS reconcile.
async function buildRegisterMatrix(db, tenantId, branchIds, from, to, employeeId) {
  // Build the day axis in JS (stable, tz-free) — the SQL emits one cell row per (user, day).
  const days = [];
  {
    let cur = Date.UTC(+from.slice(0, 4), +from.slice(5, 7) - 1, +from.slice(8, 10));
    const end = Date.UTC(+to.slice(0, 4), +to.slice(5, 7) - 1, +to.slice(8, 10));
    while (cur <= end) {
      const d = new Date(cur);
      days.push(`${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}-${String(d.getUTCDate()).padStart(2, '0')}`);
      cur += 86400000;
    }
  }

  const hasShiftHistory = await shiftHistoryTableReady(db);
  const shiftHistoryJoin = hasShiftHistory
    ? `LEFT JOIN LATERAL (
          SELECT s.id AS shift_id, s.name AS shift_name,
                 s.start_time AS shift_start_time, s.end_time AS shift_end_time,
                 COALESCE(s.weekly_off_days, ARRAY[]::int[]) AS weekly_off_days
            FROM anvatrix.user_shift_assignments usa
            JOIN anvatrix.shifts s ON s.id = usa.shift_id AND s.tenant_id = usa.tenant_id
           WHERE usa.tenant_id = $1 AND usa.user_id = emp.user_id
             AND usa.effective_from <= d.day
           ORDER BY usa.effective_from DESC, usa.updated_at DESC, usa.created_at DESC
           LIMIT 1
        ) hist_shift ON TRUE`
    : `LEFT JOIN LATERAL (
          SELECT NULL::uuid AS shift_id, NULL::text AS shift_name,
                 NULL::time AS shift_start_time, NULL::time AS shift_end_time,
                 NULL::int[] AS weekly_off_days
        ) hist_shift ON TRUE`;

  // $1 tenant, $2 from, $3 to, $4 branchIds[], $5 employeeId (nullable).
  const { rows } = await db.query(
    `WITH emp AS (
       SELECT u.id AS user_id, u.name, u.emp_code, u.branch_id,
              u.shift_id AS current_shift_id,
              b.name AS branch_name,
              (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date AS branch_today,
              u.date_of_joining, u.date_of_leaving,
              dept.name AS department, desig.name AS designation
         FROM anvatrix.users u
         JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
         LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = u.tenant_id
         LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = u.tenant_id
        WHERE u.tenant_id = $1
          AND (u.is_active OR u.date_of_leaving BETWEEN $2::date AND $3::date)
          AND u.role <> 'super_admin'
          AND u.branch_id = ANY($4::uuid[])
          AND ($5::uuid IS NULL OR u.id = $5::uuid)
     ),
     d AS (
       SELECT gs::date AS day FROM generate_series($2::date, $3::date, INTERVAL '1 day') gs
     ),
     -- Pre-aggregated holidays for the window: which days are a holiday, company-wide OR for
     -- the given branch (one boolean per (branch, day) via a range scan, NOT per-cell).
     hol AS (
       SELECT DISTINCT h.date AS day, COALESCE(h.branch_id, b.id) AS branch_id
         FROM anvatrix.holidays h
         JOIN anvatrix.branches b ON b.tenant_id = $1 AND b.id = ANY($4::uuid[])
          AND (h.branch_id IS NULL OR h.branch_id = b.id)
        WHERE h.tenant_id = $1 AND h.date BETWEEN $2::date AND $3::date
     ),
     -- Approved-leave coverage as a (user, day) set via ONE range join (from_date<=to AND
     -- to_date>=from). Day 1.5 (Risk C-LEAVE-1): LEFT JOIN leave_types to recover is_paid so the
     -- muster emits PL (paid leave, is_paid=true) vs LWP (unpaid Leave-Without-Pay, is_paid=false)
     -- instead of collapsing every approved leave into one bucket — paid/unpaid must be separable
     -- for payroll proration. A NULL/missing leave_type defaults to paid (mirrors the table default
     -- is_paid=TRUE). Overlapping leaves on one day are folded: is_paid via bool_or (any paid leave
     -- on the day ⇒ paid, the no-dock-leaning choice), is_half via bool_and (the day is half only if
     -- EVERY covering leave is half — mirrors buildMonthHistory's leave_half at :443). A present
     -- record still wins the single display-code precedence below. The JS classifier separately
     -- recovers a paid 0.5 leave top-up when the winning code is HD.
     lv AS (
       SELECT lr.user_id, gs::date AS day,
              bool_or(COALESCE(lt.is_paid, TRUE)) AS is_paid,
              bool_and(lr.is_half_day)            AS is_half
         FROM anvatrix.leave_requests lr
         LEFT JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id
         CROSS JOIN LATERAL generate_series(
                      GREATEST(lr.from_date, $2::date),
                      LEAST(lr.to_date, $3::date), INTERVAL '1 day') gs
        WHERE lr.tenant_id = $1 AND lr.status = 'approved'
          AND lr.from_date <= $3::date AND lr.to_date >= $2::date
        GROUP BY lr.user_id, gs::date
     )
     SELECT emp.user_id, emp.name, emp.emp_code, emp.branch_id, emp.branch_name,
            emp.department, emp.designation,
            COALESCE(hist_shift.shift_id, cur_shift.id) AS shift_id,
            COALESCE(hist_shift.shift_name, cur_shift.name) AS shift_name,
            COALESCE(hist_shift.shift_start_time, cur_shift.start_time) AS shift_start_time,
            COALESCE(hist_shift.shift_end_time, cur_shift.end_time) AS shift_end_time,
            to_char(d.day,'YYYY-MM-DD') AS day,
            ar.punch_in_at, ar.punch_out_at, ar.worked_minutes, ar.break_minutes_actual,
            ar.late_fine_amount,
            -- precedence collapsed to ONE code per cell (H>WO>FD/HD>PL/LWP>A>blank). PL vs LWP is
            -- chosen by the joined leave_type's is_paid (Day 1.5 / Risk C-LEAVE-1).
            CASE
              WHEN EXISTS (SELECT 1 FROM hol WHERE hol.branch_id = emp.branch_id AND hol.day = d.day) THEN 'H'
              WHEN EXTRACT(DOW FROM d.day)::int = ANY(COALESCE(hist_shift.weekly_off_days, cur_shift.weekly_off_days, ARRAY[]::int[])) THEN 'WO'
              WHEN ar.status IN ('present','late','late_fined') THEN 'FD'
              WHEN ar.status = 'half_day' THEN 'HD'
              WHEN lv.is_paid IS TRUE  THEN 'PL'
              WHEN lv.is_paid IS FALSE THEN 'LWP'
              -- Forgot-punch-out: the sweeper set status='missing_punch_out' + left punch_out NULL.
              -- A DISTINCT 'MP' cell (register shows it, the punch-out column shows '-') that still
              -- counts as ABSENT for pay (SUMMARY_KEY.MP='absent') — unpaid until a correction supplies
              -- the real out-time. The row EXISTS (they punched in), so NO employment-window clip here.
              WHEN ar.status = 'missing_punch_out' THEN 'MP'
              -- Absent ONLY within the employment window [DOJ, last-working-day]. A past day before a
              -- mid-month joiner's DOJ (or after a leaver's last day) is a blank/non-paying cell, NOT
              -- 'A' — so summary.absent stays inside the SAME [DOJ, last-working-day] span as the
              -- DOJ-clipped divisors in buildMusterSummary (Risk: joiner/leaver under-pay). Without
              -- this clip, pre-tenure elapsed days inflate the absent count, driving paid_days
              -- negative and the proration ratio to 0 (earned_wages = 0).
              WHEN d.day <= emp.branch_today
                   AND d.day >= COALESCE(emp.date_of_joining, d.day)
                   AND d.day <= COALESCE(emp.date_of_leaving, d.day) THEN 'A'
              ELSE NULL
            END AS code,
            -- half-day flag for the matched leave cell, so the JS summary can count it as 0.5
            -- (LOCKED: half-days in leave count 0.5). NULL when the cell is not a leave cell.
            lv.is_half AS leave_half,
            lv.is_paid AS leave_is_paid
       FROM emp
       CROSS JOIN d
       ${shiftHistoryJoin}
       LEFT JOIN anvatrix.shifts cur_shift ON cur_shift.id = emp.current_shift_id AND cur_shift.tenant_id = $1
       LEFT JOIN anvatrix.attendance_records ar
         ON ar.tenant_id = $1 AND ar.user_id = emp.user_id AND ar.attendance_date = d.day
       LEFT JOIN lv ON lv.user_id = emp.user_id AND lv.day = d.day
       ORDER BY emp.name ASC, emp.user_id ASC, d.day ASC`,
    [tenantId, from, to, branchIds, employeeId ?? null]
  );

  // Fold the flat cell rows into per-employee rows. The SQL already orders by name then day,
  // so a simple group-by-on-change keeps the name ordering.
  // Day 1.5 (Risk C-LEAVE-1): the single `leave` bucket is split into paid_leave (PL) vs
  // unpaid_leave (LWP). A derived `leave` rollup (= paid_leave + unpaid_leave) is kept so existing
  // callers / the register page that only read `summary.leave` do NOT break. Leave counters honour
  // the LOCKED half-day rule: a half-day leave cell counts 0.5. The grid still emits ONE cell per
  // day, while the summary may also expose the hidden unworked 0.5 as absent and the paid half-day
  // beside an HD cell as `paid_half_day_topup`.
  const SUMMARY_KEY = { FD: 'full', HD: 'half', A: 'absent', MP: 'absent', WO: 'week_off', H: 'holiday' };
  const byUser = new Map();
  const order = [];
  for (const r of rows) {
    let row = byUser.get(r.user_id);
    if (!row) {
      row = {
        user_id: r.user_id,
        name: r.name,
        emp_code: r.emp_code,
        branch: { id: r.branch_id, name: r.branch_name },
        department: r.department,
        designation: r.designation,
        shift_id: r.shift_id,
        shift_name: r.shift_name,
        shift_start_time: r.shift_start_time,
        shift_end_time: r.shift_end_time,
        shift_ids: {},
        shift_names: {},
        shift_start_times: {},
        shift_end_times: {},
        cells: {},
        punch_in_times: {},
        punch_out_times: {},
        worked_minutes: {},
        break_minutes_actual: {},
        fine_amounts: {},
        summary: {
          full: 0, half: 0, absent: 0, week_off: 0,
          paid_leave: 0, unpaid_leave: 0, leave: 0,
          paid_half_day_topup: 0, holiday: 0,
        },
      };
      byUser.set(r.user_id, row);
      order.push(row);
    }
    if (r.shift_id != null) row.shift_ids[r.day] = r.shift_id;
    if (r.shift_name != null) row.shift_names[r.day] = r.shift_name;
    if (r.shift_start_time != null) row.shift_start_times[r.day] = r.shift_start_time;
    if (r.shift_end_time != null) row.shift_end_times[r.day] = r.shift_end_time;
    if (r.punch_in_at != null) row.punch_in_times[r.day] = r.punch_in_at;
    if (r.punch_out_at != null) row.punch_out_times[r.day] = r.punch_out_at;
    if (r.worked_minutes != null) row.worked_minutes[r.day] = Number(r.worked_minutes) || 0;
    if (r.break_minutes_actual != null) row.break_minutes_actual[r.day] = Number(r.break_minutes_actual) || 0;
    if (r.late_fine_amount != null) {
      const fine = Number(r.late_fine_amount) || 0;
      if (fine > 0) row.fine_amounts[r.day] = fine.toFixed(2);
    }
    if (r.code != null) {
      row.cells[r.day] = r.code;
      if (r.code === 'PL' || r.code === 'LWP') {
        // half-day leave cell ⇒ 0.5; full-day ⇒ 1. `leave` is kept in lockstep as the rollup.
        const inc = r.leave_half ? 0.5 : 1;
        row.summary[r.code === 'PL' ? 'paid_leave' : 'unpaid_leave'] += inc;
        row.summary.leave += inc;
        // A half-day leave with no worked half has an absent 0.5-day remainder.
        // For PL that leaves 0.5 paid; for LWP it makes the whole unworked day
        // unpaid. Keep the one-cell register display and expose the remainder
        // only in the payroll summary.
        if (r.leave_half) row.summary.absent += 0.5;
      } else {
        row.summary[SUMMARY_KEY[r.code]] += 1; // primary counter mirrors the emitted cell
        // HD wins the visual precedence over leave. Preserve that one register
        // code while recovering a paid half-day leave as the other paid 0.5.
        if (r.code === 'HD' && r.leave_is_paid === true) {
          row.summary.paid_half_day_topup += 0.5;
          row.summary.paid_leave += 0.5;
          row.summary.leave += 0.5;
        }
      }
    }
  }
  return { days, rows: order };
}

// ── GET /v1/attendance/register?from=&to=&branch_id=&employee_id= — the muster matrix.
router.get('/register', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = registerSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const { from, to, branch_id, employee_id } = parsed.data;
      // Date sanity BEFORE the heavy query (no 500 from generate_series).
      if (from > to) return res.status(400).json({ error: 'invalid_date_range' });
      if (inclusiveDaySpan(from, to) > REGISTER_MAX_SPAN_DAYS) return res.status(400).json({ error: 'range_too_large' });

      const scope = await resolveRegisterScope(req, parsed.data);
      if (scope.error) return res.status(scope.status).json({ error: scope.error });

      const matrix = await buildRegisterMatrix(req.db, req.auth.tenantId, scope.branchIds, from, to, employee_id);

      // One `branch` (the single resolved branch) when scoped to one, else the `branches` list.
      let branchField = {};
      if (scope.branchIds.length === 1) {
        const b = (await req.db.query(
          'SELECT id, name FROM anvatrix.branches WHERE id=$1 AND tenant_id=$2',
          [scope.branchIds[0], req.auth.tenantId]
        )).rows[0];
        branchField = { branch: b ? { id: b.id, name: b.name } : null };
      } else {
        const bs = (await req.db.query(
          'SELECT id, name FROM anvatrix.branches WHERE id = ANY($1::uuid[]) AND tenant_id=$2 ORDER BY name ASC',
          [scope.branchIds, req.auth.tenantId]
        )).rows;
        branchField = { branches: bs };
      }
      return res.json({ from, to, ...branchField, ...matrix });
    } catch (e) { return next(e); }
  });

// ════════════════════════════════════════════════════════════════════════════════
// Attendance corrections (Sprint 12, Day 57) — the 2-tier (branch admin → company admin)
// request/approval workflow over the Day-56 schema. Endpoints live here to reuse classifyLate,
// safeShiftOf, the overnight-aware SQL anchors, and the JWT role/branch claims. ALL state +
// the apply run on req.db (tenantContext's ONE txn) — NEVER a new client (it would lose the
// SET LOCAL tenant context). Notifications are Day 59 (zero notification code here).
// ════════════════════════════════════════════════════════════════════════════════

// tenants is RLS-FREE → an explicit WHERE id pins it. Garbage/missing JSONB → safe defaults.
// `corrections_enabled` is the Phase-4 Day-2 master switch (HR Policy screen). It is BACK-COMPAT
// by design (R8/R13): a tenant that never opens HR Policy has the key UNSET, which reads as the
// baseline `true` — self-corrections keep working exactly as before. Only an explicit `false`
// gates NEW creation (the queue + decision endpoints stay open so admins can clear the backlog).
async function correctionSettings(db, tenantId) {
  const { rows } = await db.query(
    `SELECT settings->>'correction_window_days' AS w, settings->>'correction_max_per_month' AS m,
            settings->>'corrections_enabled' AS e,
            settings->>'correction_auto_approve_max_min' AS a
       FROM anvatrix.tenants WHERE id = $1`,
    [tenantId]
  );
  const r = rows[0] || {};
  const pos = (v, dflt) => { const n = parseInt(v, 10); return Number.isFinite(n) && n > 0 ? n : dflt; };
  // Unset / null / any non-'false' value ⇒ enabled (baseline). Only the literal string 'false' disables.
  const enabled = r.e !== 'false';
  // Day-5 (B6) auto-approve threshold. UNSET / non-numeric / < 0 ⇒ NULL ⇒ auto-approve OFF (the
  // locked default — auto-approve is a per-tenant trust opt-in). 0 is a valid threshold (only an
  // EXACT-match minute-diff of 0 would auto-apply), so it is NOT coerced away like the cap/window.
  const autoMin = (() => { const n = parseInt(r.a, 10); return Number.isFinite(n) && n >= 0 ? n : null; })();
  return {
    windowDays: pos(r.w, 7),
    maxPerMonth: pos(r.m, 5),
    correctionsEnabled: enabled,
    autoApproveMaxMin: autoMin,
  };
}

// Corrections the user has CREATED this calendar month (their branch-local month boundary).
// Rejected requests COUNT toward the cap (correction-flow.md). Used by the cap gate + the live counter.
async function capUsedThisMonth(db, tenantId, userId) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS used
       FROM anvatrix.attendance_corrections c
       JOIN anvatrix.users u ON u.id = c.requested_by_user_id
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
      WHERE c.tenant_id = $1 AND c.requested_by_user_id = $2
        AND c.created_at >= (date_trunc('month', now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))
                             AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))`,
    [tenantId, userId]
  );
  return rows[0].used;
}

// THE apply step — on company approval, make the record byte-identical to a fresh punch at the
// corrected times. Re-fetches the record's STORED shift (never the acting user's), anchors the
// SQL on the CORRECTED times, FREEZES all geo/device/ip columns (fixed SET). Runs on `db` (the
// tenantContext txn) so a throw rolls the whole decision back atomically.
async function applyCorrection(db, corr, deciderUserId) {
  const rec = (await db.query(
    `SELECT ar.id, ar.attendance_date, ar.punch_in_at, ar.punch_out_at, ar.shift_id,
            ar.break_minutes_actual, ar.tenant_id, ar.user_id, ar.status AS old_status,
            to_char(ar.attendance_date, 'YYYY-MM-DD') AS date_str,
            COALESCE(b.timezone,'Asia/Kolkata') AS tz,
            s.id AS shift_row_id, s.start_time, s.end_time, s.break_minutes,
            s.late_grace_min, s.half_day_after_late_min, s.absent_after_late_min, s.late_fine_slabs,
            EXISTS (SELECT 1 FROM anvatrix.leave_requests lr
                     WHERE lr.tenant_id=ar.tenant_id AND lr.user_id=ar.user_id AND lr.status='approved'
                       AND ar.attendance_date BETWEEN lr.from_date AND lr.to_date) AS on_leave,
            EXISTS (SELECT 1 FROM anvatrix.holidays h
                     WHERE h.tenant_id=ar.tenant_id AND h.date=ar.attendance_date
                       AND (h.branch_id IS NULL OR h.branch_id=ar.branch_id)) AS on_holiday
       FROM anvatrix.attendance_records ar
       JOIN anvatrix.branches b ON b.id = ar.branch_id
       LEFT JOIN anvatrix.shifts s ON s.id = ar.shift_id
      WHERE ar.id = $1`,
    [corr.attendance_record_id]
  )).rows[0];

  // Belt-and-suspenders (Day 64): a leave may have been approved — or a holiday added — for this
  // date AFTER the correction was filed (the request-time guard can't catch that). classifyLate
  // would flip the leave/holiday day to a punch status → abort; the throw rolls the whole
  // company-decision txn back atomically (the existing contract).
  if (rec.on_leave || rec.on_holiday) {
    const err = new Error('cannot_correct_leave_or_holiday');
    err.status = 422;
    err.code = 'cannot_correct_leave_or_holiday';
    throw err;
  }

  const newIn = corr.requested_punch_in_at ?? rec.punch_in_at;
  const newOut = corr.requested_punch_out_at ?? rec.punch_out_at; // only-in correction keeps the old out
  const hasShift = rec.shift_row_id != null && rec.start_time != null && rec.end_time != null;

  const calc = (await db.query(
    `WITH se AS (
       SELECT CASE WHEN $8 THEN
         ((CASE WHEN $4::time <= $3::time THEN $5::date + 1 ELSE $5::date END + $4::time) AT TIME ZONE $2)
       ELSE NULL END AS shift_end_ts
     ),
     psb AS (
       SELECT COALESCE(SUM(GREATEST(0,
                FLOOR(EXTRACT(EPOCH FROM (b.ended_at - GREATEST(b.started_at, se.shift_end_ts)))/60)::int)),0) AS mins
         FROM anvatrix.attendance_breaks b, se
        WHERE b.attendance_record_id = $10 AND b.ended_at IS NOT NULL AND se.shift_end_ts IS NOT NULL
     )
     SELECT
       -- late_min: corrected punch-in vs the overnight-aware shift-start anchor (same SQL as punch-in)
       GREATEST(0, FLOOR(EXTRACT(EPOCH FROM ($1::timestamptz -
         ((CASE WHEN $4::time < $3::time AND ($1::timestamptz AT TIME ZONE $2)::time < $4::time
                THEN ($5::date - 1) + $3::time
                ELSE $5::date + $3::time END) AT TIME ZONE $2)
       ))/60))::int AS late_min,
       -- worked = (out - in) timestamptz diff − ACTUAL break taken that day (break_minutes_actual,
       -- not the flat shift break — HRMS break tracking); 0 when there is no corrected/kept punch-out
       CASE WHEN $6::timestamptz IS NULL THEN 0
            ELSE GREATEST(0, FLOOR(EXTRACT(EPOCH FROM ($6::timestamptz - $1::timestamptz))/60)::int - $7)
       END AS worked_min,
       -- overtime vs shift_end + grace (overnight-aware) MINUS break minutes after shift_end (psb) —
       -- the SAME actual-break-aware formula as POST /end-day. Anchored on GREATEST(punch_in, shift_end)
       -- so a late punch-in can't fabricate OT. psb=0 when there are no breaks (back-compat).
       CASE WHEN $8 AND $6::timestamptz IS NOT NULL
            THEN GREATEST(0, FLOOR(EXTRACT(EPOCH FROM ($6::timestamptz -
              GREATEST($1::timestamptz, se.shift_end_ts)))/60)::int - psb.mins - $9)
            ELSE 0 END AS overtime_min
       FROM se, psb`,
    [newIn, rec.tz, rec.start_time, rec.end_time, rec.attendance_date, newOut,
     (rec.break_minutes_actual ?? 0), hasShift, OT_GRACE_MIN, rec.id]
  )).rows[0];

  const classified = classifyLate(calc.late_min, safeShiftOf(rec)); // SOLE status/fine producer

  // V2 Slice A (§3.5) — a day may NEVER read present-ish while its effective punch-out is NULL.
  // New requests can't reach here out-less (request guard), but LEGACY pending corrections can;
  // pre-migration DBs (status CHECK without missing_punch_out) keep the old classified status.
  const flagsReady = await hasAutocloseCols(db);
  const finalStatus = newOut == null && flagsReady ? 'missing_punch_out' : classified.status;
  // Clearing the auto-close flags marks the row human-attested (guarded for pre-migration DBs).
  const clearFlags = flagsReady ? ', is_auto_closed = FALSE, auto_close_reason = NULL' : '';

  await db.query(
    `UPDATE anvatrix.attendance_records SET
       punch_in_at = $2, punch_out_at = $3,
       late_minutes = $4, late_fine_amount = $5, status = $6,
       worked_minutes = $7, overtime_minutes = $8,
       is_corrected = TRUE, corrected_by = $9, corrected_at = now(), updated_at = now()${clearFlags}
     WHERE id = $1`,
    [rec.id, newIn, newOut, calc.late_min, classified.fine, finalStatus,
     calc.worked_min, calc.overtime_min, deciderUserId]
  );

  // L2 auto-arrears bridge (plan §3.5): a date inside a FINALIZED/PAID run can't reach pay via a
  // recompute (frozen lines / irreversible paid runs) — bridge the day-wage delta into
  // employee_arrears so the NEXT run pays it via the existing D7 recovery path. SAVEPOINT-isolated
  // (house notifySafe pattern): a bridge failure must never roll back the money-critical apply.
  try {
    await db.query('SAVEPOINT corr_arrears');
    await bridgeArrearsForCorrection(db, corr, rec, finalStatus, deciderUserId);
    await db.query('RELEASE SAVEPOINT corr_arrears');
  } catch (e) {
    try { await db.query('ROLLBACK TO SAVEPOINT corr_arrears'); } catch (_) { /* txn already dead */ }
    logger.warn({ err: e.message, correction: corr.id }, '[correction] auto-arrears bridge soft-failed — apply preserved');
  }
}

// Day credit each status carries in the subtractive LOP engine (§5.2 forward-reference; the
// classifier owns this from Slice B). Used ONLY to detect that a correction ADDED pay credit.
const DAY_CREDIT = { present: 1, late: 1, late_fined: 1, half_day: 0.5 };

// Cached pre-migration gate for the Slice-A flag columns (mirrors the sweeper's gate).
let autocloseColsCache = null;
async function hasAutocloseCols(db) {
  if (autocloseColsCache === true) return true;
  autocloseColsCache = (await db.query(
    `SELECT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'anvatrix' AND table_name = 'attendance_records'
                       AND column_name = 'is_auto_closed') AS e`
  )).rows[0].e === true;
  return autocloseColsCache;
}

// L2 (locked 2026-07-02): day-wage delta for a correction landing inside a finalized/paid run.
// per-day rate = the FROZEN line's gross/paid_days (linear proration ⇒ equals gross_full/divisor),
// so the bridge pays exactly what one more credited day would have earned in THAT run. OT/fine
// deltas are NOT bridged (correction-visible, HR handles exceptional OT arrears manually).
// Idempotent per correction: `reason` carries the marker `attendance-correction:<id>`.
async function bridgeArrearsForCorrection(db, corr, rec, newStatus, deciderUserId) {
  const tablePresent = (await db.query(
    "SELECT to_regclass('anvatrix.employee_arrears') IS NOT NULL AS e"
  )).rows[0].e;
  if (tablePresent !== true) return; // Day-7 tables not migrated → nothing to bridge into

  const delta = (DAY_CREDIT[newStatus] ?? 0) - (DAY_CREDIT[rec.old_status] ?? 0);
  if (delta <= 0) return; // no ADDED pay credit → nothing owed

  const line = (await db.query(
    `SELECT l.daily_wage::float8 AS daily_wage, l.earned_wages::float8 AS earned,
            l.paid_days::float8 AS paid_days
       FROM anvatrix.payroll_run_lines l
       JOIN anvatrix.payroll_runs r ON r.id = l.run_id
      WHERE l.tenant_id = $1 AND l.user_id = $2
        AND r.status IN ('finalized','paid')
        AND $3::date BETWEEN r.period_start AND r.period_end
      ORDER BY r.period_start DESC
      LIMIT 1`,
    [rec.tenant_id, rec.user_id, rec.attendance_date]
  )).rows[0];
  if (!line) return; // no frozen run covers the day — the next recompute pays it normally

  const marker = `attendance-correction:${corr.id}`;
  const dup = await db.query(
    'SELECT 1 FROM anvatrix.employee_arrears WHERE tenant_id = $1 AND reason LIKE $2 LIMIT 1',
    [rec.tenant_id, `${marker}%`]
  );
  if (dup.rowCount > 0) return; // re-apply / bulk retry — already bridged

  // Prefer the engine's own stamped daily_wage (pure day rate, no OT/extras noise); fall back
  // to earned/paid_days (linear proration ⇒ identical for a normal line).
  const perDay = line.daily_wage > 0
    ? line.daily_wage
    : (line.paid_days > 0 ? line.earned / line.paid_days : 0);
  const amount = Math.round(delta * perDay * 100) / 100;
  if (!(amount > 0)) {
    logger.warn({ correction: corr.id, paid_days: line.paid_days },
      '[correction] arrears bridge skipped — frozen line has no usable per-day rate');
    return;
  }
  await db.query(
    `INSERT INTO anvatrix.employee_arrears
       (tenant_id, user_id, amount_created, amount_paid, outstanding, status, reason, effective_on, created_by)
     VALUES ($1,$2,$3,0,$3,'pending',$4,$5,$6)`,
    [rec.tenant_id, rec.user_id, amount,
     `${marker} — day-wage credit for corrected ${rec.date_str} (paid run was frozen)`,
     rec.attendance_date, deciderUserId]
  );
  logger.info({ correction: corr.id, amount, date: rec.date_str },
    '[correction] day-wage delta bridged to employee_arrears (frozen run)');
}

// ── POST /v1/attendance/correction-request (employee) ─────────────────────────────
// Day-5 (B5): `reason_category` is REQUIRED on every new create. `reason` (free-text) is now
// OPTIONAL EXCEPT when category='other', where it stays required (the catch-all needs context).
// Legacy rows keep their free-text + a backfilled category; the ILIKE search still runs over `reason`.
const corrReqSchema = z.object({
  attendance_record_id: z.coerce.number().int().positive(),
  requested_punch_in_at: z.string().datetime({ offset: true }).optional(),
  requested_punch_out_at: z.string().datetime({ offset: true }).optional(),
  reason_category: z.enum(['forgot_punch', 'wrong_time', 'on_duty', 'network_issue', 'other']),
  reason: z.string().trim().min(3).max(1000).optional(),
}).strict()
  .refine((d) => d.requested_punch_in_at || d.requested_punch_out_at, {
    message: 'at least one of requested_punch_in_at / requested_punch_out_at',
  })
  .refine((d) => d.reason_category !== 'other' || (d.reason && d.reason.trim().length >= 3), {
    path: ['reason'],
    message: "reason is required (min 3 chars) when reason_category is 'other'",
  });

// Best-effort correction notification, isolated by a SAVEPOINT so a notify error (a bad
// recipient query, an RLS hiccup) ROLLS BACK ONLY the notify — never the pay-affecting
// transition. The phone push itself is post-commit (services/notify.js + tenantContext).
async function notifySafe(req, build) {
  try {
    await req.db.query('SAVEPOINT corr_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT corr_notify');
  } catch (e) {
    await req.db.query('ROLLBACK TO SAVEPOINT corr_notify').catch(() => {});
    logger.warn({ err: e.message }, '[correction notify] soft-failed — decision preserved');
  }
}

router.post('/correction-request', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    const parsed = corrReqSchema.safeParse(req.body);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    const body = parsed.data;
    const { tenantId, userId } = req.auth;

    // sane times: out > in when both; neither absurdly in the future (5-min skew tolerance).
    const inMs = body.requested_punch_in_at ? Date.parse(body.requested_punch_in_at) : null;
    const outMs = body.requested_punch_out_at ? Date.parse(body.requested_punch_out_at) : null;
    const futureCap = Date.now() + 5 * 60 * 1000;
    if ((inMs && inMs > futureCap) || (outMs && outMs > futureCap))
      return res.status(400).json({ error: 'invalid_times', detail: 'a corrected time cannot be in the future' });
    if (inMs && outMs && outMs <= inMs)
      return res.status(400).json({ error: 'invalid_times', detail: 'punch-out must be after punch-in' });

    const { windowDays, maxPerMonth, correctionsEnabled, autoApproveMaxMin } = await correctionSettings(req.db, tenantId);

    // Phase-4 Day-2 (A2/R8): when the tenant has turned self-corrections OFF, block ONLY new
    // creation. The queue + decision endpoints stay open so admins can still clear in-flight
    // requests. Returns BEFORE any write (tenantContext COMMITs on status<500). The employee CTA
    // reads the same flag (via GET /v1/settings/hr-policy) and hides itself, so this 403 is the
    // belt-and-suspenders server guard, not the normal path.
    if (!correctionsEnabled)
      return res.status(403).json({ error: 'corrections_disabled' });

    // Load the targeted record (RLS scopes to tenant) + decide the window in branch-local tz.
    const rec = (await req.db.query(
      `SELECT ar.id, ar.user_id, ar.branch_id,
              ar.punch_in_at AS current_punch_in_at, ar.punch_out_at AS current_punch_out_at,
              (ar.attendance_date >= ((now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date
                                      - make_interval(days => $2))) AS in_window,
              to_char((now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date - make_interval(days => $2),
                      'YYYY-MM-DD') AS oldest_allowed,
              EXISTS (SELECT 1 FROM anvatrix.leave_requests lr
                       WHERE lr.tenant_id=ar.tenant_id AND lr.user_id=ar.user_id AND lr.status='approved'
                         AND ar.attendance_date BETWEEN lr.from_date AND lr.to_date) AS on_leave,
              EXISTS (SELECT 1 FROM anvatrix.holidays h
                       WHERE h.tenant_id=ar.tenant_id AND h.date=ar.attendance_date
                         AND (h.branch_id IS NULL OR h.branch_id=ar.branch_id)) AS on_holiday
         FROM anvatrix.attendance_records ar
         JOIN anvatrix.branches b ON b.id = ar.branch_id
        WHERE ar.id = $1`,
      [body.attendance_record_id, windowDays]
    )).rows[0];
    if (!rec) return res.status(404).json({ error: 'record_not_found' });
    if (rec.user_id !== userId) return res.status(403).json({ error: 'not_record_owner' });
    if (!rec.in_window)
      return res.status(400).json({ error: 'correction_window_exceeded', window_days: windowDays, oldest_allowed: rec.oldest_allowed });
    // Day 64: a day classified as approved-leave or a holiday has nothing to correct — and
    // applying a correction would flip its status to a punch status (corrupting the leave/holiday
    // day). Reject cleanly. The company-decision apply re-checks too (belt-and-suspenders).
    if (rec.on_leave || rec.on_holiday)
      return res.status(422).json({ error: 'cannot_correct_leave_or_holiday' });

    // V2 Slice A (§3.5) — a correction may never leave the day punch-out-less:
    //   • a generated-absent row (Slice D: no punch-in at all) needs BOTH times (L13);
    //   • otherwise the EFFECTIVE punch-out (requested ?? current) must exist — an in-only
    //     "fix" of a missing_punch_out day would otherwise flip it to paid-present with
    //     worked=0 and no out-time (the exact money bug the honest-close exists to prevent).
    if (rec.current_punch_in_at == null && !(body.requested_punch_in_at && body.requested_punch_out_at))
      return res.status(422).json({ error: 'both_punches_required_for_generated_absent' });
    if ((body.requested_punch_out_at ?? rec.current_punch_out_at) == null)
      return res.status(422).json({ error: 'punch_out_required_for_missing_punch_out' });

    // Advisory lock → cap COUNT → INSERT, all in the txn, so two parallel requests for two
    // different records can't both slip past cap-1.
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`att-corr:${tenantId}:${userId}`]);
    const used = await capUsedThisMonth(req.db, tenantId, userId);
    if (used >= maxPerMonth)
      return res.status(429).json({ error: 'correction_limit_reached', used, max: maxPerMonth });

    // The `reason` column is NOT NULL with a len 3..1000 CHECK. With the additive enum, free text is
    // OPTIONAL except for 'other' (the schema enforces that). When omitted, store the category LABEL
    // so the column stays populated + the ILIKE search still finds the row by its human category.
    const reasonToStore = (body.reason && body.reason.trim().length >= 3)
      ? body.reason.trim()
      : (CORR_REASON_CATEGORY_LABEL[body.reason_category] || 'Correction');

    let ins;
    try {
      ins = await req.db.query(
        `INSERT INTO anvatrix.attendance_corrections
           (tenant_id, attendance_record_id, branch_id, requested_by_user_id,
            requested_punch_in_at, requested_punch_out_at, reason, reason_category)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
         RETURNING id, final_status, created_at`,
        [tenantId, rec.id, rec.branch_id, userId,
         body.requested_punch_in_at ?? null, body.requested_punch_out_at ?? null,
         reasonToStore, body.reason_category]
      );
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'open_correction_exists' });
      throw e;
    }
    const row = ins.rows[0];

    // ── Auto-approve (Day-5 / B6) ───────────────────────────────────────────────────
    // GATED by the tenant toggle `correction_auto_approve_max_min` (unset ⇒ off, the default).
    // When set AND the requested time is within `threshold` minutes of the recorded time AND the
    // employee is UNDER the monthly cap (guaranteed here — we already 429'd at `used >= max`, so
    // `used < max`), AUTO-APPLY in this same txn: CAS pending→applied + applyCorrection. The audit
    // is a SYNTHETIC SYSTEM decision — company_admin_user_id is left NULL (there is no system users
    // row) and company_admin_note records WHO/WHY ('auto-approved (system) …'), so the
    // record-of-decision is never an unexplained null. The row STILL counts toward the cap (it is a
    // created row → capUsedThisMonth includes it), so auto-approve can't be an unbounded abuse vector.
    let finalStatus = row.final_status;
    let autoApproved = false;
    if (autoApproveMaxMin != null) {
      const diffMin = (reqStr, curVal) => {
        if (!reqStr || curVal == null) return null; // not correcting this side → no contribution
        const a = Date.parse(reqStr);
        const b = Date.parse(curVal instanceof Date ? curVal.toISOString() : curVal);
        if (!Number.isFinite(a) || !Number.isFinite(b)) return null;
        return Math.abs(a - b) / 60000;
      };
      const diffs = [
        diffMin(body.requested_punch_in_at, rec.current_punch_in_at),
        diffMin(body.requested_punch_out_at, rec.current_punch_out_at),
      ].filter((d) => d != null);
      // Require EVERY corrected side to be within threshold (max of the diffs ≤ threshold). A
      // correction that adds a missing punch (no current time on that side) has no diff for it →
      // not eligible (we only auto-approve small ADJUSTMENTS, never fabricate a missing punch).
      const correctingInWithNoCurrent = body.requested_punch_in_at && rec.current_punch_in_at == null;
      const correctingOutWithNoCurrent = body.requested_punch_out_at && rec.current_punch_out_at == null;
      const eligible = diffs.length > 0
        && !correctingInWithNoCurrent && !correctingOutWithNoCurrent
        && Math.max(...diffs) <= autoApproveMaxMin;
      if (eligible) {
        const upd = await req.db.query(
          `UPDATE anvatrix.attendance_corrections
              SET final_status = 'applied', company_admin_user_id = NULL,
                  company_admin_decided_at = now(), applied_at = now(),
                  company_admin_note = $2, updated_at = now()
            WHERE id = $1 AND final_status = 'pending'
            RETURNING id, attendance_record_id, requested_punch_in_at, requested_punch_out_at, requested_by_user_id`,
          [row.id, `auto-approved (system): within ${autoApproveMaxMin} min threshold`]
        );
        if (upd.rowCount === 1) {
          // applyCorrection re-checks leave/holiday (belt-and-suspenders) and can throw → bubbles
          // to next(e) and rolls the whole create back, so a failed auto-apply never leaves a
          // half-applied row. deciderUserId = the employee (the only real user in scope); the
          // system nature is recorded in company_admin_note + the NULL company_admin_user_id.
          await applyCorrection(req.db, upd.rows[0], userId);
          finalStatus = 'applied';
          autoApproved = true;
        }
      }
    }

    await notifySafe(req, async () => {
      const meta = await correctionMeta(req.db, row.id);
      if (autoApproved) {
        // Tell the EMPLOYEE it was auto-applied (no branch/company admin ping — no human decision).
        await notifyCorrection(req, {
          recipients: [userId],
          eventType: CORRECTION_EVENTS.decided,
          title: 'Correction approved',
          body: `Your correction for ${meta.attendance_date ?? 'a past day'} was auto-approved — the punch was fixed.`,
          deepLink: `anvatrix://correction/${row.id}`,
          payload: { correction_id: row.id, final_status: 'applied', auto_approved: true },
        });
      } else {
        const recipients = await branchAdminRecipients(req.db, rec.branch_id);
        await notifyCorrection(req, {
          recipients,
          eventType: CORRECTION_EVENTS.requested,
          title: 'New correction request',
          body: `${meta.employee_name ?? 'An employee'} requested a correction for ${meta.attendance_date ?? 'a past day'}.`,
          deepLink: `anvatrix://correction/${row.id}`,
          payload: { correction_id: row.id, final_status: 'pending' },
        });
      }
    });
    return res.status(201).json({
      id: row.id, final_status: finalStatus, created_at: row.created_at,
      auto_approved: autoApproved, used: used + 1, max: maxPerMonth,
    });
  } catch (e) { return next(e); }
});

// ── GET /v1/attendance/corrections (branch/company admin queue) ───────────────────
// Day-3 (Phase 4 / Epic B3): the queue is now SERVER-paginated (50/page) — a prerequisite for
// correct select-all + the rolling-7d pattern flag (both wrong on a client-truncated LIMIT 500).
// `page`/`limit` apply ONLY to the JSON list path; the CSV export still streams the full range
// (limit:false), so the export schema simply ignores any page/limit it's handed.
const CORR_FINAL_STATUSES = [
  'pending', 'branch_approved', 'branch_rejected', 'company_rejected', 'applied',
];
const CORR_REASON_CATEGORIES = ['forgot_punch', 'wrong_time', 'on_duty', 'network_issue', 'other'];
const correctionDate = z.string()
  .regex(/^\d{4}-\d{2}-\d{2}$/)
  .refine((value) => {
    const parsed = new Date(`${value}T00:00:00.000Z`);
    return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
  }, 'expected a real YYYY-MM-DD date');
const queueSchema = z.object({
  status: z.enum(CORR_FINAL_STATUSES).optional(),
  // The Decided tab is a union, not one status. Express it in SQL so the
  // returned rows and separate COUNT share the exact same predicate.
  status_group: z.enum(['terminal']).optional(),
  branch_id: z.string().uuid().optional(),
  department_id: z.string().uuid().optional(),
  designation_id: z.string().uuid().optional(),
  reason_category: z.enum(CORR_REASON_CATEGORIES).optional(),
  from: correctionDate.optional(),
  to: correctionDate.optional(),
  search: z.string().trim().max(120).optional(),
  // 16-Jul-2026 owner order: per-column identity funnels — each an
  // independent case-insensitive contains-match on ONE atomic column (the global `search`
  // still ORs across name/code/reason). Shared by the list, COUNT and CSV export.
  emp_code: z.string().trim().min(1).max(60).optional(),
  name: z.string().trim().min(1).max(120).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict();
const correctionFilterOptionsSchema = z.object({
  status: z.enum(CORR_FINAL_STATUSES).optional(),
  status_group: z.enum(['terminal']).optional(),
  from: correctionDate.optional(),
  to: correctionDate.optional(),
}).strict();
const CORR_COLS = `c.id, c.attendance_record_id::text AS attendance_record_id, c.branch_id, c.final_status,
  c.reason, c.reason_category, c.requested_punch_in_at, c.requested_punch_out_at,
  c.branch_admin_note, c.company_admin_note,
  c.created_at, to_char(ar.attendance_date,'YYYY-MM-DD') AS attendance_date,
  ar.punch_in_at AS current_punch_in_at, ar.punch_out_at AS current_punch_out_at`;

// employee_correction_count = ALL of this requester's corrections within the SAME filter window
// (a window-fn over the whole fetched set). Correct ONLY on the un-paginated CSV export
// (limit:false); on a server PAGE it would count just the rows on that page, so the paginated
// list path does NOT select it (the queue card uses `pattern_week_count` instead — Day 5).
const CORR_QUEUE_COLS = `${CORR_COLS}, u.name AS employee_name, u.emp_code AS employee_code,
  b.name AS branch_name, dept.name AS department_name, desig.name AS designation_name`;

// Day-5 (Epic B7) pattern flag: a DEDICATED COUNT over a FIXED rolling 7-day window per employee
// (the last 7 days up to today, by created_at), independent of the page window-fn and of pagination
// — so the amber ">N corrections this week" chip is correct on a 600-correction tenant no matter
// which page is viewed. Correlated subquery on the indexed (tenant_id, requested_by_user_id,
// created_at) — one extra count per displayed row (≤ limit rows), never the whole set.
const CORR_PATTERN_WEEK = `(
  SELECT count(*) FROM anvatrix.attendance_corrections pc
   WHERE pc.tenant_id = c.tenant_id AND pc.requested_by_user_id = c.requested_by_user_id
     AND pc.created_at >= now() - interval '7 days'
)::int AS pattern_week_count`;

// Build ONLY the FROM + WHERE + ordered params shared by the list, count, and export queries, so
// the separate SELECT COUNT(*) (Day-3 rule: NOT COUNT(*) OVER()) cannot drift from the
// list's filters. Returns { fromWhere, params } or { error }.
function buildCorrectionQueueFilter(auth, q) {
  const params = [auth.tenantId];
  const where = ['c.tenant_id = $1'];
  if (auth.role === 'manager') {
    if (auth.branchId == null) return { error: 'no_branch_assigned' };
    params.push(auth.branchId); where.push(`c.branch_id = $${params.length}`);
  } else if (q.branch_id) {
    params.push(q.branch_id); where.push(`c.branch_id = $${params.length}`);
  }
  if (q.department_id) {
    params.push(q.department_id);
    where.push(`u.department_id = $${params.length}`);
  }
  if (q.designation_id) {
    params.push(q.designation_id);
    where.push(`u.designation_id = $${params.length}`);
  }
  if (q.status) {
    params.push(q.status);
    where.push(`c.final_status = $${params.length}`);
  } else if (q.status_group === 'terminal') {
    where.push(`c.final_status IN ('branch_rejected', 'company_rejected', 'applied')`);
  }
  if (q.from) { params.push(q.from); where.push(`ar.attendance_date >= $${params.length}::date`); }
  if (q.to) { params.push(q.to); where.push(`ar.attendance_date <= $${params.length}::date`); }
  if (q.reason_category) {
    params.push(q.reason_category);
    const idx = params.length;
    if (q.reason_category === 'other') {
      // Flutter treats every legacy null/blank category as the effective `other` category. Keep
      // the server predicate identical so a visible Other chip can never disappear on filtering.
      where.push(`(c.reason_category = $${idx} OR c.reason_category IS NULL OR btrim(c.reason_category) = '')`);
    } else {
      where.push(`c.reason_category = $${idx}`);
    }
  }
  if (q.search) {
    params.push(`%${q.search}%`);
    const idx = params.length;
    where.push(`(
      u.name ILIKE $${idx} OR COALESCE(u.emp_code, '') ILIKE $${idx} OR
      COALESCE(c.reason, '') ILIKE $${idx}
    )`);
  }
  // Per-column identity funnels (16-Jul-2026): independent contains predicates that AND
  // with each other and with `search`, so one atomic header can never widen the scope.
  if (q.emp_code) {
    params.push(`%${q.emp_code}%`);
    where.push(`COALESCE(u.emp_code, '') ILIKE $${params.length}`);
  }
  if (q.name) {
    params.push(`%${q.name}%`);
    where.push(`u.name ILIKE $${params.length}`);
  }
  const fromWhere = `FROM anvatrix.attendance_corrections c
     JOIN anvatrix.attendance_records ar ON ar.id = c.attendance_record_id AND ar.tenant_id = c.tenant_id
     JOIN anvatrix.users u ON u.id = c.requested_by_user_id AND u.tenant_id = c.tenant_id
     LEFT JOIN anvatrix.branches b ON b.id = c.branch_id AND b.tenant_id = c.tenant_id
     LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = c.tenant_id
     LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = c.tenant_id
    WHERE ${where.join(' AND ')}`;
  return { fromWhere, params };
}

// The PAGINATED list query (Day 3): the shared filter + the per-row rolling-7d pattern count,
// ORDER + LIMIT/OFFSET. `page`/`limit` are appended LAST so the placeholder indices stay stable.
function buildCorrectionListSql(auth, q) {
  const built = buildCorrectionQueueFilter(auth, q);
  if (built.error) return built;
  const { fromWhere } = built;
  const params = built.params.slice();
  params.push(q.limit, (q.page - 1) * q.limit);
  const sql = `SELECT ${CORR_QUEUE_COLS}, ${CORR_PATTERN_WEEK}
     ${fromWhere}
    ORDER BY c.created_at DESC, c.id DESC
    LIMIT $${params.length - 1} OFFSET $${params.length}`;
  return { sql, params };
}

// The SEPARATE total — a plain COUNT(*) over the SAME filter (NOT COUNT(*) OVER(), per the locked
// pagination rule + because a window-count is wrong once paginated). Shares buildCorrectionQueueFilter
// so list ↔ count can never disagree on what "matches".
function buildCorrectionCountSql(auth, q) {
  const built = buildCorrectionQueueFilter(auth, q);
  if (built.error) return built;
  return { sql: `SELECT count(*)::int AS total ${built.fromWhere}`, params: built.params };
}

// The CSV export (full range, no pagination) — the SAME filter, every matching row, plus the
// window-fn "corrections in range" count (correct because there is no LIMIT here).
function buildCorrectionExportSql(auth, q) {
  const built = buildCorrectionQueueFilter(auth, q);
  if (built.error) return built;
  const sql = `SELECT ${CORR_QUEUE_COLS},
     COUNT(*) OVER (PARTITION BY c.requested_by_user_id)::int AS employee_correction_count
     ${built.fromWhere}
    ORDER BY c.created_at DESC, c.id DESC`;
  return { sql, params: built.params };
}

// Complete registry catalogues for the caller's role/tab/date scope. The current branch,
// department, designation, reason-category, and search selections are deliberately omitted so a
// selected value (or the visible 50-row page) cannot collapse another filter's option catalogue.
function buildCorrectionFilterOptionsQueries(auth, q) {
  const scopeOnly = {
    status: q.status,
    status_group: q.status_group,
    from: q.from,
    to: q.to,
  };
  const built = buildCorrectionQueueFilter(auth, scopeOnly);
  if (built.error) return built;
  const query = (alias, fallback) => ({
    sql: `SELECT DISTINCT ${alias}.id AS id,
            COALESCE(NULLIF(trim(${alias}.name), ''), '${fallback}') AS name
       ${built.fromWhere}
        AND ${alias}.id IS NOT NULL
      ORDER BY name ASC, id ASC`,
    params: built.params.slice(),
  });
  return {
    branches: query('b', 'Branch'),
    departments: query('dept', 'Department'),
    designations: query('desig', 'Designation'),
  };
}

const CORR_STATUS_LABEL = {
  pending: 'Pending',
  branch_approved: 'Awaiting company',
  branch_rejected: 'Branch rejected',
  company_rejected: 'Company rejected',
  applied: 'Approved and applied',
};

// Day-5 (Epic B5): the additive correction reason-category enum. Mirrors the CHECK in
// migrate-corrections-reason-category.sql. 'other' is the catch-all that legacy free-text rows are
// backfilled to and the ONE category that still REQUIRES a free-text note. Keys↔labels live here in
// ONE place (the CSV + any server-side label rendering read this; the Flutter form maps the same keys).
const CORR_REASON_CATEGORY_LABEL = {
  forgot_punch: 'Forgot to punch',
  wrong_time: 'Wrong time recorded',
  on_duty: 'On duty / field work',
  network_issue: 'Network issue',
  other: 'Other',
};

function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
}

function csvDateTime(v) {
  if (!v) return '';
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? String(v) : d.toISOString();
}

function csvTime12(v) {
  if (!v) return '';
  const s = String(v).trim();
  const m = /^(\d{1,2}):(\d{2})/.exec(s);
  if (!m) return s;
  const hour24 = Number(m[1]);
  if (!Number.isFinite(hour24) || hour24 < 0 || hour24 > 23) return s;
  const minute = m[2];
  const suffix = hour24 >= 12 ? 'PM' : 'AM';
  const hour12 = hour24 % 12 === 0 ? 12 : hour24 % 12;
  return `${String(hour12).padStart(2, '0')}:${minute} ${suffix}`;
}

const CSV_MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

function csvDateDmy(ymd) {
  if (!ymd) return '';
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(ymd));
  if (!m) return String(ymd);
  const month = CSV_MONTHS[Number(m[2]) - 1];
  if (!month) return String(ymd);
  return `${m[3]}-${month}-${m[1]}`;
}

function csvTimeFromTimestamp(v) {
  if (!v) return '';
  const d = v instanceof Date ? v : new Date(v);
  if (Number.isNaN(d.getTime())) return String(v);
  const suffix = d.getHours() >= 12 ? 'PM' : 'AM';
  const hour12 = d.getHours() % 12 === 0 ? 12 : d.getHours() % 12;
  return `${String(hour12).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')} ${suffix}`;
}

function csvDurationMinutes(v) {
  if (v == null || v === '') return '';
  const minutes = Math.max(0, Number(v) || 0);
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:00`;
}

const CSV_REGISTER_STATUS = {
  FD: 'Full day',
  HD: 'Half day',
  A: 'Absent',
  MP: 'Missing punch-out', // V2 Slice A — unpaid until corrected (docks like Absent)
  WO: 'Weekly off',
  PL: 'Paid leave',
  LWP: 'Unpaid leave',
  H: 'Holiday',
};

function buildCorrectionsCsv(rows) {
  const out = [
    [
      'Attendance date', 'Employee code', 'Employee name', 'Branch', 'Department', 'Designation',
      'Status', 'Employee corrections in range', 'Recorded punch in', 'Recorded punch out',
      'Requested punch in', 'Requested punch out', 'Reason category', 'Reason', 'Branch admin note',
      'Company admin note', 'Requested at',
    ].map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.attendance_date,
      r.employee_code,
      r.employee_name,
      r.branch_name,
      r.department_name,
      r.designation_name,
      CORR_STATUS_LABEL[r.final_status] || r.final_status,
      r.employee_correction_count,
      csvDateTime(r.current_punch_in_at),
      csvDateTime(r.current_punch_out_at),
      csvDateTime(r.requested_punch_in_at),
      csvDateTime(r.requested_punch_out_at),
      // Day-5: KEEP the free-text "Reason" column; ADD a "Reason category" column (the enum label
      // or its raw key; legacy rows backfilled to 'other').
      CORR_REASON_CATEGORY_LABEL[r.reason_category] || r.reason_category,
      r.reason,
      r.branch_admin_note,
      r.company_admin_note,
      csvDateTime(r.created_at),
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

// ── buildRegisterCsv (Day-1 step 5) — the row-wise attendance CSV.
// Row-wise export: every employee-date row carries the shift effective on that date.
// (names/emp_codes are user-data — a `=cmd` name MUST be neutered to `'=cmd` in Excel; status
// codes go through it too for uniformity). Empty cells (future / non-elapsed) render ''.
function buildRegisterCsv(days, rows) {
  const header = [
    'Emp code', 'Emp name', 'Branch', 'Department', 'Designation', 'Date', 'Status',
    'Shift name', 'Shift start', 'Shift end', 'Punch in', 'Punch out',
    'Total working hours', 'Break time', 'Fine',
  ];
  const out = [header.map(csvCell).join(',')];
  for (const r of rows) {
    for (const d of days) {
      const code = r.cells[d] || '';
      const line = [
        r.emp_code,
        r.name,
        r.branch ? r.branch.name : '',
        r.department,
        r.designation,
        csvDateDmy(d),
        CSV_REGISTER_STATUS[code] || (code || 'No record'),
        (r.shift_names && r.shift_names[d]) || r.shift_name,
        csvTime12((r.shift_start_times && r.shift_start_times[d]) || r.shift_start_time),
        csvTime12((r.shift_end_times && r.shift_end_times[d]) || r.shift_end_time),
        csvTimeFromTimestamp(r.punch_in_times && r.punch_in_times[d]),
        csvTimeFromTimestamp(r.punch_out_times && r.punch_out_times[d]),
        csvDurationMinutes(r.worked_minutes && r.worked_minutes[d]),
        csvDurationMinutes(r.break_minutes_actual && r.break_minutes_actual[d]),
        (r.fine_amounts && r.fine_amounts[d]) || '',
      ];
      out.push(line.map(csvCell).join(','));
    }
  }
  return `${out.join('\n')}\n`;
}

// ── GET /v1/attendance/register/export — the muster CSV (mirrors /corrections/export). Same
// schema + scope helper + validation as /register, so a bm's crafted ?branch_id is ignored and
// a null-branch bm 400s here too (the shared resolveRegisterScope is the single gate).
router.get('/register/export', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = registerSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const { from, to, employee_id } = parsed.data;
      if (from > to) return res.status(400).json({ error: 'invalid_date_range' });
      if (inclusiveDaySpan(from, to) > REGISTER_MAX_SPAN_DAYS) return res.status(400).json({ error: 'range_too_large' });

      const scope = await resolveRegisterScope(req, parsed.data);
      if (scope.error) return res.status(scope.status).json({ error: scope.error });

      const matrix = await buildRegisterMatrix(req.db, req.auth.tenantId, scope.branchIds, from, to, employee_id);
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', `attachment; filename="muster-${from}-to-${to}.csv"`);
      return res.send(buildRegisterCsv(matrix.days, matrix.rows));
    } catch (e) { return next(e); }
  });

router.get('/corrections', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = queueSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      if (parsed.data.from && parsed.data.to && parsed.data.from > parsed.data.to) {
        return res.status(400).json({ error: 'invalid_date_range' });
      }
      // Day-3: server pagination — the list page + a SEPARATE COUNT(*) (NOT COUNT(*) OVER()).
      const listBuilt = buildCorrectionListSql(req.auth, parsed.data);
      if (listBuilt.error) return res.status(400).json({ error: listBuilt.error });
      const countBuilt = buildCorrectionCountSql(req.auth, parsed.data);
      const [list, count] = await Promise.all([
        req.db.query(listBuilt.sql, listBuilt.params),
        req.db.query(countBuilt.sql, countBuilt.params),
      ]);
      return res.json({
        corrections: list.rows,
        total: count.rows[0].total,
        page: parsed.data.page,
        limit: parsed.data.limit,
      });
    } catch (e) { return next(e); }
  });

router.get('/corrections/export', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = queueSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      if (parsed.data.from && parsed.data.to && parsed.data.from > parsed.data.to) {
        return res.status(400).json({ error: 'invalid_date_range' });
      }
      // The export streams the FULL filtered range (no pagination) — page/limit are ignored here.
      const built = buildCorrectionExportSql(req.auth, parsed.data);
      if (built.error) return res.status(400).json({ error: built.error });
      const { rows } = await req.db.query(built.sql, built.params);
      const from = parsed.data.from || 'all';
      const to = parsed.data.to || 'all';
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', `attachment; filename="correction-requests-${from}-to-${to}.csv"`);
      return res.send(buildCorrectionsCsv(rows));
    } catch (e) { return next(e); }
  });

// Complete branch/department/designation catalogues for the full role/tab/date-scoped queue.
// Registered before /corrections/:id so the literal is never interpreted as a correction UUID.
router.get('/corrections/filter-options', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = correctionFilterOptionsSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      if (parsed.data.from && parsed.data.to && parsed.data.from > parsed.data.to) {
        return res.status(400).json({ error: 'invalid_date_range' });
      }
      const built = buildCorrectionFilterOptionsQueries(req.auth, parsed.data);
      if (built.error) return res.status(400).json({ error: built.error });
      const [branches, departments, designations] = await Promise.all([
        req.db.query(built.branches.sql, built.branches.params),
        req.db.query(built.departments.sql, built.departments.params),
        req.db.query(built.designations.sql, built.designations.params),
      ]);
      return res.json({
        branches: branches.rows.map((row) => ({ id: row.id, name: row.name })),
        departments: departments.rows.map((row) => ({ id: row.id, name: row.name })),
        designations: designations.rows.map((row) => ({ id: row.id, name: row.name })),
      });
    } catch (e) { return next(e); }
  });

// ── GET /v1/attendance/corrections/me (employee's own history + live cap) ─────────
router.get('/corrections/me', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    const { tenantId, userId } = req.auth;
    const { rows } = await req.db.query(
      `SELECT ${CORR_COLS}
         FROM anvatrix.attendance_corrections c
         JOIN anvatrix.attendance_records ar ON ar.id = c.attendance_record_id
        WHERE c.tenant_id = $1 AND c.requested_by_user_id = $2
        ORDER BY c.created_at DESC LIMIT 100`,
      [tenantId, userId]
    );
    const { maxPerMonth } = await correctionSettings(req.db, tenantId);
    const used = await capUsedThisMonth(req.db, tenantId, userId);
    return res.json({ corrections: rows, cap: { used, max: maxPerMonth } });
  } catch (e) { return next(e); }
});

// ── POST /:id/branch-decision (tier 1) + /:id/company-decision (tier 2) ───────────
const decisionSchema = z.object({
  decision: z.enum(['approve', 'reject']),
  note: z.string().trim().max(1000).optional(),
}).strict();
const idSchema = z.string().uuid();

// ── GET /:id — a single correction (the detail page + the notification deep-link tap). An
// employee sees only their OWN; a manager only their branch; admin/super_admin any
// in-tenant. 404 (not 403) when out of scope so an id can't be probed across branches.
router.get('/corrections/:id', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const { role, userId, branchId: authBranchId } = req.auth;
    const params = [req.params.id];
    const where = ['c.id = $1'];
    if (role === 'manager') {
      if (authBranchId == null) return res.status(404).json({ error: 'correction_not_found' });
      params.push(authBranchId);
      where.push(`c.branch_id = $${params.length}`);
    } else if (role !== 'admin' && role !== 'super_admin') {
      params.push(userId);
      where.push(`c.requested_by_user_id = $${params.length}`);
    }
    const { rows } = await req.db.query(
      `SELECT ${CORR_COLS}, u.name AS employee_name
         FROM anvatrix.attendance_corrections c
         JOIN anvatrix.attendance_records ar ON ar.id = c.attendance_record_id
         JOIN anvatrix.users u ON u.id = c.requested_by_user_id
        WHERE ${where.join(' AND ')}`,
      params
    );
    if (!rows[0]) return res.status(404).json({ error: 'correction_not_found' });
    return res.json(rows[0]);
  } catch (e) { return next(e); }
});

// ── POST /corrections/bulk/branch-decision + /corrections/bulk/company-decision (Day 4 / B1·B2) ──
// TWO endpoints mirroring the two single ones, so a bulk approve is NEVER one cross-tier "approve
// everything" (R10): the Pending tab → branch-decision (forwards to company, NOT terminal), the
// Awaiting-company tab → company-decision (the irreversible apply). The UI scopes a selection to
// ONE tab/tier; this is the server enforcement of that — each loop runs the SAME per-id guards as
// the single path (per-id branch check, cannot_decide_own_request, tier-correct CAS). 207 mixed /
// 200 all-ok / never 5xx for a per-id business failure (the 207 partial-result contract).
// Bulk REJECT requires a note up front; it is recorded as the decider note on EVERY rejected row.
const bulkDecisionSchema = z.object({
  ids: z.array(idSchema).min(1).max(200),
  decision: z.enum(['approve', 'reject']),
  note: z.string().trim().max(1000).optional(),
}).strict();

// Run one fn per id inside its OWN SAVEPOINT so a business failure (raced CAS, applyCorrection's
// 422, an out-of-branch id) rolls back ONLY that id and is reported in `results` — the good ids
// still COMMIT with the txn. A SAVEPOINT name must be a valid identifier → derive it from the loop
// index, never from the (uuid) id. Returns { results, okCount }.
async function runBulkPerId(db, ids, perId) {
  const results = [];
  let okCount = 0;
  for (let i = 0; i < ids.length; i += 1) {
    const id = ids[i];
    const sp = `bulk_corr_${i}`;
    await db.query(`SAVEPOINT ${sp}`);
    try {
      const r = await perId(id); // { ok:true, ... } | { ok:false, error }
      if (r.ok) { okCount += 1; await db.query(`RELEASE SAVEPOINT ${sp}`); }
      else { await db.query(`ROLLBACK TO SAVEPOINT ${sp}`); }
      results.push({ id, ...r });
    } catch (e) {
      // A thrown per-id error (e.g. applyCorrection's cannot_correct_leave_or_holiday, a 23505)
      // must NOT 5xx the batch — roll back this id and report it like any business failure.
      await db.query(`ROLLBACK TO SAVEPOINT ${sp}`).catch(() => {});
      results.push({ id, ok: false, error: e.code || 'apply_failed' });
    }
  }
  return { results, okCount };
}

// branch tier: manager (own branch) OR admin/super_admin. Each id: load → branch guard →
// SoD → CAS pending→branch_approved/branch_rejected.
router.post('/corrections/bulk/branch-decision', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = bulkDecisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { ids, decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.length > 0))
        return res.status(400).json({ error: 'note_required_on_reject' });
      const { role, branchId: authBranchId, userId } = req.auth;
      const next_status = decision === 'approve' ? 'branch_approved' : 'branch_rejected';

      const { results, okCount } = await runBulkPerId(req.db, ids, async (id) => {
        const corr = (await req.db.query(
          `SELECT id, branch_id, final_status, requested_by_user_id
             FROM anvatrix.attendance_corrections WHERE id = $1`,
          [id]
        )).rows[0];
        if (!corr) return { ok: false, error: 'correction_not_found' };
        // Per-id branch check — a manager may only decide their OWN branch's correction.
        if (role === 'manager' && corr.branch_id !== authBranchId)
          return { ok: false, error: 'forbidden_branch' };
        // Per-id SoD — never branch-decide your OWN request (NEVER one cross-tier approve-all).
        if (corr.requested_by_user_id === userId)
          return { ok: false, error: 'cannot_decide_own_request' };
        const upd = await req.db.query(
          `UPDATE anvatrix.attendance_corrections
              SET final_status = $2, branch_admin_user_id = $3, branch_admin_decided_at = now(),
                  branch_admin_note = $4, updated_at = now()
            WHERE id = $1 AND final_status = 'pending'
            RETURNING id, final_status`,
          [id, next_status, userId, note ?? null]
        );
        if (upd.rowCount === 0) return { ok: false, error: 'invalid_state' }; // not pending (raced/terminal)
        return { ok: true, final_status: upd.rows[0].final_status };
      });

      const failed = ids.length - okCount;
      return res.status(failed > 0 ? 207 : 200).json({ ok: okCount, failed, results });
    } catch (e) { return next(e); }
  });

// company tier: admin/super_admin ONLY. Each id: CAS branch_approved→applied + applyCorrection
// (approve) or →company_rejected (reject), all inside its own SAVEPOINT.
router.post('/corrections/bulk/company-decision', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      const parsed = bulkDecisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { ids, decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.length > 0))
        return res.status(400).json({ error: 'note_required_on_reject' });
      const { userId } = req.auth;

      const { results, okCount } = await runBulkPerId(req.db, ids, async (id) => {
        // SoD (§2.0 hotfix): mirror the branch tier per-id guard — the requester can never
        // company-decide their own correction (was a live self-approval hole).
        const own = (await req.db.query(
          'SELECT requested_by_user_id FROM anvatrix.attendance_corrections WHERE id = $1', [id]
        )).rows[0];
        if (own && own.requested_by_user_id === userId)
          return { ok: false, error: 'cannot_decide_own_request' };
        if (decision === 'reject') {
          const upd = await req.db.query(
            `UPDATE anvatrix.attendance_corrections
                SET final_status = 'company_rejected', company_admin_user_id = $2,
                    company_admin_decided_at = now(), company_admin_note = $3, updated_at = now()
              WHERE id = $1 AND final_status = 'branch_approved'
              RETURNING id`,
            [id, userId, note ?? null]
          );
          if (upd.rowCount === 0) return { ok: false, error: 'invalid_state' };
          return { ok: true, final_status: 'company_rejected' };
        }
        // approve → CAS branch_approved→applied + apply, in the same txn (per-id SAVEPOINT).
        const upd = await req.db.query(
          `UPDATE anvatrix.attendance_corrections
              SET final_status = 'applied', company_admin_user_id = $2, company_admin_decided_at = now(),
                  company_admin_note = $3, applied_at = now(), updated_at = now()
            WHERE id = $1 AND final_status = 'branch_approved'
            RETURNING id, attendance_record_id, requested_punch_in_at, requested_punch_out_at, requested_by_user_id`,
          [id, userId, note ?? null]
        );
        if (upd.rowCount === 0) return { ok: false, error: 'invalid_state' };
        await applyCorrection(req.db, upd.rows[0], userId); // may throw → caught per-id → 207 row
        return { ok: true, final_status: 'applied' };
      });

      const failed = ids.length - okCount;
      return res.status(failed > 0 ? 207 : 200).json({ ok: okCount, failed, results });
    } catch (e) { return next(e); }
  });

// branch tier: manager (own branch) OR admin/super_admin (single-admin tenants never deadlock).
router.post('/corrections/:id/branch-decision', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const parsed = decisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
      const { decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.length > 0))
        return res.status(400).json({ error: 'note_required_on_reject' });
      const { role, branchId: authBranchId } = req.auth;

      // A manager may only decide their OWN branch's correction (RLS is tenant-only).
      const corr = (await req.db.query(
        `SELECT id, branch_id, final_status, requested_by_user_id
           FROM anvatrix.attendance_corrections WHERE id = $1`,
        [req.params.id]
      )).rows[0];
      if (!corr) return res.status(404).json({ error: 'correction_not_found' });
      if (role === 'manager' && corr.branch_id !== authBranchId)
        return res.status(403).json({ error: 'forbidden_branch' });
      // D2: separation of duties — you cannot branch-approve/reject your OWN correction request
      // (mirrors the leave /decide guard). Tier-2 (company admin) still gates the final apply.
      if (corr.requested_by_user_id === req.auth.userId)
        return res.status(403).json({ error: 'cannot_decide_own_request' });

      const next_status = decision === 'approve' ? 'branch_approved' : 'branch_rejected';
      const upd = await req.db.query(
        `UPDATE anvatrix.attendance_corrections
            SET final_status = $2, branch_admin_user_id = $3, branch_admin_decided_at = now(),
                branch_admin_note = $4, updated_at = now()
          WHERE id = $1 AND final_status = 'pending'
          RETURNING id, final_status, requested_by_user_id, branch_id, branch_admin_note`,
        [req.params.id, next_status, req.auth.userId, note ?? null]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' }); // not pending (raced/terminal)
      const c = upd.rows[0];
      await notifySafe(req, async () => {
        const meta = await correctionMeta(req.db, c.id);
        const dl = `anvatrix://correction/${c.id}`;
        if (decision === 'approve') {
          // tier-2 now owns it — ping the company admins.
          await notifyCorrection(req, {
            recipients: await companyAdminRecipients(req.db),
            eventType: CORRECTION_EVENTS.requested,
            title: 'Correction awaiting your decision',
            body: `${meta.employee_name ?? 'A correction'} for ${meta.attendance_date ?? 'a past day'} was branch-approved and awaits the company step.`,
            deepLink: dl,
            payload: { correction_id: c.id, final_status: 'branch_approved' },
          });
        } else {
          // terminal reject → tell the employee, with the reason + a cap nudge.
          const used = await capUsedThisMonth(req.db, req.auth.tenantId, c.requested_by_user_id);
          const { maxPerMonth } = await correctionSettings(req.db, req.auth.tenantId);
          await notifyCorrection(req, {
            recipients: [c.requested_by_user_id],
            eventType: CORRECTION_EVENTS.decided,
            title: 'Correction rejected',
            body: `Your correction for ${meta.attendance_date ?? 'a past day'} was rejected by your branch. Reason: ${c.branch_admin_note || '—'}. (${used} of ${maxPerMonth} used this month)`,
            deepLink: dl,
            payload: { correction_id: c.id, final_status: 'branch_rejected' },
          });
        }
      });
      return res.json({ id: c.id, final_status: c.final_status });
    } catch (e) { return next(e); }
  });

// company tier: admin/super_admin ONLY. Approve → APPLY in the same txn → 'applied'.
router.post('/corrections/:id/company-decision', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const parsed = decisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
      const { decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.length > 0))
        return res.status(400).json({ error: 'note_required_on_reject' });

      // SoD (§2.0 hotfix): the requester can NEVER decide their own correction — at ANY tier.
      // The branch tier has enforced this since D2; the company tier was a live self-approval
      // hole (an admin could file, get any manager to branch-approve, then final-approve
      // themselves). Pre-read keeps the error distinct from the CAS 409 invalid_state.
      const own = (await req.db.query(
        'SELECT requested_by_user_id FROM anvatrix.attendance_corrections WHERE id = $1',
        [req.params.id]
      )).rows[0];
      if (!own) return res.status(404).json({ error: 'correction_not_found' });
      if (own.requested_by_user_id === req.auth.userId)
        return res.status(403).json({ error: 'cannot_decide_own_request' });

      if (decision === 'reject') {
        const upd = await req.db.query(
          `UPDATE anvatrix.attendance_corrections
              SET final_status = 'company_rejected', company_admin_user_id = $2,
                  company_admin_decided_at = now(), company_admin_note = $3, updated_at = now()
            WHERE id = $1 AND final_status = 'branch_approved'
            RETURNING id, final_status, requested_by_user_id, company_admin_note`,
          [req.params.id, req.auth.userId, note ?? null]
        );
        if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
        const c = upd.rows[0];
        await notifySafe(req, async () => {
          const meta = await correctionMeta(req.db, c.id);
          const used = await capUsedThisMonth(req.db, req.auth.tenantId, c.requested_by_user_id);
          const { maxPerMonth } = await correctionSettings(req.db, req.auth.tenantId);
          await notifyCorrection(req, {
            recipients: [c.requested_by_user_id],
            eventType: CORRECTION_EVENTS.decided,
            title: 'Correction rejected',
            body: `Your correction for ${meta.attendance_date ?? 'a past day'} was rejected. Reason: ${c.company_admin_note || '—'}. (${used} of ${maxPerMonth} used this month)`,
            deepLink: `anvatrix://correction/${c.id}`,
            payload: { correction_id: c.id, final_status: 'company_rejected' },
          });
        });
        return res.json({ id: c.id, final_status: c.final_status });
      }

      // approve → land 'applied' + run the apply, all in the tenantContext txn (atomic: a throw rolls back).
      const upd = await req.db.query(
        `UPDATE anvatrix.attendance_corrections
            SET final_status = 'applied', company_admin_user_id = $2, company_admin_decided_at = now(),
                company_admin_note = $3, applied_at = now(), updated_at = now()
          WHERE id = $1 AND final_status = 'branch_approved'
          RETURNING id, attendance_record_id, requested_punch_in_at, requested_punch_out_at, requested_by_user_id`,
        [req.params.id, req.auth.userId, note ?? null]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
      await applyCorrection(req.db, upd.rows[0], req.auth.userId);
      const c = upd.rows[0];
      await notifySafe(req, async () => {
        const meta = await correctionMeta(req.db, c.id);
        await notifyCorrection(req, {
          recipients: [c.requested_by_user_id],
          eventType: CORRECTION_EVENTS.decided,
          title: 'Correction approved',
          body: `Your correction for ${meta.attendance_date ?? 'a past day'} was approved — the punch was fixed.`,
          deepLink: `anvatrix://correction/${c.id}`,
          payload: { correction_id: c.id, final_status: 'applied' },
        });
      });
      return res.json({ id: c.id, final_status: 'applied' });
    } catch (e) { return next(e); }
  });

// ════════════════════════════════════════════════════════════════════════════════
// Per-employee MUSTER SUMMARY (HRMS Phase 3 / Day 5) — the split-aware day-breakdown the
// payroll RUN engine (routes/payrollRuns.js) consumes to feed Day-4 computePayrollLine.
// ════════════════════════════════════════════════════════════════════════════════
// EXPORTED for reuse so the run derives days WITHOUT a SECOND classifier: it REUSES
// buildRegisterMatrix verbatim for the H>WO>FD/HD>PL/LWP>A precedence (Day 1.5 split: PL = paid
// leave, LWP = unpaid), then augments each employee with the THREE fields the matrix cannot
// express:
//   • off_days_worked — a punch on a weekly-off day. The muster's H>WO>FD precedence COLLAPSES
//     such a day to 'WO' (Risk H-OFFDAY-1 / Day-4 D4.3), so it MUST be detected DIRECTLY from
//     attendance_records (a present/late record whose DOW ∈ the shift's weekly_off_days), never
//     inferred from the WO bucket.
//   • overtime_minutes / late_fine_amount — SUM over attendance_records for the window
//     (penalties = SUM(late_fine_amount) is the ONLY attendance-fine path — Day-5 D5.3).
//   • calendar_days / working_days / holiday_days — the per-employee divisors. working_days =
//     calendar − weekly_offs − holidays (Day-4 D4.2 / D5.3 / Risk M-DIV-1), DOJ/last-working-day
//     prorated so a mid-period joiner/leaver's denominator starts at DOJ / ends at the leaving
//     date (Day-5 D5.1 / Risk L-JOINER-1). Counted in the row's BRANCH-LOCAL calendar.
//
// Returns { days, rows: [{ ...identity, summary, off_days_worked, overtime_minutes,
//   late_fine_amount, calendar_days, working_days, holiday_days, weekly_off_days }] } — one row
// per in-scope employee, ordered as buildRegisterMatrix orders. Read-only over EXISTING tables;
// the caller (the run route) supplies the SAME role/branch-scoped branchIds resolveRegisterScope
// produced, so this can never widen scope.
async function buildMusterSummary(db, tenantId, branchIds, from, to, employeeId) {
  // 1) The split-aware matrix — the single source of the day classification (NO re-classify).
  const matrix = await buildRegisterMatrix(db, tenantId, branchIds, from, to, employeeId);
  if (!matrix.rows.length) return { days: matrix.days, rows: [] };

  const userIds = matrix.rows.map((r) => r.user_id);

  // 2) Per-employee augmentation in ONE set-based pass: the OT/penalty sums for the window, the
  //    off-days-worked count (a non-absent record landing on a weekly-off DOW), and the
  //    calendar/working/holiday divisors — every count clipped to [DOJ, last-working-day] and to
  //    the employee's BRANCH-LOCAL today so a future tail of the window is not paid. working_days
  //    subtracts weekly-offs (shift.weekly_off_days) and holidays (company-wide OR the branch's)
  //    from the effective calendar span. Holidays/weekly-offs are computed over the SAME clipped
  //    span so the three divisors reconcile (working = calendar − weekly_off_in_span − holiday_in_span).
  const { rows } = await db.query(
    `WITH emp AS (
       SELECT u.id AS user_id, u.branch_id,
              COALESCE(s.weekly_off_days, ARRAY[]::int[]) AS weekly_off,
              -- The paid window for THIS employee, clipped by DOJ / last-working-day / branch-today.
              GREATEST($2::date, COALESCE(u.date_of_joining, $2::date))                        AS span_from,
              LEAST($3::date, COALESCE(u.date_of_leaving, $3::date),
                    (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date)            AS span_to
         FROM anvatrix.users u
         LEFT JOIN anvatrix.shifts   s ON s.id = u.shift_id
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
        WHERE u.tenant_id = $1 AND u.id = ANY($4::uuid[])
     ),
     -- OT + penalty (late_fine) sums + off-days-worked, all over the window. off_days_worked =
     -- a record with a non-absent status whose attendance_date's DOW is in the shift weekly_off set
     -- (the punch the muster's WO precedence hides). Bounded to the FULL requested window (the row
     -- only exists if the employee punched, so DOJ-clipping is irrelevant for these direct reads).
     att AS (
       SELECT ar.user_id,
              COALESCE(SUM(ar.overtime_minutes),0)::int                          AS overtime_minutes,
              COALESCE(SUM(ar.late_fine_amount),0)::numeric                       AS late_fine_amount,
              COUNT(*) FILTER (
                WHERE ar.status IN ('present','late','late_fined','half_day')
                  AND EXTRACT(DOW FROM ar.attendance_date)::int = ANY(emp.weekly_off)
              )::int                                                              AS off_days_worked
         FROM anvatrix.attendance_records ar
         JOIN emp ON emp.user_id = ar.user_id
        WHERE ar.tenant_id = $1 AND ar.attendance_date BETWEEN $2::date AND $3::date
        GROUP BY ar.user_id
     ),
     -- The clipped-span divisors. d enumerates the employee's paid days; we tally calendar / weekly_off
     -- / holiday over EXACTLY that span (span_to < span_from ⇒ 0 days, never negative).
     dv AS (
       SELECT emp.user_id,
              COUNT(*)::int AS calendar_days,
              COUNT(*) FILTER (WHERE EXTRACT(DOW FROM gs)::int = ANY(emp.weekly_off))::int AS weekly_off_days,
              COUNT(*) FILTER (
                WHERE EXISTS (SELECT 1 FROM anvatrix.holidays h
                               WHERE h.tenant_id = $1 AND h.date = gs::date
                                 AND (h.branch_id IS NULL
                                      OR (emp.branch_id IS NOT NULL AND h.branch_id = emp.branch_id)))
              )::int AS holiday_days
         FROM emp
         LEFT JOIN LATERAL generate_series(emp.span_from, emp.span_to, INTERVAL '1 day') gs ON TRUE
        WHERE emp.span_to >= emp.span_from
        GROUP BY emp.user_id
     )
     SELECT emp.user_id,
            COALESCE(dv.calendar_days,0)   AS calendar_days,
            COALESCE(dv.weekly_off_days,0) AS weekly_off_days,
            COALESCE(dv.holiday_days,0)    AS holiday_days,
            COALESCE(att.overtime_minutes,0) AS overtime_minutes,
            COALESCE(att.late_fine_amount,0) AS late_fine_amount,
            COALESCE(att.off_days_worked,0)  AS off_days_worked
       FROM emp
       LEFT JOIN att ON att.user_id = emp.user_id
       LEFT JOIN dv  ON dv.user_id  = emp.user_id`,
    // branchIds is intentionally NOT bound here — the in-scope set was already resolved by
    // buildRegisterMatrix; this augment pass keys purely off the resolved userIds.
    [tenantId, from, to, userIds]
  );
  const byUser = new Map(rows.map((r) => [r.user_id, r]));

  const out = matrix.rows.map((r) => {
    const a = byUser.get(r.user_id) || {};
    const calendar = Number(a.calendar_days) || 0;
    const weeklyOff = Number(a.weekly_off_days) || 0;
    const holiday = Number(a.holiday_days) || 0;
    // working_days = calendar − weekly_offs − holidays, never below 0 (Day-4 D4.2 / Risk M-DIV-1).
    const working = Math.max(0, calendar - weeklyOff - holiday);
    return {
      user_id: r.user_id,
      name: r.name,
      emp_code: r.emp_code,
      branch: r.branch,
      department: r.department,
      designation: r.designation,
      // The split-aware muster summary (full/half/absent/week_off/paid_leave/unpaid_leave/leave/holiday).
      summary: r.summary,
      // The augmenting fields the matrix cannot express.
      off_days_worked: Number(a.off_days_worked) || 0,
      overtime_minutes: Number(a.overtime_minutes) || 0,
      late_fine_amount: Number(a.late_fine_amount) || 0,
      // The per-employee divisors (clipped to [DOJ, last-working-day, branch-today]).
      calendar_days: calendar,
      weekly_off_days: weeklyOff,
      holiday_days: holiday,
      working_days: working,
    };
  });
  return { days: matrix.days, rows: out };
}

// ════════════════════════════════════════════════════════════════════════════════
// POST /v1/attendance/bulk-adjust (HRMS Phase 3 / Day 10) — pre-run attendance cleanup.
// ════════════════════════════════════════════════════════════════════════════════
// Admin-tier batch upsert of muster cells so an owner can fix a wrong absent / mark an LWP
// BEFORE finalizing a payroll run (the day-wise editable grid in Day-6's page Saves through
// here). manager is FORCE-SCOPED to their own branch via the SAME resolveRegisterScope
// the register/export use — a crafted cross-branch user_id can never widen scope.
//
// SHAPE: { adjustments: [{ user_id, date, status }] }. status accepts the muster codes the UI
// renders (FD/HD/A/WO + the Day-1.5 paid/unpaid leave markers PL/LWP) AND the raw schema
// literals, all normalised to the attendance_records CHECK domain
// (present|half_day|absent|weekly_off|leave) via STATUS_MAP below.
//
// 207 PARTIAL-RESULT (Risk H-FLOW-1): every id is validated + applied INDEPENDENTLY — a bad
// status / unknown user / out-of-scope branch fails ONLY that id (results[i].ok=false) while
// the valid ids commit. All writes ride tenantContext's ONE txn (it COMMITs on status<500), so
// "valid commit, bad fail individually" needs NO per-id savepoint: a skipped id simply writes
// nothing. IDEMPOTENT: each applied id is a deterministic upsert (attendance_records ON CONFLICT
// DO UPDATE; the synthetic leave_request is delete-by-marker → insert), so re-Saving the SAME
// batch changes nothing.
//
// L-DOMAIN-1 (LOCKED) — the unpaid (LWP) marker MUST be tied to the Day-1.5 split, because a
// bare attendance_records row with status='leave' is INVISIBLE to the muster: buildRegisterMatrix
// derives PL/LWP from leave_requests⋈leave_types.is_paid (the lv CTE), NOT from ar.status (which
// it only reads for FD/HD). So a leave adjust ALSO writes an approved single-day leave_request
// against a tenant-level system leave_type (paid for PL, is_paid=FALSE for LWP) — that is what a
// later Day-5 recompute reads, so the corrected day produces a genuine PAY delta (unpaid → +unpaid_days
// → lower net), not merely a day-count change. The matching attendance_records row is cleared so the
// muster's record-beats-leave precedence cannot mask the marker; any OTHER approved leave on that day
// is also cleared so the marker is authoritative.
//
// PRESENCE vs LEAVE vs ABSENT, mapped to what the muster will then read for that (user, day):
//   FD/present, HD/half_day  → write the attendance_records row (FD/HD); clear any leave marker.
//   PL/paid_leave            → approved leave_request on a PAID system type; clear the ar row.
//   LWP/unpaid_leave/leave   → approved leave_request on the UNPAID system type; clear the ar row.
//   A/absent                 → clear BOTH (no record + no leave ⇒ the muster shows A on an elapsed
//                              working day; D4.2 counts it in the LOP domain → docks pay).
//   WO/weekly_off            → write an ar row with status='weekly_off' (audit) + clear any leave;
//                              the muster's own WO precedence (shift DOW) is unaffected.
const ADJUST_DATE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
// Muster code OR raw schema literal → { rec: attendance_records.status|null, leave: 'paid'|'unpaid'|null }.
// rec=null ⇒ no attendance_records row (cleared). leave=null ⇒ no leave marker (cleared). A leave
// adjust sets rec=null (a present record would beat leave in the muster) and leave=the paid/unpaid side.
const STATUS_MAP = {
  FD: { rec: 'present', leave: null },
  present: { rec: 'present', leave: null },
  HD: { rec: 'half_day', leave: null },
  half_day: { rec: 'half_day', leave: null },
  A: { rec: null, leave: null },
  absent: { rec: null, leave: null },
  WO: { rec: 'weekly_off', leave: null },
  weekly_off: { rec: 'weekly_off', leave: null },
  PL: { rec: null, leave: 'paid' },
  paid_leave: { rec: null, leave: 'paid' },
  LWP: { rec: null, leave: 'unpaid' },
  unpaid_leave: { rec: null, leave: 'unpaid' },
  // a bare 'leave' literal is ambiguous at the attendance level (Risk L-DOMAIN-1) — the LOCKED
  // payroll-safe reading is UNPAID (LWP), so a stray 'leave' never silently pays an LWP day.
  leave: { rec: null, leave: 'unpaid' },
};

const bulkAdjustSchema = z.object({
  adjustments: z.array(z.object({
    user_id: z.string().uuid(),
    date: z.string(),
    status: z.string(),
  })).min(1).max(2000),
}).strict();

const registerDayPatchSchema = z.object({
  user_id: z.string().uuid(),
  date: z.string().regex(ADJUST_DATE).refine(isRealCalendarDate, 'expected a real YYYY-MM-DD date'),
  punch_in_at: z.string().datetime({ offset: true }).nullable(),
  punch_out_at: z.string().datetime({ offset: true }).nullable(),
}).strict().refine((body) => (
  !body.punch_in_at ||
  !body.punch_out_at ||
  Date.parse(body.punch_out_at) >= Date.parse(body.punch_in_at)
), {
  message: 'punch_out_before_punch_in',
  path: ['punch_out_at'],
});

const registerShiftPatchSchema = z.object({
  user_id: z.string().uuid(),
  effective_from: z.string().regex(ADJUST_DATE).refine(isRealCalendarDate, 'expected a real YYYY-MM-DD date'),
  shift_id: z.string().uuid(),
}).strict();

async function resolveEffectiveShiftId(db, tenantId, userId, date) {
  if (await shiftHistoryTableReady(db)) {
    const hist = await db.query(
      `SELECT shift_id
         FROM anvatrix.user_shift_assignments
        WHERE tenant_id=$1 AND user_id=$2 AND effective_from <= $3::date
        ORDER BY effective_from DESC, updated_at DESC, created_at DESC
        LIMIT 1`,
      [tenantId, userId, date]
    );
    if (hist.rows[0]?.shift_id) return hist.rows[0].shift_id;
  }
  const current = await db.query(
    'SELECT shift_id FROM anvatrix.users WHERE tenant_id=$1 AND id=$2',
    [tenantId, userId]
  );
  return current.rows[0]?.shift_id || null;
}

// Idempotently resolve the tenant's system leave_type for synthetic bulk-adjust markers (one paid,
// one unpaid), keyed on a stable system key so re-runs reuse the SAME row (no duplicate types). Used
// ONLY to make the Day-1.5 split representable from a bulk adjust — never surfaced as a real policy type.
async function ensureSystemLeaveType(db, tenantId, paid) {
  const key = paid ? 'SYS_ADJ_PL' : 'SYS_ADJ_LWP';
  const { rows } = await db.query(
    `INSERT INTO anvatrix.leave_types (tenant_id, key, name, default_annual_quota, is_paid)
       VALUES ($1, $2, $3, 0, $4)
     ON CONFLICT (tenant_id, key) DO UPDATE SET updated_at = now()
     RETURNING id`,
    [tenantId, key, paid ? 'Adjusted Paid Leave' : 'Adjusted Unpaid Leave', paid]
  );
  return rows[0].id;
}

// Apply ONE validated adjustment for an in-scope user. `branchId` is the user's resolved branch
// (attendance_records.branch_id is NOT NULL). Pure writes on req.db (the tenantContext txn).
async function applyAdjustment(db, tenantId, actorId, userId, branchId, date, mapped) {
  // Per-(tenant,user) advisory lock — serialise a concurrent punch/correction on the SAME row so
  // the upsert + leave rewrite are atomic against the Day-52 write path (same key shape).
  await takeLock(db, tenantId, userId);

  if (mapped.rec) {
    // Deterministic upsert of the muster-visible record. A bulk-adjust is an administrative
    // correction → flag is_corrected (distinguishes it from a real GPS punch) and DON'T touch
    // punch coords/times. DO UPDATE keeps it idempotent (re-Save = same row, same status).
    await db.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, attendance_date, status, is_corrected, corrected_by)
       VALUES ($1,$2,$3,$4,$5,TRUE,$6)
       ON CONFLICT (tenant_id, user_id, attendance_date)
       DO UPDATE SET status = EXCLUDED.status, is_corrected = TRUE,
                     corrected_by = EXCLUDED.corrected_by, updated_at = now()`,
      [tenantId, userId, branchId, date, mapped.rec, actorId]
    );
  } else {
    // No record for this cell (leave / absent) — clear any prior record so the muster does not
    // show a stale FD/HD (record beats leave; and an absent cell must have NO record at all).
    await db.query(
      'DELETE FROM anvatrix.attendance_records WHERE tenant_id=$1 AND user_id=$2 AND attendance_date=$3',
      [tenantId, userId, date]
    );
  }

  // Clear ALL approved leave covering this single day first (idempotency + authority) — only the
  // marker we are about to (re)write, if any, should survive. Scoped to the single date.
  await db.query(
    `DELETE FROM anvatrix.leave_requests
      WHERE tenant_id=$1 AND user_id=$2 AND status='approved'
        AND from_date <= $3::date AND to_date >= $3::date`,
    [tenantId, userId, date]
  );

  if (mapped.leave) {
    // L-DOMAIN-1: materialise the Day-1.5-readable marker — an approved single-day leave_request on
    // the system paid/unpaid type. THIS is what buildRegisterMatrix's lv CTE joins, so the recompute
    // sees PL/LWP (and docks an LWP via D4.2's unpaid_days). One row per (user, day) by construction.
    const ltId = await ensureSystemLeaveType(db, tenantId, mapped.leave === 'paid');
    await db.query(
      `INSERT INTO anvatrix.leave_requests
         (tenant_id, user_id, leave_type_id, from_date, to_date, is_half_day, total_days, status, approved_by_user_id, approved_at)
       VALUES ($1,$2,$3,$4,$4,FALSE,1,'approved',$5,now())`,
      [tenantId, userId, ltId, date, actorId]
    );
  }
}

// ── POST /v1/attendance/bulk-adjust ────────────────────────────────────────────────
// Shift assignment for one employee from an effective date. The register reads this
// effective-dated history per cell, so backdated fixes preserve old days and update future days.
router.patch('/register/day/shift', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      if (!(await shiftHistoryTableReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const parsed = registerShiftPatchSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { user_id: userId, effective_from: effectiveFrom, shift_id: shiftId } = parsed.data;

      const scope = await resolveRegisterScope(req, {});
      if (scope.error) return res.status(scope.status).json({ error: scope.error });
      const allowed = new Set(scope.branchIds);

      const target = await req.db.query(
        `SELECT u.id, u.branch_id,
                (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date AS branch_today
           FROM anvatrix.users u
           JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
          WHERE u.tenant_id=$1 AND u.id=$2 AND u.is_active AND u.role <> 'super_admin'`,
        [req.auth.tenantId, userId]
      );
      if (target.rows.length === 0) return res.status(404).json({ error: 'user_not_found' });
      const branchId = target.rows[0].branch_id;
      if (branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      if (!allowed.has(branchId)) return res.status(403).json({ error: 'out_of_scope' });

      const shift = await req.db.query(
        `SELECT id, name, to_char(start_time, 'HH24:MI') AS start_time,
                to_char(end_time, 'HH24:MI') AS end_time
           FROM anvatrix.shifts
          WHERE tenant_id=$1 AND id=$2 AND is_active`,
        [req.auth.tenantId, shiftId]
      );
      if (shift.rows.length === 0) return res.status(404).json({ error: 'shift_not_found' });

      const actorRef = (await req.db.query(
        'SELECT 1 FROM anvatrix.users WHERE tenant_id=$1 AND id=$2',
        [req.auth.tenantId, req.auth.userId]
      )).rowCount ? req.auth.userId : null;

      await takeLock(req.db, req.auth.tenantId, userId);
      await req.db.query(
        `INSERT INTO anvatrix.user_shift_assignments
           (tenant_id, user_id, shift_id, effective_from, created_by)
         VALUES ($1,$2,$3,$4,$5)
         ON CONFLICT (tenant_id, user_id, effective_from)
         DO UPDATE SET shift_id = EXCLUDED.shift_id,
                       created_by = EXCLUDED.created_by,
                       updated_at = now()`,
        [req.auth.tenantId, userId, shiftId, effectiveFrom, actorRef]
      );

      await req.db.query(
        `WITH latest AS (
           SELECT shift_id
             FROM anvatrix.user_shift_assignments
            WHERE tenant_id=$1 AND user_id=$2 AND effective_from <= $3::date
            ORDER BY effective_from DESC, updated_at DESC, created_at DESC
            LIMIT 1
         )
         UPDATE anvatrix.users u
            SET shift_id = latest.shift_id
           FROM latest
          WHERE u.tenant_id=$1 AND u.id=$2`,
        [req.auth.tenantId, userId, target.rows[0].branch_today]
      );

      return res.json({
        ok: true,
        assignment: {
          user_id: userId,
          effective_from: effectiveFrom,
          shift: shift.rows[0],
        },
      });
    } catch (e) { return next(e); }
  });

// Administrative edit of one register day: updates the raw punch-in/out times
// for a single in-scope employee/day. Status-only changes stay on /bulk-adjust.
router.patch('/register/day', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = registerDayPatchSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { user_id: userId, date, punch_in_at: punchInAt, punch_out_at: punchOutAt } = parsed.data;

      const scope = await resolveRegisterScope(req, {});
      if (scope.error) return res.status(scope.status).json({ error: scope.error });
      const allowed = new Set(scope.branchIds);

      const { rows } = await req.db.query(
        `SELECT id, branch_id
           FROM anvatrix.users
          WHERE tenant_id=$1 AND id=$2 AND is_active AND role <> 'super_admin'`,
        [req.auth.tenantId, userId]
      );
      if (rows.length === 0) return res.status(404).json({ error: 'user_not_found' });
      const branchId = rows[0].branch_id;
      if (branchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
      if (!allowed.has(branchId)) return res.status(403).json({ error: 'out_of_scope' });

      const actorRef = (await req.db.query(
        'SELECT 1 FROM anvatrix.users WHERE tenant_id=$1 AND id=$2',
        [req.auth.tenantId, req.auth.userId]
      )).rowCount ? req.auth.userId : null;

      await takeLock(req.db, req.auth.tenantId, userId);
      const shiftId = await resolveEffectiveShiftId(req.db, req.auth.tenantId, userId, date);
      const shiftCtx = (await req.db.query(
        `SELECT COALESCE(b.timezone,'Asia/Kolkata') AS tz,
                s.id AS shift_row_id, s.start_time, s.end_time,
                s.late_grace_min, s.half_day_after_late_min,
                s.absent_after_late_min, s.late_fine_slabs
           FROM anvatrix.branches b
           LEFT JOIN anvatrix.shifts s ON s.tenant_id=$1 AND s.id=$3
          WHERE b.tenant_id=$1 AND b.id=$2`,
        [req.auth.tenantId, branchId, shiftId]
      )).rows[0] || {};

      if (punchInAt == null && punchOutAt == null) {
        await req.db.query(
          'DELETE FROM anvatrix.attendance_records WHERE tenant_id=$1 AND user_id=$2 AND attendance_date=$3',
          [req.auth.tenantId, userId, date]
        );
        return res.json({ ok: true });
      }

      await req.db.query(
        `DELETE FROM anvatrix.leave_requests
          WHERE tenant_id=$1 AND user_id=$2 AND status='approved'
            AND from_date <= $3::date AND to_date >= $3::date`,
        [req.auth.tenantId, userId, date]
      );

      const hasShift = shiftCtx.shift_row_id != null && shiftCtx.start_time != null && shiftCtx.end_time != null;
      let lateMin = 0;
      let classified = { status: 'present', fine: 0 };
      if (punchInAt != null && hasShift) {
        const calc = (await req.db.query(
          `SELECT GREATEST(0, FLOOR(EXTRACT(EPOCH FROM ($1::timestamptz -
             ((CASE WHEN $4::time < $3::time AND ($1::timestamptz AT TIME ZONE $2)::time < $4::time
                    THEN ($5::date - 1) + $3::time
                    ELSE $5::date + $3::time END) AT TIME ZONE $2)
           ))/60))::int AS late_min`,
          [punchInAt, shiftCtx.tz, shiftCtx.start_time, shiftCtx.end_time, date]
        )).rows[0];
        lateMin = Number(calc?.late_min) || 0;
        classified = classifyLate(lateMin, safeShiftOf(shiftCtx));
      }

      // V2 Slice A (§3.7): an in-only admin edit is an HONEST missing-punch-out day, never a
      // lateness-classified 'present' with no out-time. Pre-migration DBs (status CHECK without
      // the value) keep the legacy classification for the deploy window.
      const mpReady = await hasAutocloseCols(req.db);
      const dayStatus = (punchInAt != null && punchOutAt == null && mpReady)
        ? 'missing_punch_out' : classified.status;

      await req.db.query(
        `INSERT INTO anvatrix.attendance_records
           (tenant_id, user_id, branch_id, shift_id, attendance_date, status, punch_in_at,
            punch_out_at, worked_minutes, late_minutes, late_fine_amount, is_corrected, corrected_by)
         VALUES (
           $1,$2,$3,$8,$4,$9,$5::timestamptz,$6::timestamptz,
           CASE
             WHEN $5::timestamptz IS NOT NULL AND $6::timestamptz IS NOT NULL
             THEN GREATEST(0, FLOOR(EXTRACT(EPOCH FROM ($6::timestamptz - $5::timestamptz)) / 60))::int
             ELSE 0
           END,
           $10,$11,TRUE,$7
         )
         ON CONFLICT (tenant_id, user_id, attendance_date)
         DO UPDATE SET
           shift_id = EXCLUDED.shift_id,
           punch_in_at = EXCLUDED.punch_in_at,
           punch_out_at = EXCLUDED.punch_out_at,
           late_minutes = EXCLUDED.late_minutes,
           late_fine_amount = EXCLUDED.late_fine_amount,
           worked_minutes = CASE
             WHEN EXCLUDED.punch_in_at IS NOT NULL AND EXCLUDED.punch_out_at IS NOT NULL
             THEN GREATEST(
               0,
               FLOOR(EXTRACT(EPOCH FROM (EXCLUDED.punch_out_at - EXCLUDED.punch_in_at)) / 60)::int
               - COALESCE(attendance_records.break_minutes_actual, 0)
             )
             ELSE 0
           END,
           status = EXCLUDED.status,
           is_corrected = TRUE,
           corrected_by = EXCLUDED.corrected_by,
           updated_at = now()`,
        [
          req.auth.tenantId, userId, branchId, date, punchInAt, punchOutAt,
          actorRef, shiftId, dayStatus, lateMin, Number(classified.fine) || 0,
        ]
      );

      // V2 Slice A (§3.7): recompute OVERTIME on every admin time edit (it was silently left
      // stale before) — same anchor as end-day/applyCorrection: OT = out − GREATEST(in,
      // shift_end) − grace, minus completed post-shift-end break minutes (psb).
      await req.db.query(
        `WITH se AS (
           SELECT CASE WHEN $5 THEN
             ((CASE WHEN $7::time <= $6::time THEN $2::date + 1 ELSE $2::date END + $7::time) AT TIME ZONE $8)
           ELSE NULL END AS shift_end_ts
         ),
         tgt AS (
           SELECT id FROM anvatrix.attendance_records
            WHERE tenant_id = $1 AND user_id = $9 AND attendance_date = $2
         ),
         psb AS (
           SELECT COALESCE(SUM(GREATEST(0,
                    FLOOR(EXTRACT(EPOCH FROM (b.ended_at - GREATEST(b.started_at, se.shift_end_ts)))/60)::int)),0) AS mins
             FROM anvatrix.attendance_breaks b, se, tgt
            WHERE b.attendance_record_id = tgt.id AND b.ended_at IS NOT NULL AND se.shift_end_ts IS NOT NULL
         )
         UPDATE anvatrix.attendance_records ar
            SET overtime_minutes = CASE
                  WHEN $3::timestamptz IS NULL OR $4::timestamptz IS NULL OR se.shift_end_ts IS NULL THEN 0
                  ELSE GREATEST(0, FLOOR(EXTRACT(EPOCH FROM ($4::timestamptz -
                         GREATEST($3::timestamptz, se.shift_end_ts)))/60)::int - psb.mins - $10)
                END,
                updated_at = now()
           FROM se, psb, tgt
          WHERE ar.id = tgt.id`,
        [req.auth.tenantId, date, punchInAt, punchOutAt, hasShift,
         shiftCtx.start_time ?? null, shiftCtx.end_time ?? null, shiftCtx.tz ?? 'Asia/Kolkata',
         userId, OT_GRACE_MIN]
      );

      return res.json({ ok: true });
    } catch (e) { return next(e); }
  });

// Bulk status adjustments for one or more register cells.
router.post('/bulk-adjust', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = bulkAdjustSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { adjustments } = parsed.data;

      // The SAME force-scope guard the register/export use: manager → [own branch];
      // admin/super_admin → every in-scope branch (no branch_id in the body — scope is per-id by
      // the user's branch). A null-branch manager 400s here, exactly as /register does.
      const scope = await resolveRegisterScope(req, {});
      if (scope.error) return res.status(scope.status).json({ error: scope.error });
      const allowed = new Set(scope.branchIds);

      // ONE set-based read of every referenced user's branch (in this tenant) → per-id scope check
      // without N round-trips. A user_id absent here is unknown/other-tenant (RLS already pins tenant).
      const userIds = [...new Set(adjustments.map((a) => a.user_id))];
      const { rows: urows } = await req.db.query(
        'SELECT id, branch_id FROM anvatrix.users WHERE tenant_id=$1 AND id = ANY($2::uuid[])',
        [req.auth.tenantId, userIds]
      );
      const branchOf = new Map(urows.map((u) => [u.id, u.branch_id]));

      // The audit actor for corrected_by / approved_by_user_id (both nullable FKs → users). Use the
      // caller's id ONLY when it resolves to a real users row in this tenant, else NULL — a token
      // whose subject is not a persisted user (e.g. a synthetic service principal) must not FK-fail
      // the whole batch; the correction still applies, just without an actor reference.
      const actorRef = (await req.db.query(
        'SELECT 1 FROM anvatrix.users WHERE tenant_id=$1 AND id=$2',
        [req.auth.tenantId, req.auth.userId]
      )).rowCount ? req.auth.userId : null;

      const results = [];
      let applied = 0;
      for (let i = 0; i < adjustments.length; i += 1) {
        const a = adjustments[i];
        // Per-id validation — each failure is local (207), never aborts the batch.
        if (!ADJUST_DATE.test(a.date) || !isRealCalendarDate(a.date)) { results.push({ index: i, user_id: a.user_id, date: a.date, ok: false, error: 'invalid_date' }); continue; }
        const mapped = STATUS_MAP[a.status];
        if (!mapped) { results.push({ index: i, user_id: a.user_id, date: a.date, ok: false, error: 'invalid_status' }); continue; }
        const branchId = branchOf.get(a.user_id);
        if (branchId === undefined) { results.push({ index: i, user_id: a.user_id, date: a.date, ok: false, error: 'user_not_found' }); continue; }
        // FORCE-SCOPE: the user's OWN branch must be in the caller's allowed set (a crafted
        // cross-branch user_id is rejected for THAT id). A null-branch user can't be scoped → fail it.
        if (branchId == null || !allowed.has(branchId)) { results.push({ index: i, user_id: a.user_id, date: a.date, ok: false, error: 'out_of_scope' }); continue; }

        await applyAdjustment(req.db, req.auth.tenantId, actorRef, a.user_id, branchId, a.date, mapped);
        applied += 1;
        results.push({ index: i, user_id: a.user_id, date: a.date, ok: true, status: a.status });
      }

      const failed = results.length - applied;
      // 207 when the batch is mixed (some failed); 200 when every id committed. (Never 5xx for a
      // per-id business failure — those are reported in `results`, the txn still COMMITs the good ids.)
      const code = failed > 0 ? 207 : 200;
      return res.status(code).json({ applied, failed, results });
    } catch (e) { return next(e); }
  });

// EXPORT — the router stays the module default (server.js does `app.use('/v1/attendance',
// require('./attendance'))`; a router is a function, so attaching the helpers as properties keeps
// that mount working UNCHANGED). The payroll run engine (routes/payrollRuns.js) imports
// buildMusterSummary off this same export — derived days flow through ONE classifier (Day 5 step 1).
router._test = {
  queueSchema,
  correctionFilterOptionsSchema,
  buildCorrectionQueueFilter,
  buildCorrectionListSql,
  buildCorrectionCountSql,
  buildCorrectionExportSql,
  buildCorrectionFilterOptionsQueries,
};
module.exports = router;
module.exports.buildMusterSummary = buildMusterSummary;
// HRMS Phase 4 (Day 1) — the per-employee Attendance Permissions route reuses this EXACT register
// force-scope guard so the matrix/PATCH/bulk can never widen a manager beyond their own branch
// (one shared resolver = one place to audit the scope rule). Attached like buildMusterSummary above.
module.exports.resolveRegisterScope = resolveRegisterScope;
