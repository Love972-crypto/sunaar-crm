-- ============================================================================
-- AI agents — structured capture + template actions (23-Aug-2026, owner ask: "agar user structured
-- way me output lena chahe — name, number, city, user msg, AI reply — ya WhatsApp par kisi sawaal
-- pe template bhejna chahe to?").
--
--   ai_agents.capture_fields   — which details the agent should pick out of the chat and write to
--                                the CRM record: [{ key, label, target }] where target is
--                                'customer.<column>' (name/city/state/email/pincode/notes) or
--                                'custom.<key>' (customers.custom_fields).
--   ai_agents.template_actions — approved WhatsApp templates the agent MAY send, each with a plain
--                                "use when" line: [{ name, language, when }]. The agent can only
--                                ever name a template from this list.
--   ai_conversations.captured  — everything captured so far in this thread (merged).
--   ai_reply_jobs.captured/action — per-message audit: what was picked out, what was sent.
--
-- Additive ALTERs on already-RLS tables → afterRls, no rls.sql change. Idempotent.
-- ============================================================================
BEGIN;

ALTER TABLE anvatrix.ai_agents
  ADD COLUMN IF NOT EXISTS capture_fields   JSONB NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS template_actions JSONB NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE anvatrix.ai_conversations
  ADD COLUMN IF NOT EXISTS captured JSONB NOT NULL DEFAULT '{}'::jsonb;

ALTER TABLE anvatrix.ai_reply_jobs
  ADD COLUMN IF NOT EXISTS captured JSONB,   -- { city: 'Jaipur', budget: '50k' }
  ADD COLUMN IF NOT EXISTS action   JSONB;   -- { type: 'template', name: 'price_list', status: 'sent' }

COMMIT;
