-- DEV/TEST seed (not a migration): mark Meta's default 'hello_world' template as APPROVED for the
-- Cloud API tenant, so the CRM can send it as an end-to-end send-path test (an approved template
-- bypasses the 24h service window, so no inbound is needed). 'hello_world' is pre-approved by Meta
-- on every WABA, so this is an accurate status. Safe to delete the row + this file afterwards.
--
-- Run on the SAME DB the backend uses (NOT the Neon web console, which may be on another branch):
--     node db/run-sql.js seed-hello-world-template.sql
INSERT INTO anvatrix.whatsapp_templates (tenant_id, name, language, category, body, status)
SELECT tenant_id, 'hello_world', 'en_US', 'UTILITY', 'Hello World', 'approved'
FROM anvatrix.tenant_comms_config
WHERE wa_active_bsp = 'cloud_api'
ON CONFLICT (tenant_id, name, language) DO UPDATE SET status = 'approved';
