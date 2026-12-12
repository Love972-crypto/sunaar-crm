# 🪟 Web Deploy from Windows — Anvatrix CRM (`scp` + `tar`)

> Copy-paste runbook to push a **new Flutter web build** to the live Hostinger VPS
> **from a Windows laptop**. Use this instead of `deploy-web.sh` — that script uses
> `rsync`, which Windows doesn't ship. This updates **only the web frontend** at
> **https://crm.anvatrix.org**.
>
> ✅ **Nothing here touches the backend or the database** — no migrations, no PM2 restart.

---

## When to use
- You changed Flutter (`app/`) code and want it live (login UI, a bug fix, etc.).
- The VPS is already set up (`https://crmapi.anvatrix.org/health` returns `ok`).
  First-time server setup is the full **`HOSTINGER-VPS-RUNBOOK.md`** — not this doc.

## Prerequisites (Windows 11 — all built-in)
- `flutter` on PATH.
- `tar` and `scp` — both ship with Windows 10/11 (bsdtar + OpenSSH). Verify: `tar --version`.
- SSH access to the VPS (the same `user@ip` you normally use).
- An owner-approved committed and pushed release in a dedicated clean checkout.
  Require `git status --porcelain` to be empty, record `git rev-parse HEAD`, and
  deploy the same commit to the backend. For Meta changes, review the mandatory
  [Meta production preflight](../../backend/docs/META-PRODUCTION-PREFLIGHT.md),
  run its applicable pre-deploy gates before upload, then run its public, live,
  and final gates after both backend and web deploy from that commit.

## API URL — nothing to set ✅
`app/.env` has **no** `API_BASE_URL` (commented out on purpose). The app auto-resolves the
backend from its own hostname at runtime (`core/env.dart` → `core/api_host_web.dart`):

| App is served from | Talks to |
|--------------------|----------|
| `crm.anvatrix.org` (prod) | `https://crmapi.anvatrix.org` |
| `localhost` (your `flutter run`) | `http://localhost:3000` |

So the **same build is correct live and locally — never edit `.env` for a deploy.**

---

## Step 1 — Laptop: build + tar + upload  (PowerShell)

```powershell
cd "D:\Apps\Anvatrix AI CRM\app"
flutter build web --release --no-web-resources-cdn
tar -c -z -f build/web.tar.gz -C build web
scp "D:\Apps\Anvatrix AI CRM\app\build\web.tar.gz" root@***REDACTED***:/var/www/anvatrix/
```

- `--no-web-resources-cdn` is NOT optional: without it the app fetches its renderer from
  `gstatic.com` and cannot paint until that resolves. That URL answered **404** on
  13-Sep-2026 and the app hung on its splash. `deploy-web.sh` aborts if the flag is missing.
- `-C build web` archives the `web/` folder (so it extracts back into `web/` on the VPS).
- Replace `root@***REDACTED***` with **your** SSH `user@ip`.
- Crash reporting (optional): `flutter build web --release --no-web-resources-cdn --dart-define=SENTRY_DSN=<dsn>`

## Step 2 — VPS (SSH): swap in the new build

```bash
cd /var/www/anvatrix && rm -rf web && tar -xzf web.tar.gz && restorecon -R web && rm web.tar.gz
```

> ⚠️ **`restorecon` is for SELinux (AlmaLinux / CentOS / Rocky).** If your VPS is
> **Ubuntu / Debian**, drop it (otherwise it's "command not found" and stops the chain):
>
> ```bash
> cd /var/www/anvatrix && rm -rf web && tar -xzf web.tar.gz && rm web.tar.gz
> ```

## Step 3 — Verify in the browser

Open **https://crm.anvatrix.org** → **hard refresh `Ctrl+Shift+R`** (clears the cached old build).
Then DevTools (`F12`) → **Network**: API calls go to `https://crmapi.anvatrix.org/...`,
return **200**, with **no** `localhost` and **no** CORS error. Log in → dashboard. ✅

For the WhatsApp self-serve popup path, also run this from the repo root:

```powershell
powershell -ExecutionPolicy Bypass -File deploy/hostinger/check-whatsapp-popup-live.ps1
```

It verifies that `crm.anvatrix.org` serves the cache-busted reliable Meta OAuth
bridge and the `/whatsapp_embedded_signup_callback.html` static callback page,
including popup-close detection, bounded partial handshakes, real cancellation,
and opener-independent callback fallback instead of an old bridge or SPA fallback.

---

## Notes

- **Seeing `localhost` inside `main.dart.js` is NORMAL.** The auto-resolver compiles *both*
  hosts in; the runtime hostname picks the right one. The real proof is the Network tab (Step 3).
- Optional build self-check (laptop, after `flutter build web`):
  ```powershell
  Select-String -Path "build\web\main.dart.js" -Pattern "crmapi.anvatrix.org" -SimpleMatch -List
  ```
  A match = the prod host is compiled in.
- The `login_hero.html` intro animation lives in `app/web/` → it's copied into `build/web/`
  automatically, so it ships with every web build.
- Brief gap: `rm -rf web` → `tar -xzf` leaves `web/` missing for ~1s (nginx 404s). Fine at low traffic.

## Rollback

Keep the previous `web.tar.gz` (rename it before overwriting), **or** rebuild from the last
good commit and redeploy:

```powershell
git checkout <last-good-sha> -- app
# then run Step 1 again
```

The web is static — redeploying the old build fully reverts the frontend.

---

## Deploy quick-reference

| Task | Where | How |
|------|-------|-----|
| **Web update** (this doc) | laptop | build → `tar` → `scp` → extract on VPS |
| **Backend update** | VPS | `bash deploy/hostinger/deploy.sh` (git pull → `npm ci` → graceful `pm2 reload`) |
| **Schema change** | VPS | run that release's migration **by hand** (see `HOSTINGER-VPS-RUNBOOK.md` §3) |

> Full go-live + ops reference: **`deploy/hostinger/HOSTINGER-VPS-RUNBOOK.md`**.
