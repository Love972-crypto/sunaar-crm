// ============================================================================
// Notification preferences — should a PUSH go out?  (apptask Day-28 T3/T4)
// ============================================================================
// IN-APP notifications are ALWAYS stored (the bell/notification center). This gates
// ONLY the FCM push: suppressed when the user MUTED this event_type's push, OR when
// their QUIET HOURS (evaluated in the tenant's timezone) are active. A user with no
// preferences row gets every push (default-on). A lookup error fails OPEN — a prefs
// query must never silently swallow a real notification.

/**
 * @param {import('pg').PoolClient|import('pg').Pool} db  any connection (the sweepers
 *   use the cross-tenant adminPool / their txn client — the WHERE pins tenant+user).
 * @returns {Promise<boolean>} true ⇒ send the push.
 */
async function pushAllowed(db, tenantId, userId, eventType, { ignoreQuietHours = false } = {}) {
  try {
    const { rows } = await db.query(
      `SELECT
         (np.muted_push_events @> ARRAY[$3]::text[]) AS muted,
         (np.quiet_hours_enabled
            AND np.quiet_start IS NOT NULL AND np.quiet_end IS NOT NULL
            AND CASE
              WHEN np.quiet_start <= np.quiet_end
                THEN local_t.t BETWEEN np.quiet_start AND np.quiet_end
              ELSE (local_t.t >= np.quiet_start OR local_t.t <= np.quiet_end)
            END) AS in_quiet
       FROM anvatrix.notification_preferences np
       JOIN anvatrix.tenants t ON t.id = np.tenant_id
       CROSS JOIN LATERAL (
         -- Truncate to the MINUTE: the UI only picks HH:MM and quiet_start/quiet_end are
         -- stored minute-granular (':00' seconds). Comparing a sub-second now()::time against
         -- an inclusive end bound would exclude the whole end minute (e.g. a push at 23:59:30
         -- leaks past an all-day 00:00–23:59 window). Minute-truncation makes both sides match.
         SELECT date_trunc('minute', now() AT TIME ZONE COALESCE(t.settings->>'timezone', 'Asia/Kolkata'))::time AS t
       ) local_t
       WHERE np.user_id = $2 AND np.tenant_id = $1`,
      [tenantId, userId, eventType]
    );
    if (rows.length === 0) return true; // no prefs row → default-on
    // Time-critical reminders (e.g. punch in/out) may bypass quiet-hours — they're only useful
    // at the exact shift boundary — but an explicit MUTE of the event is ALWAYS honored.
    if (ignoreQuietHours) return !rows[0].muted;
    return !rows[0].muted && !rows[0].in_quiet;
  } catch (e) {
    // A preferences lookup must NEVER break notification delivery — fail OPEN.
    return true;
  }
}

module.exports = { pushAllowed };
