# 🚀 Anvatrix — Publish / Deploy Steps (har baar ke liye)

> **Kab use karein:** Jab bhi laptop pe code change karke **`git push`** kar diya ho, ab use
> **live** (`crm.anvatrix.org`) karna ho. Ye file `git push` ke **baad** ke saare steps deti hai.
>
> Apna code pehle commit + push karo (VS Code Source Control ya `git push`). Uske baad neeche.

---

## 0 — Pehle ye samjho (1 min)

**Do hisse hain, dono alag deploy hote hain:**

| Kya change kiya | Kya deploy karna |
|---|---|
| **Backend** (`backend/` — Node API, login, reset page, koi bhi `/v1/...`) | **Step A** (VM pe git pull + restart) |
| **Backend + DB migration** (`backend/db/migrate-*.sql` add/change kiya) | **Step B** ka pull → migrate → reload fixed order |
| **Frontend** (`app/` — koi bhi screen, button, UI, Flutter) | **Step C** (laptop pe web build → VM pe extract) |

**Do terminal:**
- 🖥️ **VM terminal** — VS Code ka `[root@***REDACTED*** ~]#` wala (SSH: hostinger-vps). Backend / migration / extract yahan.
- 💻 **Laptop PowerShell** — `PS D:\Apps\Anvatrix AI CRM>` wala. **Flutter web build SIRF yahan** (VM pe Flutter nahi hai).

**Server facts:**
- VM: `root@***REDACTED***`, app folder: `/var/www/anvatrix`
- Backend API: `https://crmapi.anvatrix.org` · Frontend: `https://crm.anvatrix.org`
- PM2 process: `anvatrix-backend`

> Backend-only release: **A**. Backend + migration release: **sirf B** ka authoritative
> order use karo; A ko pehle chalane se naya process purane schema par reload ho jayega.
> Frontend badla ho to uske baad **C** bhi chalao.

---

## A — Backend deploy (backend change kiya ho toh)

**VM terminal** mein:

```bash
cd /var/www/anvatrix && bash deploy/hostinger/deploy.sh
```

Ye karega: `git pull` → `npm ci` → graceful `pm2 reload anvatrix-backend` → `pm2 save`.

✅ **Success:** end mein `✅ Backend deployed` aaye.
ℹ️ `npm warn deprecated ...` + `31 vulnerabilities` — **harmless hain, ignore karo** (transitive deps ke warnings, har Node project mein aate hain). `npm audit fix` **mat chalana**.

> 💡 Laptop se bhi chala sakte ho (agar VM terminal khula nahi):
> `ssh root@***REDACTED*** "cd /var/www/anvatrix && bash deploy/hostinger/deploy.sh"`

### A1 — Agar `deploy.sh` git pull pe ruk jaye (local changes conflict)

Kabhi-kabhi `deploy.sh` ye error de ke ruk jata hai:

```
error: Your local changes to the following files would be overwritten by merge:
        backend/src/services/<koi-file>.js
Please commit your changes or stash them before you merge.
Aborting
```

**Matlab:** VM pe us file me ek **local hand-edit** pada hai (jaise koi hotfix seedha VM pe laga diya tha). Pull naya version la raha hai, par local change overwrite na ho isliye git ruk gaya — **naya bug nahi, sirf conflict.**

**Fix (safe) — local change stash karke deploy dobara chalao:**

```bash
cd /var/www/anvatrix
git stash                              # local hand-edit safe-side rakho (recoverable)
bash deploy/hostinger/deploy.sh        # ab pull fast-forward ho jayega
```

**Deploy ke baad confirm:**

```bash
pm2 status                             # anvatrix-backend = online
git stash list                         # stash abhi bhi dikhega
```

- Backend online + naya code chal raha → stash ki zaroorat nahi: **`git stash drop`**.
- Kuch ulta laga → **`git stash pop`** se local edit wapas aa jayega.

> 🔴 **Discard SIRF tab karo jab pakka ho ki pushed (naya) commit me wahi fix already hai.**
> Confirm: laptop pe us file ko dekho — agar fix committed + clean hai, to VM ka local redundant hai → safely `drop`. Warna pehle **laptop se commit + push** karo, fir VM pe `git stash drop` + dobara deploy.
> **`git checkout -- <file>` se discard MAT karo** (woh permanently uda deta hai) — hamesha **`git stash`** use karo taaki recover ho sake.

---

## B — Backend + DB migration (AUTHORITATIVE order)

Migration nahi banaya/change kiya? → **ye step skip karke A use karo.** Migration hai
to pehle Neon snapshot/PITR readiness confirm karo. Ek waqt par sirf **ek**
`migrate:all` process chalao, phir VM par isi order mein chalao:

```bash
cd /var/www/anvatrix
git pull --ff-only

cd backend
npm ci --omit=dev
npm run migrate:all

cd /var/www/anvatrix
pm2 reload deploy/hostinger/ecosystem.config.js --update-env
pm2 save
pm2 status
```

`migrate:all` base schema, all registered SQL, RLS, backfills, aur strict sanity check
ko maintained order mein chalata hai. Files repeat-safe/convergent hain, lekin kuch
intentional cleanup/cutover migrations data badal sakti hain—isi liye first production
apply se pehle snapshot/PITR mandatory hai.

Runner PostgreSQL `40P01` deadlock aur `40001` serialization conflict ko rollback karke
bounded backoff ke saath poori SQL file maximum 4 attempts tak retry karta hai. Syntax,
permission, missing-object jaise deterministic errors retry nahi hote.

🔴 `migrate:all` non-zero ho to **wahin stop karo; PM2 reload mat karo**. Complete output
save/bhejo, source fix deploy karo, phir full `npm run migrate:all` rerun karo. Normal
deploy mein `run-sql.js`, hand-written file lists, ya manual `migrate:rls` sequence use
mat karo—woh dependency/RLS/probe steps skip kar sakte hain.

Normal migration old running backend ke saath backward-compatible expand/contract honi
chahiye. Destructive rename/drop/tightening ko same live step mein mat karo; later contract
release ya owner-approved maintenance window use karo.

### B1 — Facebook/Instagram activation checks (migration green hone ke baad)

Code aur full migration gate green hone ke baad, agar `app/` bhi badla hai to Step C
se naya Flutter build deploy karo. Real Android/iOS signing identities se association
JSON publish/merge karne ke baad safe public smoke VM se chalao:

```bash
cd /var/www/anvatrix/backend
npm run smoke:meta:public
```

Ye command health ke saath protected Social Inbox/Facebook routes, webhook verify
boundary, invalid compliance signatures, OAuth-only Flutter bundle aur tino native
association JSON paths check karta hai. `META_VERIFY_TOKEN` `.env` me configured ho
to positive read-only challenge bhi check hota hai; token output me print nahi hota.
Koi check fail ho to `META_PUBLIC_TRAFFIC_APPROVED=false` hi rakho.

Public smoke green hone ke baad Meta Dashboard se positive compliance callback test
aur external non-developer account se Page select, Lead Ads test lead, Messenger/IG
DM, comment/mention/story reply, reply/reaction, reconnect aur disconnect smoke karo.
Sirf in live checks ke green hone ke baad `META_PUBLIC_TRAFFIC_APPROVED=true` set
karke `pm2 reload anvatrix-backend --update-env` chalao.

---

## C — Flutter web deploy (`app/` change kiya ho toh)

> 🔴 **ORDER GALAT MAT KARNA.** Pehle **laptop pe build + upload** (Step C1), **uske baad** VM pe extract (Step C2).
> Step C2 ka pehla kaam `rm -rf web` hai — jo purana live web delete kar deta hai. Agar tumne tarball
> upload kiye bina C2 chala diya → site **down** ho jayegi (jaise pichli baar hua tha). **C1 pehle, hamesha.**

### C1 — Laptop PowerShell (`PS D:\Apps\Anvatrix AI CRM>`):

```powershell
cd "D:\Apps\Anvatrix AI CRM\app"
flutter build web --release --no-web-resources-cdn
tar -c -z -f build/web.tar.gz -C build web
scp "D:\Apps\Anvatrix AI CRM\app\build\web.tar.gz" root@***REDACTED***:/var/www/anvatrix/
```

- `--no-web-resources-cdn` is NOT optional: without it the app fetches its renderer from
  `gstatic.com` and cannot paint until that resolves. That URL answered **404** on
  13-Sep-2026 and the app hung on its splash. `deploy-web.sh` aborts if the flag is missing.
- `flutter build web` me 2–4 min lagega — `✓ Built build\web` aane do.
- `scp` pe VM password maangega.
- ⚠️ **`app/.env` ko haath mat lagana** — API URL apne aap resolve hota hai (`crm` → `crmapi`).

### C2 — VM terminal (build upload hone ke baad):

```bash
cd /var/www/anvatrix && rm -rf web && tar -xzf web.tar.gz && restorecon -R web && rm web.tar.gz
```

> Agar `restorecon: command not found` aaye, toh `restorecon -R web &&` hata ke chalao:
> `cd /var/www/anvatrix && rm -rf web && tar -xzf web.tar.gz && rm web.tar.gz`

---

## D — Verify (deploy ke baad)

**Backend live hai?** (VM ya laptop, dono chalega):
```bash
curl -s https://crmapi.anvatrix.org/health
```
→ `ok` / `{"ok":true,"service":"anvatrix-backend"...}` aana chahiye.

**Frontend:** **Incognito** window → `https://crm.anvatrix.org` → **`Ctrl + Shift + R`** (hard refresh, purana cache hatane ke liye) → login karke check karo.

---

## ⚠️ Gotchas (jo seekha mushkil se)

- **Flutter web build = SIRF laptop pe** (VM pe Flutter SDK nahi hai).
- **`ssh root@...` laptop se** chalao → wo VM pe command chala deta hai. **VM ke andar ho** toh `ssh` wrapper hata do, seedha andar wali command.
- **Password-reset / email-verify page = BACKEND** hai (Flutter nahi) → uske liye **web build ki zarurat nahi**, sirf Step A.
- **Reset link test** — har baar app se **fresh "forgot password"** karo. Purana link expire/use ho jata hai.
- VM pe **multiple apps** hain (`sunaar-*`). Hamara PM2 process **`anvatrix-backend`**
  internally **`127.0.0.1:3000`** par sunta hai aur nginx usse
  `https://crmapi.anvatrix.org` par proxy karta hai. Laptop/public verification ke
  liye domain health use karo; VM par direct `http://127.0.0.1:3000/health` bhi valid
  process-level check hai.
- **`restorecon`** = SELinux (AlmaLinux/Rocky VM) ke liye. Na ho toh hata do.

---

## ↩️ Rollback (agar deploy ke baad kuch toot jaye)

**Backend galat code:** VM pe —
```bash
cd /var/www/anvatrix && git log --oneline -5     # last achha commit dhoondo
git checkout <achha-commit-sha>
cd backend && npm ci --omit=dev
pm2 reload deploy/hostinger/ecosystem.config.js
```

**Frontend:** purana `web.tar.gz` (agar rakha ho) wapas extract karo, ya last achhe commit se Step C dobara chalao.

**Data loss:** Neon **PITR** (point-in-time restore) — `RUNBOOK.md` dekho.

---

## ✅ Sabse common case — chhota change publish karna

1. Laptop: code change → `git add` → `git commit` → **`git push`**
2. **Backend + migration** badle? → Step **B** (pull/install → migrate → strict gate →
   reload), Step A pehle nahi.
3. **Sirf backend** badla, migration nahi? → Step **A** (VM)
4. **`app/` (UI)** badla? → Step **C1** (laptop) → **C2** (VM)
5. Step **D** se verify; Meta release ho to `npm run smoke:meta:public` bhi green karo → 🎉

> Meta activation me doubt ho to Step B ko exactly follow karo. Generic schema
> release me bhi migration/strict gate ke bina naya backend reload mat karo.

---

## E — Backend `.env` kaise kholna/edit karna

Backend secrets/env **VM par** hote hain:

```text
/var/www/anvatrix/backend/.env
```

### E1 — Laptop se VM me login

**Laptop PowerShell** me:

```powershell
ssh root@***REDACTED***
```

Password maange toh VPS/root password daalo. Login ke baad prompt kuch aisa hoga:

```bash
root@***REDACTED***:~#
```

### E2 — `.env` ka backup lo aur open karo

**VM terminal** me:

```bash
cd /var/www/anvatrix/backend
cp .env ".env.backup.$(date +%Y%m%d-%H%M%S)"
nano .env
```

`nano` me:

- Move: arrow keys
- Search: `Ctrl + W`
- Save: `Ctrl + O`, phir `Enter`
- Exit: `Ctrl + X`

### E3 — Env change ke baad backend reload karo

```bash
pm2 reload anvatrix-backend --update-env
pm2 status
curl -s https://crmapi.anvatrix.org/health
```

Health me `ok` / `{"ok":true,...}` aana chahiye.

### WhatsApp connect ke liye env check

```bash
cd /var/www/anvatrix/backend
grep -E '^(META_APP_ID|META_APP_SECRET|META_VERIFY_TOKEN|META_PUBLIC_TRAFFIC_APPROVED|WA_EMBEDDED_SIGNUP_CONFIG_ID|DB_ENCRYPTION_KEY|API_BASE_URL|WA_GRAPH_API_VERSION)=' .env
```

Expected important values:

```env
META_APP_ID=1020276163723511
META_APP_SECRET=<Meta app secret>
META_VERIFY_TOKEN=<Meta webhook verify token>
META_PUBLIC_TRAFFIC_APPROVED=false
WA_EMBEDDED_SIGNUP_CONFIG_ID=1717802672672363
API_BASE_URL=https://crmapi.anvatrix.org
DB_ENCRYPTION_KEY=<already configured secret>
WA_GRAPH_API_VERSION=v26.0
```

### Facebook/Instagram compliance callback registration

Meta Dashboard me exact URLs set karo (koi tenant/Page id query me nahi):

```text
Deauthorize Callback URL: https://crmapi.anvatrix.org/v1/webhooks/meta/deauthorize
Data Deletion Request URL: https://crmapi.anvatrix.org/v1/webhooks/meta/data-deletion
```

Pehle sabhi pre-11-Jul-2026 active Facebook connections ko ek baar reconnect karao,
phir DB me `active_meta = callback_linked` verify karo (query:
`docs/social-media/facebook.md`). Safe negative smoke me unsigned request ko reject
hona chahiye; `200` aaye to deploy unsafe hai:

```bash
curl -i -X POST https://crmapi.anvatrix.org/v1/webhooks/meta/deauthorize \
  -H 'content-type: application/x-www-form-urlencoded' \
  --data 'signed_request=invalid.invalid'
curl -i 'https://crmapi.anvatrix.org/v1/webhooks/meta/data-deletion/status?code=invalid'
```

Expected: callback `401 invalid_signed_request`, invalid status code `404 not_found`.
Positive callback test Meta Dashboard se hi karo; App Secret command/history me mat dalo.

> 🔴 `.env` ka screenshot/share mat karo. Secret values sirf VM me rakho, repo me commit mat karo.
