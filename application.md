# Anvatrix AI CRM — Android Release Build & Distribution Guide

First-time Android release. Follow the steps **in order**. Each step says exactly what to
run and what "done" looks like. Tick the box when finished.

- **App ID (package):** `com.anvatrix.aicrm`  (matches Firebase project `anvatrix-crm`)
- **Version:** `1.0.0+1`  (`versionName 1.0.0`, `versionCode 1`) — from `app/pubspec.yaml`
- **Backend (prod):** `https://crmapi.anvatrix.org` — resolved automatically on a native release
  build (no `--dart-define` needed; `app/.env` does not pin a URL).
- **Build machine:** Windows + Flutter (`C:\flutter`) + Android Studio (for the Android SDK + JDK).
- **App folder:** `D:\Apps\Anvatrix AI CRM\app`  ← run all `flutter` commands from here.

> 🔴 Process note (Vipin): destructive / one-time actions (keystore, uploads, store submit) are
> **yours to run**. I write the steps + code; you execute. I never commit/push for you.

---

## STEP 0 — Pre-flight (before building) ☐

Confirm these once:

1. **Prod backend is live + migrated.** `https://crmapi.anvatrix.org/health` returns OK, and
   `npm run migrate:all` has been run on prod (incl. `migrate-office-sim.sql`).
2. **Toolchain is healthy:**
   ```powershell
   cd "D:\Apps\Anvatrix AI CRM\app"
   flutter doctor -v
   ```
   "Android toolchain" and "Android Studio" should be ✓ (no missing SDK / licenses).
3. **Maps key present** for release: `app\android\local.properties` has `MAPS_API_KEY=...`
   (gitignored). Without it the build still succeeds but the map shows an error.
4. **⚠️ Office-SIM feature decision (IMPORTANT for this release):** the office-SIM call-tracking
   code is in, but the in-app **SIM picker UI is not built yet**. With filtering at its default
   (ON for normal tenants), a **brand-new agent who hasn't picked a SIM will have call sync
   PAUSED**. Before building, choose one:
   - **(a)** Build the SIM picker first (the pending visual-UI task), **or**
   - **(b)** Temporarily default the tenant toggle **OFF** until the picker ships — one line in
     `backend/src/services/compliance.js` → `officeSimFilteringEnabled`: `return false;`
     (so the feature is inert / admin-opt-in and everyone keeps syncing all SIMs as today).
   - Existing agents (with sync history) are grandfathered either way — they are not affected.
   - **Tell me which one** and I'll make the change. (Single-SIM phones auto-select, so a
     single-SIM-only fleet is unaffected.)

---

## STEP 1 — Create the upload keystore (one-time, IRREVERSIBLE) ☐

The release is currently signed with **debug keys** (`app/android/app/build.gradle.kts` →
`signingConfig = signingConfigs.getByName("debug")`). A real release needs your own key.

> 🔴 You sign **every future update** with this SAME key. **If you lose it you can never update
> the app on the Play Store again.** Back it up in 2 safe places (password manager + Google Drive).

1. Make a folder OUTSIDE the repo for the key (so it can never be committed):
   ```powershell
   New-Item -ItemType Directory -Force "D:\Anvatrix-Keys"
   ```
2. Generate the key (run from that folder):
   ```powershell
   cd "D:\Anvatrix-Keys"
   keytool -genkey -v -keystore anvatrix-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias anvatrix-upload
   ```
   - If `keytool` is "not recognized", use Android Studio's bundled JDK:
     ```powershell
     & "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -genkey -v -keystore anvatrix-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias anvatrix-upload
     ```
   - It will ask for:
     - **Keystore password** → choose a strong one, **write it down**.
     - **First/last name, org unit, org, city, state, country code (IN)** → e.g. name
       `Anvatrix`, org `Anvatrix`, country `IN`. (Shown nowhere to users — just fill it in.)
     - **Key password** → press Enter to reuse the keystore password (simplest), or set a new one.
3. **Done when:** `D:\Anvatrix-Keys\anvatrix-upload.jks` exists. **Back it up now** + save both
   passwords + the alias (`anvatrix-upload`).

➡️ **Do Step 1 now, then tell me "keystore ban gaya".** I'll wire Steps 2–3 (gradle + app name)
into the project for you.

---

## STEP 2 — Wire the keystore into the build ☐  *(I can apply this for you)*

1. Create `app\android\key.properties` (gitignored — do **not** commit):
   ```properties
   storePassword=YOUR_KEYSTORE_PASSWORD
   keyPassword=YOUR_KEY_PASSWORD
   keyAlias=anvatrix-upload
   storeFile=D:/Anvatrix-Keys/anvatrix-upload.jks
   ```
   (Use forward slashes in `storeFile`.)
2. Confirm `key.properties` is gitignored: `app\android\.gitignore` should contain
   `key.properties` (and `local.properties`). If not, add it.
3. In `app\android\app\build.gradle.kts`, load `key.properties` and replace the debug signing
   (I'll apply this exact change):
   ```kotlin
   // near the top, after the mapsApiKey block:
   val keystoreProperties = Properties().apply {
       val f = rootProject.file("key.properties")
       if (f.exists()) f.inputStream().use { load(it) }
   }

   // inside android { } :
   signingConfigs {
       create("release") {
           val sf = keystoreProperties.getProperty("storeFile")
           if (sf != null) {
               storeFile = file(sf)
               storePassword = keystoreProperties.getProperty("storePassword")
               keyAlias = keystoreProperties.getProperty("keyAlias")
               keyPassword = keystoreProperties.getProperty("keyPassword")
           }
       }
   }

   // buildTypes release block:
   release {
       signingConfig = signingConfigs.getByName("release")
       isMinifyEnabled = false   // keep OFF for the first release (avoids Firebase/reflection breakage)
   }
   ```
4. **Done when:** `flutter build apk --release` no longer signs with debug (verify in Step 6).

---

## STEP 3 — App name + version polish ☐  *(I can apply this for you)*

1. **Display name** (shown under the launcher icon) — currently the raw `anvatrix_crm`. Change
   `app\android\app\src\main\AndroidManifest.xml` `<application android:label="...">` to
   **`Anvatrix AI CRM`** (or `Anvatrix CRM`).
2. **Version** — `app/pubspec.yaml` `version: 1.0.0+1`. For the first release keep `1.0.0+1`.
   For every later release bump the build number (`1.0.1+2`, `1.0.2+3`, …) — the Play Store
   rejects a re-used `versionCode`.
3. **Launcher icon** — confirm the icon under `app\android\app\src\main\res\mipmap-*` is the real
   Anvatrix icon, not the default Flutter logo. (If it's still the Flutter logo, tell me — we can
   set it via `flutter_launcher_icons`.)

---

## STEP 4 — Keys & Firebase for the release key ☐

1. Get the **release key's SHA-1 / SHA-256**:
   ```powershell
   keytool -list -v -keystore "D:\Anvatrix-Keys\anvatrix-upload.jks" -alias anvatrix-upload
   ```
2. **Firebase** (only needed for phone-auth / App Check / Google Sign-In — FCM push works without
   it): Firebase Console → Project `anvatrix-crm` → Project settings → your Android app
   (`com.anvatrix.aicrm`) → **Add fingerprint** → paste the SHA-1 (and SHA-256). If you use it,
   re-download `google-services.json` and replace `app\android\app\google-services.json`.
3. **Google Maps key**: if the Maps API key is restricted (Google Cloud Console → Credentials →
   your Android key → Application restrictions), add `com.anvatrix.aicrm` + the **release** SHA-1.
   Otherwise the map shows "For development purposes only" / a blank tile in the release build.

---

## STEP 5 — Build the release ☐

From the app folder:
```powershell
cd "D:\Apps\Anvatrix AI CRM\app"
flutter clean
flutter pub get
```
Then build **one** of these (or both):

- **APK** (for direct download / sideloading — what you asked for):
  ```powershell
  flutter build apk --release
  ```
  (Optional explicit prod URL — already the default, but harmless to be explicit:
  `flutter build apk --release --dart-define=API_BASE_URL=https://crmapi.anvatrix.org`)

- **App Bundle** (`.aab` — REQUIRED for the Play Store):
  ```powershell
  flutter build appbundle --release
  ```

> First release build can take a few minutes. If it fails on signing, re-check `key.properties`
> path + passwords. If it fails on `keytool`/JDK, set `JAVA_HOME` to Android Studio's `jbr`.

---

## STEP 6 — Output location + install-test on a real phone ☐

- **APK:** `app\build\app\outputs\flutter-apk\app-release.apk`
- **AAB:** `app\build\app\outputs\bundle\release\app-release.aab`

Install on a connected device:
```powershell
adb install -r "D:\Apps\Anvatrix AI CRM\app\build\app\outputs\flutter-apk\app-release.apk"
```
(or copy the APK to the phone and tap it — allow "install from unknown sources").

**Verify the signing is a real release (not debug):**
```powershell
keytool -printcert -jarfile "D:\Apps\Anvatrix AI CRM\app\build\app\outputs\flutter-apk\app-release.apk"
```
The owner should be your Anvatrix details, not `Android Debug`.

**Smoke test on the device:** login against prod, open a few screens, make/receive a call and
confirm it syncs (call-logs page), check push notification arrives.

---

## STEP 7 — Make a download URL ☐

Pick one (you can do A now and the Play Store later):

### Option A — Firebase App Distribution (recommended for the first release / testers)
Free, managed install link, tester groups, "new version available" prompts. You already use Firebase.
```powershell
# one-time:
npm install -g firebase-tools
firebase login
# then per release (APP_ID from Firebase console → your Android app → "App ID"):
firebase appdistribution:distribute "D:\Apps\Anvatrix AI CRM\app\build\app\outputs\flutter-apk\app-release.apk" --app YOUR_FIREBASE_APP_ID --groups "testers" --release-notes "v1.0.0 first release"
```
Testers get an email with a download/install link. **This gives you the shareable URL.**

### Option B — Direct APK on Cloudflare R2 (your own public link)
Upload `app-release.apk` to your **public** R2 bucket under e.g. `downloads/anvatrix-crm-v1.0.0.apk`.
The public URL is then:
```
https://<your-r2-public-domain>/downloads/anvatrix-crm-v1.0.0.apk
```
Share that link. (Anyone installing must allow "unknown sources".) Name files with the version so
old links don't get overwritten.

### Option C — Google Play Store (official, do when ready)
Needs a Play Console account (one-time $25). Upload the **`.aab`** (not the APK). See Step 8.

---

## STEP 8 — Google Play Store (optional, later) ☐

1. Create / sign in to **Google Play Console** ($25 one-time).
2. **Create app** → name "Anvatrix AI CRM", default language, app type, free/paid.
3. **App content**: privacy policy URL (`https://...anvatrix.org/privacy`), data-safety form,
   content rating, target audience, ads declaration, government-app = no.
4. **Production → Create release** → upload `app-release.aab`. Let Google manage signing
   (Play App Signing) — keep your upload key safe regardless.
5. Fill **store listing**: short + full description, app icon (512×512), feature graphic
   (1024×500), at least 2 phone screenshots.
6. **Send for review** (first review ~ a few days). After approval it's live on the Play Store.

---

## Android Developer Verification (Play Console) — can do now, needs the keystore

This is **separate from publishing on the Play Store** (that is still optional / later). It is
Google's new rule that an app's package name + signing key are registered to a *verified developer*.
The page you're on — `Android developer verification` → **Anvatrix AI CRM** → Draft →
`com.anvatrix.aicrm` → **"Add key"** — wants the **public key of your signing keystore** (Step 1).
So you need the keystore first, and the **same** keystore is used for the release build.

> keytool not recognized? Prefix with Android Studio's JDK:
> `& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" ...`

1. **Create the keystore** (Step 1 above) if you haven't already.
2. **Export the public key certificate (PEM):**
   ```powershell
   keytool -exportcert -rfc -alias anvatrix-upload -keystore "D:\Anvatrix-Keys\anvatrix-upload.jks" -file "D:\Anvatrix-Keys\anvatrix-public.pem"
   ```
   This writes `anvatrix-public.pem` — a text file containing only the **public** certificate
   (safe to share; it is NOT your private key).
3. **Also get the SHA-256 fingerprint** (some dialogs ask for this instead of a file):
   ```powershell
   keytool -list -v -alias anvatrix-upload -keystore "D:\Anvatrix-Keys\anvatrix-upload.jks"
   ```
   Copy the line under **"Certificate fingerprints"** that starts with **`SHA256:`**
   (the long `XX:XX:…` value).
4. **Click "Add key"** on the verification page and follow what it shows:
   - asks to **upload a certificate / `.pem` file** → choose `anvatrix-public.pem`
   - asks to **paste a SHA-256 fingerprint** → paste the `SHA256:` value from step 3
5. Submit. The Draft should change from "To finish registering this package name…" to **registered**.

> ⚠️ Only the **public** cert / fingerprint leaves your machine — never the `.jks` file or its
> passwords. If you later move to the Play Store with Play App Signing, Google's app-signing key
> can differ; the console lets you add that key too (Play apps are usually auto-registered).

---

## Troubleshooting

- **`keytool` not recognized** → use `C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe`,
  or set `JAVA_HOME` to that `jbr` folder and reopen the terminal.
- **Build fails: "keystore not found" / "wrong password"** → check `storeFile` path (forward
  slashes) + the two passwords in `app\android\key.properties`.
- **Map is blank / "development only"** → release SHA-1 not added to the Maps key restriction
  (Step 4.3), or `MAPS_API_KEY` missing in `local.properties`.
- **App opens but can't reach the server** → confirm `https://crmapi.anvatrix.org/health` is up;
  the release points there automatically.
- **No push notifications** → confirm `google-services.json` is the prod one and the device
  granted the notification permission.
- **Play Store rejects upload: "versionCode already used"** → bump `version:` in `pubspec.yaml`.

---

## 🔴 Never forget
- **Back up `anvatrix-upload.jks` + its passwords.** Losing it = you can never update the app.
- **Never commit** `key.properties`, `*.jks`, `local.properties`, or `google-services.json` secrets.
