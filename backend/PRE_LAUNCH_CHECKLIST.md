# 🚀 Pre-Launch Checklist — Anvatrix AI CRM

Yeh file un saari cheezon ki list hai jo **production launch se pehle** rotate / change / configure karne padengi. Development me jo defaults use kiye hain — kuch leaked hai chat me, kuch dev-only hai. Sab yahan ek jagah hain.

**Read order:** 🔴 Critical → 🟡 Important → 🟢 Nice-to-have.

---

## 🔴 CRITICAL — Security (must do before going live)

Yeh items leaked / exposed hain chat me ya pre-shared credentials hain. Real customer data hone ke baad inka attacker hands me jana = total compromise.

### ☐ 1. Firebase Service Account Key rotate karo

**Problem:** Current key `private_key_id: 7d35ae099fe8329947a7bc7982e85a74cb84ac89` chat me leak ho chuka hai. Yeh aapke Firebase project ka **admin master key** hai — koi bhi notification send kar sakta hai, Auth manage, Storage access.

**File to replace:** `D:\Apps\Anvatrix AI CRM\backend\firebase-service-account.json`

**Steps:**
1. Kholo: https://console.firebase.google.com/project/anvatrix-crm/settings/serviceaccounts/adminsdk
2. Scroll down → **"Generate new private key"** click karo → confirm
3. Naya JSON download hoga (Downloads folder me)
4. Use move karo: `D:\Apps\Anvatrix AI CRM\backend\firebase-service-account.json` (overwrite kar do)
5. ⚠️ **Chat me kabhi paste mat karna** — file directly move karo
6. Backend restart karo (`npm run dev`)
7. Verify: http://localhost:3000/fcm/status → `{"ok":true,...}` dikhna chahiye
8. Wapas yahaan jao: https://console.cloud.google.com/iam-admin/serviceaccounts/details/112100794456880930727/keys?project=anvatrix-crm
9. Purani key (`7d35ae099f...`) ke 🗑️ icon par click karo → delete

**Time:** 5 min

---

### ☐ 2. Gmail SMTP App Password rotate karo

**Problem:** Current password `***REDACTED***` chat me leaked hai. Koi bhi `admin@anvatrix.org` ke naam se email bhej sakta hai (phishing risk).

**File to update:** `D:\Apps\Anvatrix AI CRM\backend\.env` line `SMTP_PASSWORD=...`

**Steps:**
1. Kholo: https://myaccount.google.com/apppasswords (admin@anvatrix.org se logged in honi chahiye)
2. Purana app password (jiska naam ho jaise "Anvatrix CRM") **revoke** karo (🗑️ icon)
3. **"Create new app password"** → naam "Anvatrix CRM" → Create
4. 16-character ka naya password milega (spaces hata ke copy karna)
5. `.env` file kholo → `SMTP_PASSWORD=` line me purana hata ke naya paste karo
6. Save
7. Backend restart karo

**Time:** 3 min

---

### ☐ 3. Postgres password change karo (production DB ke time)

**Problem:** Current password `***REDACTED***` chat me leaked hai. Abhi local DB hai — risk kam. Production me jab managed Postgres use karenge (Neon / Supabase / Railway), wahaan bilkul naya strong password lagana.

**File to update:** `D:\Apps\Anvatrix AI CRM\backend\.env` line `PGPASSWORD=...`

**For production:**
1. Production DB ka strong password use karo (random 32-char string)
2. Generate karne ke liye: `node -e "console.log(require('crypto').randomBytes(24).toString('base64'))"`
3. `.env` me update karo: `PGHOST`, `PGUSER`, `PGPASSWORD`, `PGDATABASE` — sab production wale
4. Local development ke liye **alag `.env` file** rakho (`.env.development`), production ke liye `.env.production`

**Time:** 10 min (assuming production DB already provisioned)

---

### ☐ 4. Bootstrap super_admin password change karo

**Problem:** Current default `***REDACTED***` aur Vipin Panchal ka `***REDACTED***` — dono predictable. Production me first super_admin ka strong password hona chahiye.

**Steps:**
1. Apne actual super_admin ka password change karo via app
   - Login → Profile → Change Password (jab yeh feature add ho jaye, abhi Phase 1 me banayenge)
   - OR DB me direct hash update karo via script
2. `.env` me se `BOOTSTRAP_*` env vars **hata do** ya placeholder kar do
   - Production me seed script chalana hi mat — pehla user manually create karke verify karo

**Time:** 5 min

---

### ☐ 5. JWT_SECRET rotate karo (production ke pehle)

**Problem:** Current secret abhi chat me dikha tha. Koi bhi forge JWT tokens bana ke users impersonate kar sakta hai.

**File to update:** `D:\Apps\Anvatrix AI CRM\backend\.env` line `JWT_SECRET=...`

**Steps:**
1. Naya random secret generate karo:
   ```powershell
   node -e "console.log(require('crypto').randomBytes(48).toString('hex'))"
   ```
2. Output (96-char hex string) `.env` me paste karo → `JWT_SECRET=` line replace
3. Save
4. Backend restart karo
5. ⚠️ **Sab logged-in users automatically logout ho jayenge** (kyunki purane JWTs invalid ho jayenge) — yeh expected hai

**Time:** 2 min

---

### ☐ 5a. Cloudflare R2 API token rotate karo (production ke pehle)

**Problem:** Current R2 credentials chat me leaked hain:
- `R2_ACCESS_KEY_ID=***REDACTED***`
- `R2_SECRET_ACCESS_KEY=***REDACTED***`
- Account ID: `dba472cea089babdbf591503be92862e`

Koi bhi `anvatrix-files` bucket me file upload/delete/read kar sakta hai. Customer files leak ho sakti hain.

**Steps:**
1. Kholo: https://dash.cloudflare.com/?to=/:account/r2/api-tokens
2. Purana token (jiska naam jo bhi rakha tha — "anvatrix-backend" type ka hoga) → 🗑️ **Revoke**
3. **"Create API Token"** → naam: "anvatrix-backend-prod"
4. Permissions: **Admin Read & Write** (sirf is bucket ke liye: `anvatrix-files`)
5. TTL: kuch nahi (forever) ya 1 year
6. Create → naya Access Key ID + Secret Access Key milega
7. `.env` me update karo:
   - `R2_ACCESS_KEY_ID=<new>`
   - `R2_SECRET_ACCESS_KEY=<new>`
8. Backend restart karo
9. Verify: ek test file upload karo, dikhna chahiye

**Time:** 5 min

---

## 🟡 IMPORTANT — Production Infrastructure (do before launching to customers)

### ☐ 6. Backend ko cloud pe deploy karo

**Current:** `http://localhost:3000` — sirf aapke laptop pe chal raha hai.

**Production options (ascending cost / effort):**

| Provider | Cost | Setup time | Notes |
|---|---|---|---|
| **Render** | Free tier → $7/mo | 30 min | Easiest. Auto SSL, auto deploys from Git. |
| **Railway** | $5/mo minimum | 30 min | Similar to Render, slightly more polish |
| **DigitalOcean App Platform** | $5/mo | 1 hour | More control |
| **AWS EC2 / Lightsail** | $5-10/mo | 3+ hours | Full control, more work |

**Recommendation:** **Render** — sasta, easiest setup, auto SSL.

**What to update after deploy:**
- `.env` → `APP_BASE_URL=https://crmapi.anvatrix.org` (or whatever URL)
- Flutter app me API client ka `baseUrl` → same URL
- DNS record: `crmapi.anvatrix.org` → Render URL (CNAME)

**Time:** 1-2 hours first time

---

### ☐ 7. Postgres production database setup karo

**Current:** Local `localhost:5432`.

**Production options:**

| Provider | Cost | Notes |
|---|---|---|
| **Neon** | Free tier (3GB) → $19/mo | Serverless, auto-scale, easy |
| **Supabase** | Free (500MB) → $25/mo | Postgres + auth + storage (overlap) |
| **Railway Postgres** | $5/mo + usage | Bundled with backend hosting |
| **DigitalOcean Managed Postgres** | $15/mo | Rock solid |

**Recommendation:** **Neon** for early days — free tier covers initial customers.

**Steps:**
1. Provider pe account banao → naya Postgres database create karo
2. Connection string milega (`postgresql://user:pass@host:5432/db`)
3. `.env` update karo
4. Migration chalao: `npm run migrate`
5. Bootstrap super_admin: manually create (seed script use NA karein production me)

**Time:** 1 hour

---

### ☐ 8. SMTP — Gmail se SendGrid/Resend pe shift karo

**Current:** Gmail SMTP (`smtp.gmail.com` with app password).

**Problem:** Gmail SMTP has hard limits — **500 emails/day** per account. Production scale ke liye nahi.

**Alternatives:**

| Provider | Free tier | Cost beyond | Notes |
|---|---|---|---|
| **Resend** | 3,000/mo free | $20/mo (50k) | Newest, cleanest API, recommend |
| **SendGrid** | 100/day free | $19.95/mo (40k) | Industry standard |
| **AWS SES** | 62,000/mo free (in EC2) | ~$0.10/1000 | Sasta but complex setup |
| **Postmark** | 100/mo free | $15/mo | Best deliverability, transactional only |

**Recommendation:** **Resend** — easy, generous free tier, modern.

**Steps:**
1. Provider account → API key generate
2. Domain verify karo (anvatrix.org) — SPF/DKIM records DNS me add
3. `.env` update:
   - `SMTP_HOST=smtp.resend.com` (or whatever provider)
   - `SMTP_USER=resend` (provider specific)
   - `SMTP_PASSWORD=<api_key>`
4. Backend restart, test email send

**Time:** 1 hour (DNS propagation extra wait)

---

### ☐ 9. CORS origins lock karo

**Current:** `app.use(cors())` — har origin ko allow karta hai. Production me sirf actual frontend domain allow karna chahiye.

**File:** `D:\Apps\Anvatrix AI CRM\backend\src\server.js`

**Steps:**
1. `src/server.js` me CORS line update karo:
   ```js
   app.use(cors({
     origin: [
       'https://crm.anvatrix.org',          // production web app
       'http://localhost:3000',             // dev
     ],
     credentials: true,
   }));
   ```
2. Backend restart

**Time:** 5 min

---

### ☐ 10. HTTPS only enforce karo

**Steps:**
1. Render/Railway pe deploy karenge to **automatically HTTPS** mil jayegi
2. HTTP → HTTPS redirect bhi automatic ho jayega
3. Custom domain ke liye DNS me CNAME set karke SSL auto-issue ho jayega
4. ⚠️ **Production me HTTP allow mat karna** — sab cookies / tokens HTTPS-only flag ke saath

**Time:** part of Step 6 (deploy)

---

### ☐ 11. Rate limiting add karo

**Problem:** Abhi koi rate limit nahi hai — koi bhi `/auth/login` ko brute-force kar sakta hai.

**Add `express-rate-limit`:**
```powershell
cd "D:\Apps\Anvatrix AI CRM\backend"
npm install express-rate-limit
```

`src/server.js` me:
```js
const rateLimit = require('express-rate-limit');
const authLimiter = rateLimit({ windowMs: 15 * 60_000, max: 20 });
app.use('/auth', authLimiter, authRoutes);
```

**Time:** 15 min

---

## 🟢 NICE-TO-HAVE — Polish (do within first month)

### ☐ 12. Error tracking — Sentry

Errors ko central place pe collect karne ke liye.

- Free tier: 5k events/mo
- Backend SDK: `@sentry/node`
- Setup time: 30 min

### ☐ 13. Logging — structured logs

Console.log se hatake `pino` ya `winston` use karo. Cloud logs me search karna easy ho jayega.

### ☐ 14. Backups — automated DB dumps

- Neon/Supabase automatic snapshots leta hai
- Plus weekly export to S3 / R2 as belt-and-suspenders

### ☐ 15. Monitoring — uptime + alerts

- **UptimeRobot** free tier: health check har 5 min
- Backend `/health` endpoint already ready
- Alert via email/SMS jab backend down

### ☐ 16. DPDP Act compliance (India law)

Customer data handle kar rahe ho — yeh sab karna hoga production se pehle:

- **Privacy policy page** banao
- **Customer consent** capture karo (lead create karte waqt checkbox)
- **Data residency**: India region me hosting (Render's Singapore, Neon's Mumbai region)
- **Right to be forgotten**: delete-my-data flow
- **Audit logs**: kis user ne kya kiya track karo
- **Encryption at rest**: managed DBs default karte hain
- **Encryption in transit**: HTTPS automatic

---

## 📱 Flutter App — Pending Steps (current setup ke liye)

Yeh items current testing setup ke liye pending hain — testing ke baad bhi karne hain:

### ☐ 17. Android package name verify karo

`app/android/app/build.gradle.kts` me already set hai — bas confirm:
1. `defaultConfig` → `applicationId = "com.anvatrix.aicrm"` (google-services.json se match karta hai)
2. Release se pehle apna signing config add karo (abhi debug keys pe — niche #20)

### ☐ 18. Firebase wire karo (FlutterFire CLI)

Raw Flutter me koi "Firebase panel" nahi — config code + files se aata hai:
1. `pubspec.yaml` me deps add karo: `firebase_core`, `firebase_messaging`
2. CLI se configure karo (ek command sab platforms ka config generate karti hai):
   ```powershell
   dart pub global activate flutterfire_cli
   firebase login
   cd "D:\Apps\Anvatrix AI CRM\app"
   flutterfire configure --project=anvatrix-crm
   ```
   → `lib/firebase_options.dart` ban jaata hai (web + Android values isi me).
3. Android config: `google-services.json` already `app/android/app/` me placed hai ✓
4. `main.dart` me init: `await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);`
5. Web push ke liye VAPID key (already `firebase-web-config.json` me):
   `BG8MXRi2pklRzi70jdLmxZupddykp1EA_VnZvBb6JIHYMcLhqXCAyzn06k-1NbcmdHWpDGaLjY-trgCYCGXh1Qk`

Reference values (`firebase-web-config.json` me already maujood):
- apiKey: `AIzaSyCuu2WbT8EDxgyFAv7aJaW2T5wi9IePuR8`
- authDomain: `anvatrix-crm.firebaseapp.com`
- projectId: `anvatrix-crm`
- storageBucket: `anvatrix-crm.firebasestorage.app`
- messagingSenderId: `428790526300`
- appId: `1:428790526300:web:807b542208fdeb12e39199`

### ☐ 19. Push Notifications (FCM) wire karo

FCM Firebase project level pe already available hai — raw Flutter me code se wire hota hai (koi toggle nahi):
1. `firebase_messaging` se permission maango (`requestPermission()`) + token lo (`getToken()`; web pe VAPID key ke saath)
2. Token backend ko register karo (FCM token save endpoint per §7.8)
3. Foreground / background / notification-tap handlers set karo; deep link `anvatrix://...` route karo
4. Web ke liye `web/firebase-messaging-sw.js` service worker add karo

### ☐ 20. Android signing key generate karo (Play Store ke liye)

Production release ke liye signed APK chahiye:

```powershell
keytool -genkey -v -keystore anvatrix-release.keystore -alias anvatrix -keyalg RSA -keysize 2048 -validity 10000
```

Keystore safe rakho (offline + password manager me).

---

## 🔐 Files NEVER to commit

Yeh files **automatic gitignored hain** (already configured), bas confirm:

- `.env` (sab secrets)
- `firebase-service-account.json` (Firebase admin key)
- `*-firebase-adminsdk-*.json` (same key alternate naming)

Verify command:
```powershell
cd "D:\Apps\Anvatrix AI CRM\backend"
git check-ignore -v firebase-service-account.json .env
```

Output me **both files listed honi chahiyen** — agar nahi dikhe to `.gitignore` me dikkat hai.

---

## ✅ Production Launch Day Checklist (TL;DR)

```
1. [ ] Naya Firebase service account key → backend folder me replace
2. [ ] Old Firebase key delete karo Cloud Console se
3. [ ] Naya Gmail app password (ya Resend pe shift) → .env update
4. [ ] Strong JWT_SECRET → .env update
5. [ ] Naya Cloudflare R2 API token → .env update (purana revoke)
6. [ ] Production Postgres setup → .env update (Neon connection string)
7. [ ] Backend deploy karo Render pe → APP_BASE_URL update
8. [ ] Flutter app me API baseUrl → production URL
9. [ ] CORS origins restrict
10. [ ] Rate limit add
11. [ ] Flutter app me Firebase wire (firebase_options.dart + config files)
12. [ ] Flutter app me FCM (firebase_messaging) wire + permission flow
13. [ ] Bootstrap super_admin manually + strong password
14. [ ] DPDP — privacy policy + consent + India hosting
15. [ ] First real customer ka data load + smoke test
```

Estimated total time: **4-6 hours** with everything ready.

---

## 📞 Help when launching

Jab production karne baithoge, **yeh file dobara kholo**, har item ek-ek karke karo. Stuck ho kahin to specific item ka naam + screenshot bhejke pucho — main exact steps batauunga.

_Last updated: 2026-05-28 — Phase 0 (auth foundation) complete._
