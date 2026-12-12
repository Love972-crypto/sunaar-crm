-- Owner order 22-Aug-2026 ("unko leads se delete krdo") — one-time cleanup of the CRM
-- leads that the retired social auto-create rule manufactured from Facebook/Instagram
-- DMs/comments. Going forward the rule itself is gone (socialEventSweeper no longer
-- creates customers); this removes the residue so the Leads page shows only real leads
-- (Lead Ads + manual). The person's Social Inbox thread is untouched — the FK SET NULLs
-- on social_identities/social_threads simply unlink it back to the normal inbox state.
--
-- STRICTLY conservative: a customer is deleted ONLY when every guard proves it is pure
-- auto-created residue nobody ever worked:
--   * still lifecycle_stage='lead'
--   * its ONLY source row is the auto-created social one — source instagram_dm /
--     facebook_message with NO metadata.linked_from marker (the manual inbox link always
--     stamps linked_from='social_inbox'; a lead a human linked is never touched)
--   * no notes text on the customer
--   * zero activity anywhere: no tasks, no call logs/recordings, no conversations
--     (customer_communications), no broadcast targeting, no stage transitions, no
--     consent/cost/DPDP rows, no lead-ads job reference
-- Anything failing one guard stays exactly as it is (delete it manually if unwanted).
--
-- Idempotent: after the first run nothing matches. Data-only DELETE on already-RLS
-- tables (runs as the migration owner) → afterRls, NO rls.sql change.
SET search_path = anvatrix, public;

WITH junk AS (
  SELECT c.tenant_id, c.id
    FROM anvatrix.customers c
   WHERE c.lifecycle_stage = 'lead'
     AND (c.notes IS NULL OR btrim(c.notes) = '')
     AND (
       SELECT count(*) FROM anvatrix.customer_sources cs
        WHERE cs.tenant_id = c.tenant_id AND cs.customer_id = c.id
     ) = 1
     AND EXISTS (
       SELECT 1 FROM anvatrix.customer_sources cs
        WHERE cs.tenant_id = c.tenant_id AND cs.customer_id = c.id
          AND cs.source IN ('instagram_dm', 'facebook_message')
          AND cs.metadata->>'linked_from' IS NULL
     )
     AND NOT EXISTS (SELECT 1 FROM anvatrix.tasks t
                      WHERE t.tenant_id = c.tenant_id AND t.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.call_logs cl
                      WHERE cl.tenant_id = c.tenant_id AND cl.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.call_recordings cr
                      WHERE cr.tenant_id = c.tenant_id AND cr.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.customer_communications cc
                      WHERE cc.tenant_id = c.tenant_id AND cc.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.wa_broadcast_recipients wr
                      WHERE wr.tenant_id = c.tenant_id AND wr.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.customer_stage_transitions st
                      WHERE st.tenant_id = c.tenant_id AND st.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.consent_audit_log cal
                      WHERE cal.tenant_id = c.tenant_id AND cal.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.communication_costs co
                      WHERE co.tenant_id = c.tenant_id AND co.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.dpdp_requests dr
                      WHERE dr.tenant_id = c.tenant_id AND dr.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM anvatrix.ai_inbound_jobs aj
                      WHERE aj.tenant_id = c.tenant_id AND aj.customer_id = c.id)
),
-- sheet_sync_rows has no FK; drop the mirror bookkeeping rows so nothing dangles.
-- The historical line already written in the tenant's spreadsheet stays as plain text.
sheet_cleanup AS (
  DELETE FROM anvatrix.sheet_sync_rows sr
   USING junk j
   WHERE sr.tenant_id = j.tenant_id AND sr.customer_id = j.id
  RETURNING sr.id
)
DELETE FROM anvatrix.customers c
 USING junk j
 WHERE c.tenant_id = j.tenant_id AND c.id = j.id;
