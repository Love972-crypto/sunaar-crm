# White-Label Custom Domain (CNAME) — Concierge Ops Runbook

> **Status:** D186 V1 = **concierge** activation. The tenant self-serves DNS verification in-app; an
> operator runs the ops cutover (nginx + certbot + Firebase) and flips the domain `active`. — 2026-07-02

## Why concierge (not fully self-serve)

Auth is bearer-token based (no cookies), so a CNAME'd tenant domain does **not** break sign-in. But four
per-domain steps still need an operator: an nginx `server_name`, a Let's Encrypt cert, a `CORS_ORIGINS`
entry, and a Firebase authorized domain. V1 automates the DNS **verification** and the CORS allowlist
(dynamic, DB-driven); the operator does the rest and flips the switch.

## The tenant's self-serve part (in-app, Enterprise plan)

`Settings → Branding → Custom domain`:
1. Admin enters `crm.acme.com` → backend mints a TXT challenge (`_anvatrix-challenge.crm.acme.com` =
   `anvatrix-verify=<token>`), status `pending`.
2. Admin adds that TXT record **and** CNAMEs `crm.acme.com` → `crm.anvatrix.org` at their DNS provider.
3. Admin clicks **Verify** → backend does a live DNS TXT lookup; on match, status → `pending_activation`.

At `pending_activation` the app tells the admin: *"Verified — our team is activating your domain."*

## Operator activation checklist (per verified domain)

Do these only once the tenant shows `pending_activation` (`GET /platform/tenants/:id/rate-limit`-style
tooling, or query `settings->'white_label'`):

1. **nginx**: add a server block for the domain (copy `deploy/hostinger/nginx/crm.anvatrix.org.conf`,
   change `server_name crm.acme.com;`, keep the same web root + SPA fallback + the `X-Frame-Options`/CSP
   framing defense). The SPA build is identical (tenant resolved client-side from the login/JWT) — no
   per-tenant build.
2. **TLS**: `certbot --nginx -d crm.acme.com` (HTTP-01). No wildcard cert exists; one cert per domain.
   Confirm auto-renew (`certbot renew --dry-run`).
3. **CORS**: nothing to edit — the dynamic allowlist (`services/whiteLabel.activeDomains`) picks the
   domain up automatically the moment it goes `active` (60s cache). The static `CORS_ORIGINS` env is
   only for the first-party `crm.anvatrix.org`/`admin.anvatrix.org`.
4. **Firebase**: add `crm.acme.com` to the Firebase Console → Authentication/Hosting **authorized
   domains** (web push / any Firebase-adjacent flow). This is a console step, no code.
5. **Activate**: `POST /platform/tenants/:id/domain/activate` (platform-staff). This flips
   `settings.white_label.domain_status = 'active'` and invalidates the CORS domain cache → the browser
   at `https://crm.acme.com` is now an allowed cross-origin caller of `crmapi.anvatrix.org`.
6. **Smoke-test** from the new domain: load the SPA, log in, a couple of authed calls (CORS must pass),
   web push if used.

## Deactivate / remove

- `POST /platform/tenants/:id/domain/deactivate` → back to `pending_activation` (drops it from the CORS
  allowlist; leaves nginx/cert in place for a quick re-activate).
- Tenant `DELETE /v1/white-label/domain` clears the domain entirely (then remove the nginx block + cert).

## Notes

- The API is always `crmapi.anvatrix.org` (never per-tenant) — only the **web app** hostname changes.
- Reserved: a tenant cannot claim any `*.anvatrix.{org,com,in}` domain; each custom domain is unique
  across tenants (enforced at registration).
