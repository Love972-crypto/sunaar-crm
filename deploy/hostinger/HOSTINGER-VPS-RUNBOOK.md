# 🖥️ Anvatrix AI CRM — Hostinger VPS Deploy Runbook

> **This REPLACES only the *deploy mechanism* of `LAUNCH-RUNBOOK.md`** (its §2 Render
> deploy + §5 static host) with a **single Hostinger VPS** running **Node + PM2 + nginx
> + certbot**. Everything else in `LAUNCH-RUNBOOK.md` stays **exactly the same** and is
> referenced below — its **§1** (prod env), **§3** (migrations + seeds), **§4** (Razorpay
> live), **§7** (monitors), **§8** (first paid charge), **§9** (rollback).
>
> **Stack (locked):** database = **Neon** (managed — keep it); app run = **PM2 + nginx**.
> Backend **code needs zero changes** — `app.set('trust proxy', 1)`, the `/health`
> liveness route, the raw-body Razorpay webhook, and graceful SIGTERM/SIGINT shutdown are
> already in `src/server.js`.
>
> Every step that touches the server or a live switch is **owner-hand (Vipin)** 🚩. The
> agent authored these files + steps; the agent runs nothing.

---

## 0 — The one-folder layout (everything in `/var/www/anvatrix/`)

```
/var/www/anvatrix/                 ← THE one app folder (git clone of the repo)
├── backend/                       ← Node API — PM2 runs this; backend/.env lives here
│   ├── src/  db/  …
│   ├── .env                       ← prod secrets (chmod 600)
│   └── firebase-service-account.json   ← (chmod 600)
├── app/                           ← Flutter SOURCE (not built on the VPS)
├── deploy/hostinger/              ← these scripts + configs (came with the clone)
├── web/                           ← Flutter web BUILD (uploaded from your laptop) → crm.anvatrix.org
├── admin/                         ← (optional) separate admin build → admin.anvatrix.org
└── logs/                          ← PM2 out/err logs
```

```
What runs where:
  nginx  :443  crmapi.anvatrix.org  ──proxy──►  127.0.0.1:3000  (PM2 → node src/server.js)
  nginx  :443  crm.anvatrix.org     ──static─►  /var/www/anvatrix/web
  Neon (managed, external)          ◄──────────  the backend connects out over TLS
```

**Prereqs** 🚩
- A Hostinger VPS, **Ubuntu 22.04 or 24.04**, with root/sudo SSH access.
- A **prod Neon** project created (connection string + the `anvatrix_app` /
  `anvatrix_platform_app` roles, or use `neondb_owner` until the RLS roles exist).
- DNS access for `anvatrix.org` (we point `crmapi` / `crm` / optional `admin`).
- All the prod secrets ready (Razorpay live, R2, SMTP for admin@anvatrix.org, JWT, GST).

---

## Step 1 — one-time server setup 🚩

SSH into the VPS as a sudo user, then:

```bash
# get the code first (so the script is available). Use HTTPS + a GitHub token, or a deploy key,
# for a private repo. Clone INTO the app folder location:
sudo mkdir -p /var/www && sudo chown "$USER":"$USER" /var/www
git clone https://github.com/<your-org>/<your-repo>.git /var/www/anvatrix
cd /var/www/anvatrix

# install Node 20 + PM2 + nginx + certbot + ufw + psql, create folders, enable firewall:
sudo bash deploy/hostinger/server-setup.sh
```

> If the repo is **private** and `git clone` asks for a password: create a GitHub
> **Personal Access Token** (repo-read scope) and use it as the password, or add an SSH
> **deploy key**. (One-time.)

Verify: `node -v` (≥ v20.6), `pm2 -v`, `nginx -v` all print.

---

## Step 2 — backend `.env` + secrets 🚩

```bash
cd /var/www/anvatrix
cp deploy/hostinger/.env.production.example backend/.env
nano backend/.env          # fill EVERY value (Neon, JWT, SMTP, R2, Razorpay LIVE, GST_SELLER_*)
chmod 600 backend/.env

# Firebase push: upload the service-account JSON to backend/ and lock it down:
#   (from your laptop)  scp firebase-service-account.json  user@vps:/var/www/anvatrix/backend/
chmod 600 backend/firebase-service-account.json
```

The full meaning of each var is in `LAUNCH-RUNBOOK.md` **§1** (the env table). Generate
secrets locally:
```bash
node -e "console.log(require('crypto').randomBytes(48).toString('hex'))"   # each JWT_* secret
node -e "console.log(require('crypto').randomBytes(24).toString('hex'))"   # RAZORPAY_WEBHOOK_SECRET
```

---

## Step 3 — prod migrations + seeds (BEFORE the first signup) 🚩

> 🔴 Run these **once**, in the **load-bearing order**, or new-tenant provisioning 503s and
> the first invoice loud-fails. This is **identical to `LAUNCH-RUNBOOK.md` §3** — run those
> exact commands here, from the VPS (node + the prod `.env` are present):

```bash
cd /var/www/anvatrix/backend
npm ci                       # full deps once (migrations use db/ scripts)
# …then run LAUNCH-RUNBOOK.md §3 top-to-bottom:
#   npm run migrate
#   node db/run-sql.js migrate-gst-invoice-tables.sql
#   node db/run-sql.js migrate-leave-tables.sql
#   node db/run-sql.js migrate-channel-connections.sql
#   node db/run-sql.js migrate-facebook-oauth-sessions.sql
#   node db/run-sql.js migrate-ai-inbound-jobs.sql
#   node db/run-sql.js migrate-social-inbox.sql
#   npm run migrate:rls
#   node db/run-sql.js migrate-meta-webhook-spool.sql
#   node db/run-sql.js migrate-leave-halfday-check.sql
#   node db/run-sql.js migrate-onboarding-drip.sql
#   …(the remaining additive migrations)…
#   npm run seed:platform   seed:razorpay (needs LIVE keys — Step 7)   seed:templates   seed:gst
# Then run the §3 verifier queries (psql is installed) — every gate must be green.
node db/check-migrations.js --strict   # every required gate must pass
```

> `seed:razorpay` needs the **LIVE** Razorpay keys (it creates real plan objects) — do the
> Razorpay key swap (`LAUNCH-RUNBOOK.md` §4) first, then run it.

---

## Step 4 — start the backend with PM2 🚩

```bash
cd /var/www/anvatrix
pm2 start deploy/hostinger/ecosystem.config.js
pm2 logs anvatrix-backend --lines 50      # watch it boot ("[boot] anvatrix-backend listening")

# liveness (no DB):
curl -s http://127.0.0.1:3000/health      # → ok

# 🔴 make it survive a VPS reboot:
pm2 startup systemd                        # prints ONE `sudo env … pm2 startup …` line — run it
pm2 save                                   # snapshot the process list
```

> The single PM2 process also runs all 7 in-process sweepers (reminders, SLA, import
> cleanup, dunning, attendance reminders, leave accrual, onboarding drip). **No separate
> worker/cron is needed.** `ecosystem.config.js` pins `instances:1 + fork` on purpose —
> never switch it to cluster (the sweepers would double-fire).

---

## Step 5 — nginx + HTTPS 🚩

```bash
# API reverse proxy:
sudo cp deploy/hostinger/nginx/crmapi.anvatrix.org.conf /etc/nginx/sites-available/
sudo ln -s /etc/nginx/sites-available/crmapi.anvatrix.org.conf /etc/nginx/sites-enabled/

# Flutter web:
sudo cp deploy/hostinger/nginx/crm.anvatrix.org.conf /etc/nginx/sites-available/
sudo ln -s /etc/nginx/sites-available/crm.anvatrix.org.conf /etc/nginx/sites-enabled/
# (admin only if it's a separate build — see admin.anvatrix.org.conf header)

sudo rm -f /etc/nginx/sites-enabled/default   # drop the default placeholder site
sudo nginx -t && sudo systemctl reload nginx

# HTTPS via Let's Encrypt (certbot edits the conf to add :443 + an 80→443 redirect):
sudo certbot --nginx -d crmapi.anvatrix.org
sudo certbot --nginx -d crm.anvatrix.org
sudo certbot renew --dry-run                  # confirm auto-renew works (certbot installs a timer)
```

> After Certbot has edited either installed site, never repeat the two `sudo cp`
> bootstrap commands over the live files. Back up and merge future location/proxy
> changes into the active `443 ssl` server, inspect with `sudo nginx -T`, then run
> `sudo nginx -t` before reload. In particular, follow
> `META-APP-LINKS-RUNBOOK.md` for the three native-association JSON routes.

> 🔴 **Run certbot only AFTER DNS (Step 7) points the subdomains at this VPS** — the
> HTTP-01 challenge needs the name to resolve here. If you do nginx before DNS, come back
> and run the certbot lines once DNS has propagated.

---

## Step 6 — Flutter web (build on laptop, upload) 🚩

On **your laptop** (where Flutter lives — the VPS has no Flutter SDK):

Use an owner-approved upstream commit in a dedicated clean checkout. Require
`git status --porcelain` to be empty and record `git rev-parse HEAD`; do not build
or upload the broad development worktree. For a Meta release, the backend must
deploy the same commit. Review
[`META-PRODUCTION-PREFLIGHT.md`](../../backend/docs/META-PRODUCTION-PREFLIGHT.md)
and run its applicable pre-deploy gates before upload, then run its public, live,
and final gates after both backend and web are deployed from that commit.

```bash
# from the repo root on your laptop:
VPS=user@<vps-ip>  bash deploy/hostinger/deploy-web.sh
# with error reporting:  SENTRY_DSN=https://...  VPS=user@<vps-ip>  bash deploy/hostinger/deploy-web.sh
```

This writes only the public FCM key to `app/.env`; the API host is selected at
runtime from the app hostname by `core/env.dart`. It runs
`flutter build web --release`, checks that the production API host is compiled
in, then `rsync`s `build/web/` → `/var/www/anvatrix/web/`.

---

## Step 7 — DNS + Cloudflare note 🚩

Point **A records** at the VPS IPv4:

| Host | Type | Value |
|------|------|-------|
| `crmapi.anvatrix.org` | A | `<your VPS IP>` |
| `crm.anvatrix.org` | A | `<your VPS IP>` |
| `admin.anvatrix.org` | A | `<your VPS IP>` (only if you ship a separate admin build) |
| `anvatrix.org` (apex) | A | `<your VPS IP>` or your marketing host (your call) |

> 🔴 **Cloudflare proxy + rate limiting:** the app trusts **one** proxy hop (nginx). If you
> put **`crmapi` behind Cloudflare's orange-cloud proxy**, the app sees Cloudflare's IP for
> *every* user → rate limiting buckets everyone together. **Recommended: keep `crmapi`
> DNS-only (grey cloud)** — nginx + Let's Encrypt handle TLS directly. (`crm` can be either.)
> If you must proxy the API, add the `real_ip` lines noted at the bottom of
> `crmapi.anvatrix.org.conf`.

After DNS propagates, run the Step-5 certbot commands, then the smoke tests below.

---

## Step 8 — smoke tests ✅

```bash
# API is live over HTTPS (these never touch the DB):
curl -s https://crmapi.anvatrix.org/         # → {"ok":true,"service":"anvatrix-backend","env":"production"}
curl -s https://crmapi.anvatrix.org/health    # → liveness ok
```
Then in a fresh browser: open **https://crm.anvatrix.org**, log in, land on the dashboard.
DevTools → Network: requests go to `https://crmapi.anvatrix.org/...` and return **200** (no
CORS error, no `localhost`, no 401-loop). → `LAUNCH-RUNBOOK.md` §5 step 4 for the full check.

---

## Step 9 — the rest of go-live (unchanged) 🚩

These are **identical to `LAUNCH-RUNBOOK.md`** — just substitute "the VPS" for "Render":
- **§4 Razorpay LIVE** — swap keys, register the webhook at
  `https://crmapi.anvatrix.org/v1/billing/webhook`, verify the signature path.
- **§7 Monitors** — UptimeRobot → `https://crmapi.anvatrix.org/health` (5-min); Sentry DSN
  in `backend/.env` then `pm2 reload …`; PagerDuty; **prove each path**.
- **§8 First PAID signup → charge → GST invoice → 🎉.**

---

## Day-2 ops (after launch)

Every deployment starts from an owner-approved upstream commit in a clean
checkout (`git status --porcelain` empty). Record the commit SHA and deploy the
same SHA to backend and web. Meta releases must pass the mandatory
[`META-PRODUCTION-PREFLIGHT.md`](../../backend/docs/META-PRODUCTION-PREFLIGHT.md)
before client onboarding.

| Task | Command |
|------|---------|
| **Ship a backend update** | on the VPS: `bash deploy/hostinger/deploy.sh` (git pull → `npm ci --omit=dev` → graceful `pm2 reload`) |
| **Ship a web update** | on the laptop: `VPS=user@host bash deploy/hostinger/deploy-web.sh` |
| **View logs** | `pm2 logs anvatrix-backend` · files in `/var/www/anvatrix/logs/` |
| **Process status** | `pm2 status` · `pm2 monit` |
| **Restart** | `pm2 reload anvatrix-backend` (graceful) |
| **Rollback (bad code deploy)** | `cd /var/www/anvatrix && git log --oneline -5` → `git checkout <last-good-sha>` → `cd backend && npm ci --omit=dev` → `pm2 reload deploy/hostinger/ecosystem.config.js` |
| **Rollback (data loss)** | Neon **PITR** per `RUNBOOK.md` (unchanged — Neon is still the DB) |
| **Renew TLS** | automatic (certbot timer); check with `sudo certbot renew --dry-run` |

> 🔴 `deploy.sh` deliberately does **NOT** run migrations. When a release changes the
> schema, run that release's migration **by hand** (the `LAUNCH-RUNBOOK.md` §3 pattern)
> before/after the reload, as the change requires.

---

## Verify checklist (before you call it live) ✅

- [ ] `server-setup.sh` ran clean; `node -v` ≥ 20.6, `pm2 -v`, `nginx -v` all print.
- [ ] `backend/.env` filled + `chmod 600`; firebase JSON uploaded + `chmod 600`.
- [ ] Migrations + seeds ran in order; `node db/check-migrations.js` = green; §3 verifier queries pass.
- [ ] For a Meta release, the full Meta production preflight passes and both Facebook and Instagram owner-activation smokes pass independently without changing the other channel.
- [ ] `pm2 status` shows `anvatrix-backend` **online**, `fork`, **1** instance; `pm2 startup` + `pm2 save` done (reboot-safe).
- [ ] `curl https://crmapi.anvatrix.org/health` → ok over HTTPS; cert valid.
- [ ] `https://crm.anvatrix.org` logs in; Network calls hit `crmapi…` (not localhost), 200, no CORS error.
- [ ] `crmapi` is DNS-only on Cloudflare (or `real_ip` configured) so rate limiting sees real client IPs.
- [ ] Razorpay live webhook registered + signature-verified; monitors proven (`LAUNCH-RUNBOOK.md` §4/§7).

---

## Step 10 — distributed tracing (Day 201; optional, do anytime after launch) 📡

Vendor-neutral OTLP tracing (Grafana Cloud Tempo is the documented target; Honeycomb or any
OTLP backend works the same). **Code is already deployed & inert** — nothing changes until the
env vars exist. Design + guarantees: `docs/DAY201-PLAN.md`.

```bash
# 1. Create the account (owner-hand, ~5 min): grafana.com free tier → your stack →
#    Connections → "OpenTelemetry (OTLP)" → note the OTLP gateway endpoint + generate an
#    API token scoped to traces ingest. Compute the header value:
#      echo -n "<instanceID>:<token>" | base64 -w0
# 2. Append to /var/www/anvatrix/backend/.env  (chmod 600 stays):
#      OTEL_EXPORTER_OTLP_ENDPOINT=https://otlp-gateway-prod-<region>.grafana.net/otlp
#      OTEL_EXPORTER_OTLP_HEADERS=Authorization=Basic <that-base64>
#      TRACING_SAMPLE_RATIO=1     # pre-launch: trace everything; drop to 0.1 at public launch
# 3. pm2 reload deploy/hostinger/ecosystem.config.js && pm2 logs anvatrix-backend --lines 20
#    → must print "[tracing] OTLP export ENABLED"
# 4. curl -s https://crmapi.anvatrix.org/health | grep '"tracing":true'
# 5. Grafana → Explore → Tempo → search service "anvatrix-backend" → traces appear within
#    ~1 min of real traffic (10% of requests at the default ratio).
```

Safety notes: tracing never sends query strings, bind values, tokens, or bodies (span URLs are
query-stripped + embed-token-redacted; `db.statement` is parameterized SQL text only); inbound
`traceparent` from callers is ignored, so outsiders can't inflate the sampled volume; a Grafana
outage only drops spans (3s exporter deadline) — it can never block a request or a deploy.
Rollback = remove the two env lines + `pm2 reload`.
